import IOKit.pwr_mgt
import AppKit
import ApplicationServices
import CoreMedia
import FastLink
import ScreenCaptureKit

/// The real desktop: captured with ScreenCaptureKit, controlled with CGEvent.
final class DesktopScreen: NSObject, SharedScreen, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Larger displays are scaled down to this. The video encoder and an iPad both handle it with room to spare.

    /// The screen being shared. Changes when one is made to fit the iPad.
    private var display: CGDirectDisplayID { lock.withLock { shown } }
    private var shown: CGDirectDisplayID
    private let options: Options
    private let frames = DispatchQueue(label: "farside.capture", qos: .userInteractive)
    private let input = InputInjector()
    private let lock = NSLock()
    private var stream: SCStream?
    private var stopped = false
    private var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    private var onEnd: (@Sendable () -> Void)?
    private var activity: (any NSObjectProtocol)?

    // Read on the main thread, where AppKit wants it, and handed over under the lock.
    private var timer: Timer?
    @MainActor private var tick = 0
    @MainActor private var userActive = IOPMAssertionID(0)
    private var shape: PointerShape?, shapeIsNew = false
    @MainActor private var drawn: PointerDrawing?
    private var copied: Clip?
    private var soundCapture: MacSound?
    private var microphone: MicOutput?
    private var pasteboardSeen = NSPasteboard.general.changeCount
    private var size = (0, 0)
    private var screens: [Displays.One] = []
    private var open = RunningApps(current: 0, all: [])
    private var field: CGRect?
    private var menus: MacMenuBar?
    private let menuReader = DispatchQueue(label: "farside.menubar", qos: .utility)
    private let fieldReader = DispatchQueue(label: "farside.field", qos: .userInitiated)
    /// Set while one app's window is shown on its own.
    private var alone: (app: UInt32, window: CGWindowID, frame: CGRect)?
    @MainActor private var resized: ResizedWindow?
    private var tuned = (rate: 60, fullColour: false, highRange: false)
    private var shrunk = 1.0

    /// Stands in the list of screens for one that is made when it is chosen.
    private static let extraScreen = CGDirectDisplayID.max
    private var viewer = (width: 1194, height: 834)
    private var hasFitted = false

    struct Options: Sendable { var fitsViewer = false, hidesScreen = false, highRange = false }

    init(display: CGDirectDisplayID, options: Options = Options()) { shown = display; self.options = options }

    // MARK: Picture

    private func configuration() -> SCStreamConfiguration {
        let mode = CGDisplayCopyDisplayMode(display)
        var width = mode?.pixelWidth ?? 1920, height = mode?.pixelHeight ?? 1080
        if let window = lock.withLock({ alone }) {
            let density = Double(width) / max(CGDisplayBounds(display).width, 1)
            width = max(Int(window.frame.width * density), 2)
            height = max(Int(window.frame.height * density), 2)
        }
        let scale = min(1, Double(FastPicture.longestEdge) / Double(max(width, height))) * lock.withLock { shrunk }
        let c = SCStreamConfiguration()
        c.width = Int(Double(width) * scale) / 2 * 2
        c.height = Int(Double(height) * scale) / 2 * 2
        let (rate, fullColour, highRange) = lock.withLock { tuned }
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(rate))     // only changes are sent, so a still screen costs nothing
        // For full colour the encoder is given every pixel's colour and does the converting.
        c.pixelFormat = fullColour ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.displayP3
        if highRange, #available(macOS 15, *) {
            c.captureDynamicRange = .hdrCanonicalDisplay
            c.pixelFormat = kCVPixelFormatType_ARGB2101010LEPacked
            c.colorSpaceName = CGColorSpace.itur_2100_PQ
        }
        c.queueDepth = 5
        if #available(macOS 14.2, *) { c.includeChildWindows = true }      // sheets and menus belong to the window
        c.showsCursor = false                    // the iPad draws the pointer, so it never waits for a frame
        return c
    }

    func start(onFrame: @escaping @Sendable (CVPixelBuffer, CMTime) -> Void, onEnd: @escaping @Sendable () -> Void) async throws {
        // A sleeping display cannot be captured, so wake it and give it a moment to come back.
        var woken = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("An iPad is connecting" as CFString, kIOPMUserActiveLocal, &woken)
        var found: SCDisplay?
        for attempt in 1...10 {
            do { found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays.first { $0.displayID == display } }
            catch where attempt < 10 {}
            if found != nil || attempt == 10 { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        guard let shared = found else { throw LinkError.refused("The chosen display is not connected.") }
        let c = configuration()
        let stream = SCStream(filter: SCContentFilter(display: shared, excludingWindows: []), configuration: c, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
        let gone = lock.withLock {
            self.onFrame = onFrame
            self.onEnd = onEnd
            self.stream = stream
            size = (c.width, c.height)
            return stopped
        }
        guard !gone else { return }
        try await stream.startCapture()
        if lock.withLock({ stopped }) { try? await stream.stopCapture(); return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "An iPad is viewing this Mac")
        await MainActor.run {
            startWatching()
            if options.hidesScreen { Stage.hide(for: self) }
        }
    }

    func stop() {
        let (stream, activity) = lock.withLock {
            stopped = true
            defer { self.stream = nil; self.activity = nil }
            return (self.stream, self.activity)
        }
        stream?.stopCapture { _ in }
        sound(nil)
        speak(nil)
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        DispatchQueue.main.async {
            self.timer?.invalidate(); self.timer = nil
            self.resized?.restore(); self.resized = nil
        }
        // Any screen this visit resized, whichever is showing now. The rest are left alone.
        for one in lock.withLock({ screens }) { DisplaySize.restore(one.id, for: self) }
        DisplaySize.restore(display, for: self)
        let owner = ObjectIdentifier(self)
        DispatchQueue.main.async { Stage.end(for: owner) }
    }

    func fit(width: Int, height: Int) {
        // Sent again when one window is asked for. Only the first one of a visit shapes a screen.
        let first = lock.withLock { defer { hasFitted = true }; viewer = (width, height); return !hasFitted }
        guard first else { return }
        Task { @MainActor in
            guard options.fitsViewer || Self.lidShutAlone(), let id = await Stage.fit(FittedScreen.sizes(width: width, height: height), for: self), !lock.withLock({ stopped }) else { return }
            lock.withLock { shown = id }
            size = (0, 0)                     // a new screen, even at the same size
            followResolution()
        }
    }

    /// A laptop shut with no monitor sleeps about ten seconds after it is woken, whatever is asked of it, unless
    /// there is another screen. A made one counts, on mains power.
    @MainActor private static func lidShutAlone() -> Bool {
        let power = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(power) }
        let shut = IORegistryEntryCreateCFProperty(power, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
        return shut == true && VirtualDisplay.online().allSatisfy { CGDisplayIsBuiltin($0) != 0 || Stage.ids.contains($0) }
    }

    func tune(framesPerSecond: Int, fullColour: Bool, highRange: Bool) {
        // Only where the person at the Mac chose it, and the iPad's screen can show it.
        lock.withLock { tuned = (framesPerSecond, fullColour, highRange && options.highRange) }
        Task { @MainActor in
            size = (0, 0)                     // the same size, but captured differently
            followResolution()
        }
    }

    func takesInput() -> Bool { AXIsProcessTrusted() }

    func shrink(_ factor: Double) {
        lock.withLock { shrunk = factor }
        Task { @MainActor in followResolution() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue else { return }       // idle frames carry nothing new
        onFrame?(image, sample.presentationTimeStamp)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { onEnd?() }

    // MARK: Pointer and clipboard

    @MainActor private func startWatching() {
        guard !stopped else { return }
        readScreens()
        readApps()
        readMenus()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.tick += 1
                self.readShape()
                if self.tick.isMultiple(of: 80) { self.holdLockScreen() }
                if self.tick.isMultiple(of: 5) { self.readField(); self.followWindow() }
                if self.tick.isMultiple(of: 10) { self.readPasteboard(); self.readScreens(); self.readApps(); self.followResolution() }
                if self.tick.isMultiple(of: 20) { self.readMenus() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A locked Mac sleeps its display after a few seconds whatever else is asked, which ends the capture
    /// halfway through the password. Every few seconds, say someone is there.
    @MainActor private func holdLockScreen() {
        guard isLocked() == true else { return }
        IOPMAssertionDeclareUserActivity("An iPad is viewing the lock screen" as CFString, kIOPMUserActiveLocal, &userActive)
    }

    /// The session is marked only while it is locked.
    func isLocked() -> Bool? {
        (CGSessionCopyCurrentDictionary() as? [String: Any]).map { $0["CGSSessionScreenIsLocked"] as? Bool == true }
    }

    func pointer() -> PointerPosition {
        let bounds = area
        guard let location = CGEvent(source: nil)?.location, bounds.contains(location) else {
            return PointerPosition(visible: false, point: ScreenPoint(x: 0, y: 0))
        }
        return PointerPosition(visible: true, point: ScreenPoint(CGPoint(x: (location.x - bounds.minX) / bounds.width, y: (location.y - bounds.minY) / bounds.height)))
    }

    func pointerShape(fresh: Bool) -> PointerShape? {
        lock.withLock {
            guard fresh || shapeIsNew else { return nil }
            shapeIsNew = false
            return shape
        }
    }

    @MainActor private func readShape() {
        // Apple marks this as "to be deprecated". It is still the only way to learn another app's pointer.
        let cursor = NSCursor.currentSystem ?? .arrow
        let bounds = area
        let points = cursor.image.size
        // The iPad takes shapes up to 1024 pixels.
        let scale = min(CGFloat(size.0) / max(bounds.width, 1), 1024 / max(points.width, points.height, 1))
        guard let image = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: NSAffineTransform(transform: AffineTransform(scale: scale))]),
              let next = PointerDrawing(image, hotX: Int(cursor.hotSpot.x * scale), hotY: Int(cursor.hotSpot.y * scale)), next != drawn,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), png.count <= 512 * 1024 else { return }
        drawn = next
        let made = PointerShape(hotX: UInt16(clamping: next.hotX), hotY: UInt16(clamping: next.hotY),
                                width: UInt16(clamping: max(1, Int(points.width * scale))), height: UInt16(clamping: max(1, Int(points.height * scale))), png: png)
        lock.withLock { shape = made; shapeIsNew = true }
    }

    @MainActor private func readPasteboard() {
        let board = NSPasteboard.general
        guard board.changeCount != pasteboardSeen else { return }
        pasteboardSeen = board.changeCount
        // Password managers mark what they copy. It stays on this Mac.
        let hidden = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].map { NSPasteboard.PasteboardType($0) }
        guard board.availableType(from: hidden) == nil else { return }
        var clip = Clip(text: board.string(forType: .string), rtf: board.data(forType: .rtf), html: board.data(forType: .html), png: board.data(forType: .png))
        if let link = board.string(forType: .URL), link.hasPrefix("http") { clip.url = link }      // never a path to a file on this Mac
        // Screenshots and most apps offer a picture only as TIFF. A copied file's icon is not its contents.
        if clip.png == nil, board.availableType(from: [.fileURL]) == nil, let tiff = board.data(forType: .tiff) {
            clip.png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        if clip.size > Clip.limit { clip = Clip(text: clip.text) }
        guard !clip.isEmpty else { return }
        lock.withLock { copied = clip }
    }

    func newClip() -> Clip? { lock.withLock { defer { copied = nil }; return copied } }

    /// Done before it returns, so that a Command-V sent after the clipboard cannot get there first.
    func setClipboard(_ clip: Clip) {
        DispatchQueue.main.sync { [self] in put(clip) }
    }

    func setClipboard(_ clip: Clip, done: @escaping @Sendable () -> Void) {
        DispatchQueue.main.async { [self] in
            put(clip)
            done()
        }
    }

    private func put(_ clip: Clip) {
        let item = NSPasteboardItem()
        if let text = clip.text ?? clip.url { item.setString(text, forType: .string) }
        if let url = clip.url { item.setString(url, forType: .URL) }
        for (data, type) in [(clip.rtf, NSPasteboard.PasteboardType.rtf), (clip.html, .html), (clip.png, .png)] { if let data { item.setData(data, forType: type) } }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        pasteboardSeen = NSPasteboard.general.changeCount        // do not send it straight back
    }

    @MainActor private func followResolution() {
        let c = configuration()
        guard (c.width, c.height) != size else { return }
        size = (c.width, c.height)
        let display = display, window = lock.withLock { alone?.window }
        Task {
            guard let stream = lock.withLock({ self.stream }),
                  let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            // A screen just made may not be listed yet. Measuring it again in a moment tries again.
            if window == nil, !content.displays.contains(where: { $0.displayID == display }) { await MainActor.run { size = (0, 0) }; return }
            // The filter holds the old measurements, so it is made again.
            if let window, let one = content.windows.first(where: { $0.windowID == window }) {
                try? await stream.updateContentFilter(SCContentFilter(desktopIndependentWindow: one))
            } else if let shared = content.displays.first(where: { $0.displayID == display }) {
                try? await stream.updateContentFilter(SCContentFilter(display: shared, excludingWindows: []))
            }
            try? await stream.updateConfiguration(c)
        }
    }

    var hasMicrophone: Bool { MicOutput.device() != nil }

    func speak(_ data: Data?) {
        let mic = lock.withLock {
            if data == nil { defer { microphone = nil }; return microphone }
            if microphone == nil { microphone = MicOutput() }
            return microphone
        }
        if let data { mic?.add(data) } else { mic?.stop() }
    }

    func fileFolder() -> URL? { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first }

    /// Finder gives no folder away through Accessibility, so it is asked, which macOS allows once the person at the
    /// Mac has agreed. Asked away from the server, which must keep sending the picture that shows that question.
    func deliver(_ file: URL, to place: FilePlace, done: @escaping @Sendable (URL) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            if place == .open {
                NSWorkspace.shared.open(file)
                return done(file)
            }
            // With no window, or without permission, it stays in Downloads, and the iPad is told so.
            guard let folder = Self.frontFinderFolder(), folder.standardizedFileURL != file.deletingLastPathComponent().standardizedFileURL
            else { return done(file) }
            var to = folder.appending(path: file.lastPathComponent), n = 1
            let ext = file.pathExtension, stem = file.deletingPathExtension().lastPathComponent
            while FileManager.default.fileExists(atPath: to.path) {
                n += 1
                to = folder.appending(path: ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            }
            do { try FileManager.default.moveItem(at: file, to: to) } catch { return done(file) }
            done(to)
        }
    }

    // MARK: File search and reading

    func searchFiles(_ query: String) -> [FoundFile] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let home = rawHome.resolvingSymlinksInPath().standardizedFileURL
        let rawPrefix = rawHome.path.hasSuffix("/") ? rawHome.path : rawHome.path + "/"
        let homePrefix = home.path.hasSuffix("/") ? home.path : home.path + "/"

        let ask = Process(), heard = Pipe()
        ask.executableURL = URL(filePath: "/usr/bin/mdfind")
        ask.arguments = ["-onlyin", home.path, "-name", trimmed]
        ask.standardOutput = heard
        ask.standardError = FileHandle.nullDevice
        guard (try? ask.run()) != nil else { return [] }
        let data = heard.fileHandleForReading.readDataToEndOfFile()
        ask.waitUntilExit()
        guard ask.terminationStatus == 0 else { return [] }

        var results: [FoundFile] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let path = String(line)
            if path.hasPrefix(rawPrefix) {
                let rawParts = path.dropFirst(rawPrefix.count).split(separator: "/")
                if rawParts.contains(where: { $0.hasPrefix(".") }) || rawParts.first == "Library" { continue }
            }
            let resolved = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(homePrefix), resolved.path.count > homePrefix.count else { continue }
            let relative = String(resolved.path.dropFirst(homePrefix.count))
            let parts = relative.split(separator: "/")
            guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }), parts.first != "Library" else { continue }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { continue }
            let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let modified = (attrs[.modificationDate] as? Date) ?? .distantPast
            results.append(FoundFile(path: relative, name: resolved.lastPathComponent, size: size, modified: modified))
            if results.count >= 200 { break }
        }
        return results
    }

    func resolveHomeFile(_ relativePath: String) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\0") else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
        let homePrefix = home.path.hasSuffix("/") ? home.path : home.path + "/"
        let candidate = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: relativePath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard candidate.path.hasPrefix(homePrefix), candidate.path.count > homePrefix.count else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              FileManager.default.isReadableFile(atPath: candidate.path) else { return nil }
        return candidate
    }

    private static func frontFinderFolder() -> URL? {
        let ask = Process(), heard = Pipe()
        ask.executableURL = URL(filePath: "/usr/bin/osascript")
        ask.arguments = ["-e", "tell application \"Finder\" to get POSIX path of (target of front Finder window as alias)"]
        ask.standardOutput = heard
        ask.standardError = FileHandle.nullDevice
        guard (try? ask.run()) != nil else { return nil }
        let data = heard.fileHandleForReading.readDataToEndOfFile()
        ask.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        return ask.terminationStatus == 0 && !path.isEmpty ? URL(filePath: path, directoryHint: .isDirectory) : nil
    }

    // MARK: Screens

    @MainActor private func readScreens() {
        let found = NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { Displays.One(id: $0.uint32Value, name: screen.localizedName) }
        }
        // Virtual screens are offered as "Extra screen", not under their own numbers. Not while fitting the iPad.
        var listed = found.filter { !Stage.ids.contains($0.id) }
        if !options.fitsViewer, VirtualDisplay.missing == nil, Stage.canExtend(for: self) { listed.append(Displays.One(id: Self.extraScreen, name: "Extra screen")) }
        lock.withLock { screens = listed }
    }

    /// Not offered while a screen is made to fit the iPad, because the others then show the same as it.
    func displays() -> Displays? {
        lock.withLock {
            // A screen that is not one of the listed ones is the extra one.
            let current = screens.contains(where: { $0.id == shown }) ? shown : Self.extraScreen
            guard screens.count > 1, screens.contains(where: { $0.id == current }) else { return nil }
            return Displays(current: current, all: screens)
        }
    }

    func show(display id: UInt32) {
        if id == Self.extraScreen { return extend() }
        Task { @MainActor in Stage.rest(for: self) }
        let known = lock.withLock {
            guard screens.contains(where: { $0.id == id }) else { return false }
            shown = id
            alone = nil
            return true
        }
        guard known else { return }
        Task { @MainActor in
            size = (0, 0)
            followResolution()
        }
    }

    // MARK: Typing

    /// Only where the box is, never what is in it.
    /// Asked of another app, which may be slow to answer, so it is done off the main thread.
    @MainActor private func readField() {
        let screen = area
        fieldReader.async { [weak self] in
            let found = Self.focusedField().map { box in
                CGRect(x: (box.minX - screen.minX) / screen.width, y: (box.minY - screen.minY) / screen.height, width: box.width / screen.width, height: box.height / screen.height)
            }
            let onIt = found.map { CGRect(x: 0, y: 0, width: 1, height: 1).contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
            self?.lock.withLock { self?.field = onIt ? found : nil }
        }
    }

    private static func focusedField() -> CGRect? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)                 // a busy app must not hold up the picture
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var out: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
        }
        guard let found = value(system, kAXFocusedUIElementAttribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        let element = found as! AXUIElement
        guard let role = value(element, kAXRoleAttribute) as? String, [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              let at = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(at as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    func typingArea() -> CGRect? { lock.withLock { field } }

    // MARK: One window

    /// The part of the Mac being shown: the whole screen, or one window.
    private var area: CGRect { lock.withLock { alone?.frame } ?? CGDisplayBounds(display) }

    /// Ordinary windows on this Mac's screens, the front one first.
    private static func windows() -> [(app: pid_t, window: CGWindowID, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { w in
            guard w[kCGWindowLayer] as? Int == 0, (w[kCGWindowAlpha] as? Double ?? 0) > 0,
                  let app = w[kCGWindowOwnerPID] as? pid_t, let id = w[kCGWindowNumber] as? CGWindowID,
                  let box = w[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box),
                  frame.width >= 100, frame.height >= 60 else { return nil }
            return (app, id, frame)
        }
    }

    func showWindow(app id: UInt32) {
        guard id != 0 else { return setAlone(nil) }
        guard lock.withLock({ open.all.contains { $0.id == id } }),
              let found = Self.windows().first(where: { $0.app == pid_t(bitPattern: id) }) else { return }
        bringForward(app: id)
        setAlone((id, found.window, found.frame))
    }

    func windowShown() -> UInt32 { lock.withLock { alone?.app ?? 0 } }

    private func setAlone(_ next: (app: UInt32, window: CGWindowID, frame: CGRect)?) {
        lock.withLock { alone = next }
        Task { @MainActor in
            // The window shown before goes back to how it was.
            if resized?.window != next?.window {
                resized?.restore()
                let (viewer, gone) = lock.withLock { (self.viewer, stopped) }
                resized = gone ? nil : next.flatMap { ResizedWindow(app: pid_t(bitPattern: $0.app), window: $0.window, frame: $0.frame, viewer: viewer) }
                if let updated = resized?.currentFrame {
                    lock.withLock { if alone?.window == next?.window { alone?.frame = updated } }
                }
            }
            size = (0, 0)
            followResolution()
        }
    }

    /// Keeps up with the window as it moves or changes size, and goes back to the whole screen once it has gone.
    @MainActor private func followWindow() {
        guard let now = lock.withLock({ alone }) else { return }
        guard let found = Self.windows().first(where: { $0.window == now.window }) else { return setAlone(nil) }
        guard found.frame != now.frame else { return }
        lock.withLock { alone?.frame = found.frame }
        followResolution()
    }

    // MARK: Pictures of windows

    func windowPictures(_ each: @escaping @Sendable (UInt32, Data) -> Void, done: @escaping @Sendable () -> Void) {
        let apps = Set(lock.withLock { open.all.map(\.id) })
        // The list is front to back, so the first window met for an app is its front one.
        var front: [CGWindowID: UInt32] = [:], seen: Set<UInt32> = []
        for window in Self.windows() {
            let app = UInt32(bitPattern: window.app)
            if apps.contains(app), seen.insert(app).inserted { front[window.window] = app }
        }
        Task {
            defer { done() }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
            for window in content.windows {
                guard let app = front[window.windowID], window.frame.width > 0, window.frame.height > 0 else { continue }
                let scale = min(1, CGFloat(WindowPicture.side) / max(window.frame.width, window.frame.height))
                let shot = SCStreamConfiguration()
                shot.width = max(1, Int(window.frame.width * scale))
                shot.height = max(1, Int(window.frame.height * scale))
                shot.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: shot),
                      let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else { continue }
                each(app, jpeg)
            }
        }
    }

    // MARK: Apps

    @MainActor private func readApps() {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let found = running.compactMap { app in app.localizedName.map { RunningApps.One(id: UInt32(bitPattern: app.processIdentifier), name: $0) } }
        let front = NSWorkspace.shared.frontmostApplication.map { UInt32(bitPattern: $0.processIdentifier) } ?? 0
        lock.withLock { open = RunningApps(current: front, all: found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
    }

    func runningApps() -> RunningApps? { lock.withLock { open.all.isEmpty ? nil : open } }

    /// Opening it again is what brings it forward: asking it to activate is refused to a helper in the background.
    func activate(app id: UInt32) {
        guard lock.withLock({ open.all.contains { $0.id == id } }) else { return }
        // Choosing another app while one window is shown moves on to that app's window.
        if let shown = lock.withLock({ alone?.app }), shown != id { showWindow(app: id); return }
        bringForward(app: id)
    }

    private func bringForward(app id: UInt32) {
        Task { @MainActor in
            guard let url = NSRunningApplication(processIdentifier: pid_t(bitPattern: id))?.bundleURL else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Installed apps

    /// Where each listed app is, so that what opens is what was listed.
    private var installed: [String: URL] = [:]

    func applications() -> [MacApplication] {
        let files = FileManager.default
        let folders = ["/Applications", "/System/Applications", files.homeDirectoryForCurrentUser.appending(path: "Applications").path]
        var found: [String: (name: String, url: URL)] = [:]
        // One level of folders too, which is where Utilities and vendors' folders are.
        for folder in folders.map({ URL(filePath: $0) }) {
            let top = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let inside = top.filter { $0.pathExtension != "app" }.flatMap { (try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] }
            for url in (top + inside) where url.pathExtension == "app" {
                guard let id = Bundle(url: url)?.bundleIdentifier, found[id] == nil else { continue }
                found[id] = (files.displayName(atPath: url.path).replacing(/\.app$/, with: ""), url)
            }
        }
        lock.withLock { installed = found.mapValues(\.url) }
        return found.map { MacApplication(id: $0.key, name: $0.value.name) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func launch(application: String) {
        guard let url = lock.withLock({ installed[application] }) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Menus

    private var frontApp: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    @MainActor private func readMenus() {
        guard let app = frontApp else { return }
        menuReader.async { [weak self] in
            let found = MacMenus.bar(of: app)
            self?.lock.withLock { self?.menus = found }
        }
    }

    func menuBar() -> MacMenuBar? { lock.withLock { menus } }
    func menuItems(_ path: [Int]) -> [MacMenuItem] { frontApp.map { MacMenus.items(of: $0, at: path) } ?? [] }
    func chooseMenu(app name: String, path: [Int], title: String) {
        guard let app = frontApp, app.localizedName.map({ String($0.prefix(200)) }) == name else { return }
        MacMenus.press(in: app, at: path, saying: title)
    }

    // MARK: Size

    func sizes() -> ScreenSizes? { DisplaySize.sizes(display) }
    func use(_ size: ScreenSize) { DisplaySize.use(size, on: display, for: self) }

    var hasSound: Bool { true }

    func sound(_ send: (@Sendable (Data) -> Void)?) {
        let next = send.map { MacSound(display: display, send: $0) }
        let old = lock.withLock { defer { soundCapture = next }; return soundCapture }
        old?.stop()
    }

    func wakeInfo() -> WakeInfo? { Waker.info() }
    func addresses() -> [String] { Reach.addresses() }
    func helperVersion() -> HelperVersion? {
        let info = Bundle.main.infoDictionary ?? [:]
        return HelperVersion(text: "\(info["CFBundleShortVersionString"] ?? "") \(info["CFBundleVersion"] ?? "")")
    }

    func coveredBy() -> String? {
        let bounds = CGDisplayBounds(display), system = ["Window Server", "loginwindow", "ScreenSaverEngine"]
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] ?? []
        return windows.lazy.compactMap { w -> String? in
            guard (w[kCGWindowLayer] as? Int ?? 0) >= 1000, (w[kCGWindowAlpha] as? Double ?? 0) >= 0.99,
                  let name = w[kCGWindowOwnerName] as? String, !system.contains(name),
                  let box = w[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box), frame.contains(bounds) else { return nil }
            return name
        }.first
    }

    // MARK: Input

    /// One screen more, beside the Mac's own, shaped like the iPad.
    private func extend() {
        guard !options.fitsViewer else { return }
        let (viewer, rate) = lock.withLock { (self.viewer, tuned.rate) }
        Task { @MainActor in
            guard let id = await Stage.extend(FittedScreen.sizes(width: viewer.width, height: viewer.height), rate: rate, for: self),
                  !lock.withLock({ stopped }) else { return }
            lock.withLock { shown = id; alone = nil }
            size = (0, 0)
            followResolution()
        }
    }

    func handle(_ event: InputEvent) {
        let bounds = area
        // A click must never land on a window that covers the one shown, which the iPad cannot see. It brings the
        // app forward instead, and the next click goes through.
        if case .button(_, true, _, let at) = event, let shown = lock.withLock({ alone }) {
            let point = CGPoint(x: bounds.minX + at.unit.x * bounds.width, y: bounds.minY + at.unit.y * bounds.height)
            if let top = Self.windows().first(where: { $0.frame.contains(point) }), top.app != pid_t(bitPattern: shown.app) {
                activate(app: shown.app)
                return
            }
        }
        input.handle(event, on: bounds)
    }
    func releaseAll() { input.releaseAll() }
}

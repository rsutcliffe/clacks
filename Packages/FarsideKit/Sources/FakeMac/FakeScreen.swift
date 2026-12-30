import CoreGraphics
import CoreMedia
import FastLink
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The same desktop, shared through the real helper session and encoder.
public final class FakeScreen: SharedScreen, @unchecked Sendable {
    private let desktop: FakeDesktop
    private let queue = DispatchQueue(label: "fakemac.screen", qos: .userInteractive)
    private var timer: (any DispatchSourceTimer)?
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)
    private var shapeSent = false
    private var clipboardSeen: String
    private let own: ScreenSize
    /// Pretends another app is filling the screen.
    public var cover: String?
    /// Says it changed size while the picture stays as it was.
    public var keepsPicture = false
    private var claimed: ScreenSize?

    public init(desktop: FakeDesktop) {
        self.desktop = desktop
        clipboardSeen = desktop.clipboardText
        own = ScreenSize(width: desktop.width / 2, height: desktop.height / 2, pixelWidth: desktop.width / 2 * 2)
    }

    public func sizes() -> ScreenSizes? {
        ScreenSizes(own: own, now: claimed ?? ScreenSize(width: desktop.width / 2, height: desktop.height / 2, pixelWidth: desktop.width / 2 * 2),
                    // In no order, as a real Mac lists them.
                    all: desktop.sizes.shuffled().map { ScreenSize(width: $0.0, height: $0.1, pixelWidth: $0.0 * 2) })
    }

    public func use(_ size: ScreenSize) {
        guard desktop.sizes.contains(where: { $0 == (size.width, size.height) }) else { return }
        if keepsPicture { claimed = size } else { desktop.useSize((size.width, size.height)) }
    }

    public func coveredBy() -> String? { cover }
    /// Pretends to be at the lock screen.
    public var locked = false
    public func isLocked() -> Bool? { locked }

    /// A steady tone, in place of a Mac's sound.
    public var hasSound: Bool { true }
    private var tone: (any DispatchSourceTimer)?
    public func sound(_ send: (@Sendable (Data) -> Void)?) {
        queue.sync {
            tone?.cancel()
            tone = nil
            guard let send else { return }
            var phase = 0
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 0.01, leeway: .nanoseconds(0))
            timer.setEventHandler {
                var data = Data(capacity: 1_920)
                for _ in 0..<480 {
                    let v = UInt16(bitPattern: Int16(8_000 * sin(Double(phase) * 2 * .pi * 440 / SoundBuffer.rate)))
                    phase += 1
                    for _ in 0..<2 { data.append(UInt8(v & 0xFF)); data.append(UInt8(v >> 8)) }
                }
                send(data)
            }
            timer.resume()
            tone = timer
        }
    }

    public var wake: WakeInfo?
    public var wakeTakes = 0.0
    public var onFit: (@Sendable (Int, Int) -> Void)?
    public var otherAddresses: [String] = []
    public var apps: RunningApps?
    /// Window pictures by app, none unless a test or the pretend Mac gives some.
    public var pictures: [UInt32: Data] = [:]
    public func windowPictures(_ each: @escaping @Sendable (UInt32, Data) -> Void, done: @escaping @Sendable () -> Void) {
        for (app, jpeg) in pictures { each(app, jpeg) }
        done()
    }
    /// A plain coloured card, for trying the app by hand.
    public static func samplePicture(red: Double, green: Double, blue: Double) -> Data {
        let context = CGContext(data: nil, width: 480, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 300))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
    public var field: CGRect?
    /// Installed apps, none unless given, and those asked to open.
    public var installed: [MacApplication] = []
    public var onLaunch: (@Sendable (String) -> Void)?
    public func applications() -> [MacApplication] { installed }
    public func launch(application: String) { onLaunch?(application) }
    /// Menus to offer, none unless given: the bar, and each menu's lines by its path.
    public var menus: (bar: MacMenuBar, lines: [[Int]: [MacMenuItem]])?
    public func menuBar() -> MacMenuBar? { menus?.bar }
    public func menuItems(_ path: [Int]) -> [MacMenuItem] { menus?.lines[path] ?? [] }
    public func chooseMenu(app: String, path: [Int], title: String) {
        guard menus?.bar.app == app, let last = path.last, let lines = menus?.lines[Array(path.dropLast())], lines.indices.contains(last), lines[last].title == title else { return }
        desktop.note("menu chose \(title)")
    }
    /// A small set of menus, for trying the app by hand.
    public static let sampleMenus: (bar: MacMenuBar, lines: [[Int]: [MacMenuItem]]) = (
        MacMenuBar(app: "Notes", titles: ["File", "Edit", "View"]),
        [[0]: [MacMenuItem("New Note", shortcut: "\u{2318}N"), MacMenuItem("Export", hasSubmenu: true), .separator, MacMenuItem("Close", shortcut: "\u{2318}W")],
         [0, 1]: [MacMenuItem("PDF"), MacMenuItem("Markdown", enabled: false)],
         [1]: [MacMenuItem("Undo", shortcut: "\u{2318}Z"), .separator, MacMenuItem("Check Spelling", marked: true)],
         [2]: [MacMenuItem("Show Toolbar", marked: true)]])
    private var alone: UInt32 = 0
    public func showWindow(app: UInt32) { alone = app == 0 || apps?.all.contains { $0.id == app } == true ? app : alone }
    public func windowShown() -> UInt32 { alone }
    public func typingArea() -> CGRect? { field }
    public func runningApps() -> RunningApps? { apps }
    public func activate(app: UInt32) { if apps?.all.contains(where: { $0.id == app }) == true { apps?.current = app } }
    /// Screens to choose between, none unless a test gives some.
    public var screens: Displays?
    public func displays() -> Displays? { screens }
    public func show(display: UInt32) { if screens?.all.contains(where: { $0.id == display }) == true { screens?.current = display } }
    public func addresses() -> [String] { otherAddresses }
    public var version: HelperVersion?
    public func helperVersion() -> HelperVersion? { version }
    public var onTune: (@Sendable (Int, Bool, Bool) -> Void)?
    public func tune(framesPerSecond: Int, fullColour: Bool, highRange: Bool) { onTune?(framesPerSecond, fullColour, highRange) }
    public func fit(width: Int, height: Int) { onFit?(width, height) }
    public func wakeInfo() -> WakeInfo? { Thread.sleep(forTimeInterval: wakeTakes); return wake }

    public func start(onFrame: @escaping @Sendable (CVPixelBuffer, CMTime) -> Void, onEnd: @escaping @Sendable () -> Void) async throws {
        queue.sync {
            var seen = -1
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / 60)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let version = desktop.version
                guard version != seen, let picture = picture() else { return }
                seen = version
                onFrame(picture, CMClockGetTime(CMClockGetHostTimeClock()))
            }
            timer.resume()
            self.timer = timer
        }
    }

    public func stop() {
        queue.async { self.timer?.cancel(); self.timer = nil; self.tone?.cancel(); self.tone = nil }
        if sizes()?.now != own { use(own) }
    }

    private func picture() -> CVPixelBuffer? {
        desktop.withPicture { pixels, width, height in
            if poolSize != (width, height) {
                poolSize = (width, height)
                CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width,
                                                  kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pool)
            }
            var buffer: CVPixelBuffer?
            guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let base = CVPixelBufferGetBaseAddress(buffer)!, stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height { memcpy(base + y * stride, pixels + y * width, width * 4) }
            return buffer
        }
    }

    public func pointer() -> PointerPosition {
        let p = desktop.pointerPosition
        return PointerPosition(visible: true, point: ScreenPoint(CGPoint(x: p.x / CGFloat(desktop.width), y: p.y / CGFloat(desktop.height))))
    }

    public func pointerShape(fresh: Bool) -> PointerShape? {
        guard fresh || !shapeSent else { return nil }
        shapeSent = true
        let context = CGContext(data: nil, width: 48, height: 72, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.addLines(between: [CGPoint(x: 4, y: 68), CGPoint(x: 4, y: 14), CGPoint(x: 17, y: 26), CGPoint(x: 40, y: 26)])
        context.closePath()
        context.setLineWidth(4)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setFillColor(gray: 0, alpha: 1)
        context.drawPath(using: .fillStroke)
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return PointerShape(hotX: 4, hotY: 4, width: 48, height: 72, png: data as Data)
    }

    public func handle(_ event: InputEvent) {
        func pixel(_ p: ScreenPoint) -> CGPoint { CGPoint(x: p.unit.x * CGFloat(desktop.width), y: p.unit.y * CGFloat(desktop.height)) }
        switch event {
        case .move(let p): desktop.move(to: pixel(p))
        case .button(let button, let down, let clicks, let p):
            desktop.button(button == .left ? .left : button == .right ? .right : .middle, down: down, at: pixel(p))
            if down, clicks > 1 { desktop.note("click number \(clicks)") }
        case .scroll(_, let dy, _): desktop.scroll(by: -Double(dy) / 32)
        case .key(let code, let down, let modifiers, _):
            guard down else { return }
            if modifiers.isDisjoint(with: [.command, .control, .option]), let text = Self.characters[code] {
                desktop.type(modifiers.contains(.shift) ? text.uppercased() : text)
            } else if code == MacKey.delete { desktop.deleteBack() } else { desktop.note("key \(code) \(Self.names(modifiers))") }
        case .nudge(let dx, let dy): desktop.note("nudge \(dx) \(dy)")
        case .press(_, let down): desktop.note("press \(down)")
        case .pen(let phase, _, let pressure, let x, let y, _): desktop.note("pen \(phase) \(pressure) \(x) \(y)")
        case .text(let text, let modifiers):
            if modifiers.isEmpty { desktop.type(text) } else { desktop.note("shortcut \(Self.names(modifiers))+\(text)") }
        }
    }

    public func releaseAll() { desktop.note("released all") }

    public var folder: URL?
    public var searchableFiles: [FoundFile] = []
    public var fileRoot: URL?
    public var resolvedFiles: [String: URL] = [:]
    public var hasMicrophone = false
    public func speak(_ data: Data?) { if let data { desktop.note("heard \(data.count > 0)") } else { desktop.note("microphone off") } }
    public func fileFolder() -> URL? { folder }
    public func deliver(_ file: URL, to place: FilePlace, done: @escaping @Sendable (URL) -> Void) {
        desktop.note("deliver \(place) \(file.lastPathComponent)")
        done(file)
    }
    public func searchFiles(_ query: String) -> [FoundFile] {
        guard !query.isEmpty else { return searchableFiles }
        return searchableFiles.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
        }
    }
    public func resolveHomeFile(_ relativePath: String) -> URL? {
        if let direct = resolvedFiles[relativePath] { return direct }
        guard let fileRoot, !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("..") else { return nil }
        let candidate = fileRoot.appending(path: relativePath).standardizedFileURL
        let rootStd = fileRoot.standardizedFileURL.path
        guard candidate.path == rootStd || candidate.path.hasPrefix(rootStd + "/") else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return candidate
    }

    public func newClip() -> Clip? {
        if let clip = desktop.takeCopied() { return clip }
        let now = desktop.clipboardText
        guard now != clipboardSeen else { return nil }
        clipboardSeen = now
        return Clip(text: now)
    }

    public func setClipboard(_ clip: Clip) {
        desktop.received(clip)
        guard let text = clip.text ?? clip.url else { return }
        clipboardSeen = text
        desktop.setClipboard(text)
    }

    private static func names(_ m: KeyModifiers) -> String {
        [(KeyModifiers.command, "command"), (.control, "control"), (.option, "option"), (.shift, "shift")].filter { m.contains($0.0) }.map(\.1).joined(separator: "+")
    }

    private static let characters: [UInt16: String] = {
        var t: [UInt16: String] = [MacKey.returnKey: "\n", 49: " "]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz1234567890".enumerated() { t[MacKey.code(hid: 4 + i)!] = String(c) }
        return t
    }()
}

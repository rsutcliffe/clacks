import CoreMedia
import Foundation
import Network

/// What the server shares: the real desktop in the helper, a drawn one in tests. Called on the server's queue.
public protocol SharedScreen: AnyObject, Sendable {
    /// Starts delivering frames. `onEnd` runs if capture stops by itself.
    func start(onFrame: @escaping @Sendable (CVPixelBuffer, CMTime) -> Void, onEnd: @escaping @Sendable () -> Void) async throws
    func stop()
    func pointer() -> PointerPosition
    /// The pointer's look, or nil when it has not changed since the last call. `fresh` asks for it regardless.
    func pointerShape(fresh: Bool) -> PointerShape?
    func handle(_ event: InputEvent)
    /// Lets go of anything the iPad was holding down when it went away.
    func releaseAll()
    /// Text copied on this Mac since the last call.
    /// What has been copied on the Mac since the last time of asking.
    func newClip() -> Clip?
    func setClipboard(_ clip: Clip)
    /// The same, without keeping the caller waiting. `done` is called once it is set.
    func setClipboard(_ clip: Clip, done: @escaping @Sendable () -> Void)
    /// Where files from the iPad are put. Nil if none are taken.
    func fileFolder() -> URL?
    /// Takes a file that has arrived there to where the iPad asked. `done` gets where it ended up.
    func deliver(_ file: URL, to place: FilePlace, done: @escaping @Sendable (URL) -> Void)
    /// Captures at this fraction of full width and height, for a slow link.
    func shrink(_ factor: Double)
    /// False when the Mac does not let this click and type, which otherwise fails without a word.
    func takesInput() -> Bool
    /// Whether there is somewhere to play the iPad's microphone.
    var hasMicrophone: Bool { get }
    /// Samples as for sound, or nil when the iPad has stopped speaking.
    func speak(_ data: Data?)
    /// Nil when this screen cannot change size. Called every second, so it must be quick.
    func sizes() -> ScreenSizes?
    /// Until `stop`, which puts the Mac's own size back. A size that cannot be used changes nothing.
    func use(_ size: ScreenSize)
    /// The app filling the whole screen over everything else, so that its picture is all there is to see. Called every second.
    func coveredBy() -> String?
    /// Whether the Mac is at its lock screen, nil when that cannot be told. Called every second.
    func isLocked() -> Bool?
    var hasSound: Bool { get }
    /// Starts sending the Mac's sound to `send`, or stops when nil. `stop` also ends it.
    func sound(_ send: (@Sendable (Data) -> Void)?)
    func wakeInfo() -> WakeInfo?
    /// Other names and numbers this Mac can be reached by. May take a moment.
    func addresses() -> [String]
    /// Which helper this is, nil where there is none to name.
    func helperVersion() -> HelperVersion?
    /// Nil when there is nothing to choose between. Called every second, so it must be quick.
    func displays() -> Displays?
    /// Switches to another of them. One that is not there changes nothing.
    func show(display: UInt32)
    /// Nil where they cannot be listed. Called every second, so it must be quick.
    func runningApps() -> RunningApps?
    /// Brings one of them to the front. One that is not there changes nothing.
    func activate(app: UInt32)
    /// Shows only that app's window, or the whole screen again for 0.
    func showWindow(app: UInt32)
    /// The front app's menus, nil where they cannot be read. Called every second, so it must be quick.
    func menuBar() -> MacMenuBar?
    /// The lines of one menu. May take a moment, and is not called on the server's queue.
    func menuItems(_ path: [Int]) -> [MacMenuItem]
    /// Picks a line, if that app is still in front and the line still says that.
    func chooseMenu(app: String, path: [Int], title: String)
    /// A small JPEG of each open app's front window, one call an app, then `done`.
    func windowPictures(_ each: @escaping @Sendable (UInt32, Data) -> Void, done: @escaping @Sendable () -> Void)
    /// Every installed app. May take a moment, and is not called on the server's queue.
    func applications() -> [MacApplication]
    /// Opens one, or brings it forward.
    func launch(application: String)
    /// The app whose window is being shown on its own, 0 for none. It can end by itself, when the window closes.
    func windowShown() -> UInt32
    /// The box being typed in, in the screen shown, 0 to 1 from the top left. Nil for none. Called often, so it must be quick.
    func typingArea() -> CGRect?
    /// The viewer's size in points. A screen that can take its shape does.
    func fit(width: Int, height: Int)
    /// How often the viewer can draw, and whether it can show colour for every pixel.
    func tune(framesPerSecond: Int, fullColour: Bool, highRange: Bool)
    /// Searches files in the user's home folder matching `query`. Called off the server's queue.
    func searchFiles(_ query: String) -> [FoundFile]
    /// Resolves a relative path inside the user's home folder, or nil if invalid/outside.
    func resolveHomeFile(_ relativePath: String) -> URL?
}

extension SharedScreen {
    public func coveredBy() -> String? { nil }
    public func isLocked() -> Bool? { nil }
    public var hasSound: Bool { false }
    public func sound(_ send: (@Sendable (Data) -> Void)?) {}
    public func wakeInfo() -> WakeInfo? { nil }
    public func addresses() -> [String] { [] }
    public func helperVersion() -> HelperVersion? { nil }
    public func displays() -> Displays? { nil }
    public func show(display: UInt32) {}
    public func runningApps() -> RunningApps? { nil }
    public func activate(app: UInt32) {}
    public func fileFolder() -> URL? { nil }
    public func deliver(_ file: URL, to place: FilePlace, done: @escaping @Sendable (URL) -> Void) { done(file) }
    public func shrink(_ factor: Double) {}
    public func takesInput() -> Bool { true }
    public var hasMicrophone: Bool { false }
    public func speak(_ data: Data?) {}
    public func showWindow(app: UInt32) {}
    public func menuBar() -> MacMenuBar? { nil }
    public func menuItems(_ path: [Int]) -> [MacMenuItem] { [] }
    public func chooseMenu(app: String, path: [Int], title: String) {}
    public func windowPictures(_ each: @escaping @Sendable (UInt32, Data) -> Void, done: @escaping @Sendable () -> Void) { done() }
    public func windowShown() -> UInt32 { 0 }
    public func applications() -> [MacApplication] { [] }
    public func launch(application: String) {}
    public func typingArea() -> CGRect? { nil }
    public func fit(width: Int, height: Int) {}
    public func tune(framesPerSecond: Int, fullColour: Bool, highRange: Bool) {}
    public func searchFiles(_ query: String) -> [FoundFile] { [] }
    public func resolveHomeFile(_ relativePath: String) -> URL? { nil }
}

public struct FastServerStatus: Sendable, Equatable {
    public var deviceName: String?
    public var framesPerSecond = 0
    public var megabitsPerSecond = 0.0
    public var encodeMs = 0.0
    /// From capture on the Mac to the iPad confirming it has the frame.
    public var ageMs = 0.0
    public init() {}
}

public extension SharedScreen {
    func setClipboard(_ clip: Clip, done: @escaping @Sendable () -> Void) {
        setClipboard(clip)
        done()
    }
}

extension FastServerStatus {
    /// Several windows of one device are one line on the Mac: what they send adds up, and the slowest is what is felt.
    static func combined(_ all: [FastServerStatus]) -> FastServerStatus {
        var sum = all.first ?? FastServerStatus()
        for next in all.dropFirst() {
            sum.framesPerSecond += next.framesPerSecond
            sum.megabitsPerSecond += next.megabitsPerSecond
            sum.encodeMs = max(sum.encodeMs, next.encodeMs)
            sum.ageMs = max(sum.ageMs, next.ageMs)
        }
        return sum
    }
}

/// Listens for paired iPads. A new one takes over from the last, so a dropped iPad can always come back.
public final class FastServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "farside.server", qos: .userInteractive)
    private let makeScreen: @Sendable () -> any SharedScreen
    private let port: UInt16
    private let serviceName: String?
    private var listener: NWListener?
    private var quicListener: NWListener?
    private let closing = DispatchGroup()      // listeners cancelled but still holding the port
    private var starts = 0
    private var keys: [PairedKey] = []
    private var fingerprint: Data?
    private let quicReplay = Quic.ReplayCache()
    /// With one, QUIC is offered too, on the same port number. Set before `start`.
    public var identity: QuicIdentity?
    /// Also reachable straight over wireless, with no shared network. Takes effect at the next `start`.
    public var peerToPeer = false
    /// The connected device's windows, one visit each. An older app has one, with no number.
    private var visits: [(session: FastSession, device: String, keyID: Data?, window: Int?, status: FastServerStatus?)] = []
    /// Oldest first. These have not shown a key yet.
    private var pending: [(link: any Link, address: String)] = []
    public var onStatus: (@MainActor (FastServerStatus) -> Void)?
    public var onProblem: (@MainActor (String) -> Void)?
    var speaksCapabilities = true      // off in tests, to stand in for an older helper
    /// Wakes another Mac on this network for a paired device.
    public var sendWake: @Sendable ([String]) -> Void = { WakeSignal.send($0, to: ["255.255.255.255"]) }

    public init(port: UInt16 = FastLinkInfo.port, serviceName: String?, makeScreen: @escaping @Sendable () -> any SharedScreen) {
        self.port = port; self.serviceName = serviceName; self.makeScreen = makeScreen
    }

    /// Starts, or restarts with a changed set of paired devices. Anyone connected is dropped, so a removed device cannot stay.
    public func start(keys: [PairedKey]) {
        queue.async { [self] in
            stopNow()
            guard !keys.isEmpty else { return }
            let start = starts
            // Binding before the old listener has let go fails with "address already in use".
            closing.notify(queue: queue) { [self] in if start == starts { listen(keys: keys) } }
        }
    }

    private func listen(keys: [PairedKey]) {
        do {
            let parameters = linkParameters(keys: keys)
            parameters.allowLocalEndpointReuse = true
            parameters.includePeerToPeer = peerToPeer
            let next = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
            if let serviceName { next.service = NWListener.Service(name: serviceName, type: FastLinkInfo.serviceType) }
            next.newConnectionHandler = { [weak self] in self?.accept($0) }
            next.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state { self?.report("Clacks cannot listen for your iPad: \(error.localizedDescription)") }
            }
            next.start(queue: queue)
            listener = next
            self.keys = keys
            listenForQuic()
        } catch { report("Clacks cannot listen for your iPad: \(error.localizedDescription)") }
    }

    private func cancel(_ old: NWListener?) {
        guard let old else { return }
        closing.enter()
        old.stateUpdateHandler = { [closing] state in
            if case .cancelled = state { old.stateUpdateHandler = nil; closing.leave() }
        }
        old.cancel()
    }

    public func stop() { queue.async { self.stopNow() } }

    /// Tells the iPad the person at the Mac ended it, so it does not reconnect by itself.
    public func disconnect() { queue.async { self.visits.forEach { $0.session.end() } } }
    /// Drops the iPad so that it comes straight back, to a newly made screen.
    public func reconnect() { queue.async { self.visits.forEach { $0.session.close() } } }

    private func stopNow() {
        starts += 1
        cancel(listener)
        listener = nil
        cancel(quicListener)
        quicListener = nil
        fingerprint = nil
        if !visits.isEmpty {
            visits.forEach { $0.session.end() }
            Task { @MainActor in self.onStatus?(FastServerStatus()) }
        }
        visits = []
        pending.forEach { $0.link.cancel() }
        pending = []
    }

    /// Without it everything still works over the first way in, so a failure here is not reported.
    private func listenForQuic() {
        guard let identity = identity?.load() else { return }
        let parameters = Quic.listening(identity.identity)
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = peerToPeer
        guard let next = try? NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!) else { return }
        next.newConnectionGroupHandler = { [weak self] in self?.accept($0) }
        next.start(queue: queue)
        quicListener = next
        fingerprint = identity.fingerprint
    }

    /// True when the connection was still waiting to show its key.
    @discardableResult private func removePending(_ link: any Link) -> Bool {
        guard let i = pending.firstIndex(where: { $0.link === link }) else { return false }
        pending.remove(at: i)
        return true
    }

    private static func address(_ endpoint: NWEndpoint?) -> String {
        if case .hostPort(let host, _) = endpoint { "\(host)" } else { "" }
    }

    private func report(_ text: String) { Task { @MainActor in self.onProblem?(text) } }

    private func wait(for link: any Link, from address: String) {
        // The oldest gives way, first from the same address, so silent connections cannot keep a paired device out.
        let same = pending.filter { $0.address == address }
        if let oldest = (same.count >= 4 ? same.first : pending.count >= 32 ? pending.first : nil)?.link {
            removePending(oldest)
            oldest.cancel()
        }
        pending.append((link, address))
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak link] in if let link, self?.removePending(link) == true { link.cancel() } }
    }

    /// From a connection that has shown its key.
    private func received(_ type: UInt8, _ payload: Data, on link: any Link, keyID: Data? = nil) {
        if removePending(link) {
            // Waking another Mac starts no visit, so whoever is viewing this one is left alone.
            if type == MessageType.wake.rawValue, !payload.isEmpty, payload.count <= 24, payload.count % 6 == 0 {
                sendWake(WakeSignal.addresses(payload))
                link.send(frame(.woken)) { link.cancel() }
                return
            }
            guard type == MessageType.hello.rawValue, let hello = try? Hello.decode(payload), hello.version == FastLinkInfo.version
            else { link.cancel(); return }
            begin(link, hello, keyID: keyID)
        } else { visit(link)?.handle(type, payload) }
    }

    private func accept(_ connection: NWConnection) {
        wait(for: connection, from: Self.address(connection.endpoint))
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                guard connection.isProperlyEncrypted else { removePending(connection); connection.cancel(); return }
                // Only a device holding a paired key gets this far.
                let keyID = connection.pairedKeyID
                connection.receiveFrames(limit: Clip.limit + 64,
                                         onMessage: { [weak self] in self?.received($0, $1, on: connection, keyID: keyID) },
                                         onEnd: { [weak self] in self?.ended(connection) })
            case .failed, .cancelled: ended(connection)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    /// Anyone can finish a QUIC handshake, so nothing is listened to until the proof of a paired key has arrived.
    private func accept(_ group: NWConnectionGroup) {
        let link = QuicLink(group, queue: queue)
        // By the caller's address, so that one stranger cannot push out everyone else who comes this way.
        let caller = (group.descriptor as? NWMultiplexGroup)?.members.first
        wait(for: link, from: "quic \(Self.address(caller))")
        let waiting = Visit()
        group.newConnectionHandler = { [weak self, weak link] stream in
            guard let self, let link else { return }
            link.hold(stream)
            stream.start(queue: queue)
            stream.receiveFrames(limit: Clip.limit + 64, onMessage: { [weak self, weak link, weak stream] type, payload in
                guard let self, let link, let stream else { return }
                switch MessageType(rawValue: type) {
                case .channel where payload.first == Quic.video: link.video = stream
                case .channel where payload.first == Quic.sound: link.sound = stream
                case .channel where payload.first == Quic.bulk: link.bulk = stream
                case .proof where link.control == nil:
                    guard let fingerprint,
                          let keyID = Quic.isPaired(payload, fingerprint: fingerprint, session: Quic.session(of: link.group), keys: keys, replay: quicReplay)
                    else { removePending(link); link.cancel(); return }
                    link.control = stream
                    waiting.keyID = keyID
                default:
                    // Only the proof opens the way. After it, some things have a stream of their own.
                    let kind = MessageType(rawValue: type)
                    let ownStream = link.control != nil
                        && (stream === link.bulk && [.clip, .clipboard, .filePlace, .fileStart, .fileData, .fileEnd, .searchFiles, .fetchFile].contains(kind)
                            || stream === link.sound && kind == .mic)
                    guard link.control === stream || ownStream else { removePending(link); link.cancel(); return }
                    if type == MessageType.hello.rawValue, waiting.hello == nil, visit(link) == nil { waiting.hello = payload } else { received(type, payload, on: link, keyID: waiting.keyID); return }
                }
                // Greeted once every stream is here, so that no picture goes by the wrong one.
                if link.control != nil, link.video != nil, link.sound != nil, let hello = waiting.hello {
                    waiting.hello = nil
                    received(MessageType.hello.rawValue, hello, on: link, keyID: waiting.keyID)
                }
            }, onEnd: { [weak self, weak link] in if let link { self?.ended(link) } })
        }
        group.stateUpdateHandler = { [weak self, weak link] state in
            guard let link else { return }
            switch state {
            case .failed, .cancelled: self?.ended(link)
            default: break
            }
        }
        group.start(queue: queue)
    }

    private final class Visit: @unchecked Sendable { var hello: Data?; var keyID: Data? }

    private func begin(_ link: any Link, _ hello: Hello, keyID: Data?) {
        // Only further windows of the same device stay. Whoever else is told, so two devices do not keep taking the Mac from each other.
        let stays = { (old: (session: FastSession, device: String, keyID: Data?, window: Int?, status: FastServerStatus?)) in
            let sameKey = old.keyID == nil || keyID == nil || old.keyID == keyID
            return sameKey && old.device == hello.deviceName && old.window != nil && hello.window != nil && old.window != hello.window
        }
        visits.filter { !stays($0) }.forEach { $0.session.end() }
        visits.removeAll { !stays($0) }
        let session = FastSession(link, name: hello.deviceName, knowsSizes: hello.knowsSizes, knowsCover: hello.knowsCover, knowsExtras: hello.knowsExtras, knowsCapabilities: speaksCapabilities && hello.knowsCapabilities, screen: makeScreen(), queue: queue)
        session.fingerprint = fingerprint
        session.onStatus = { [weak self, weak session] status in
            guard let self, let i = visits.firstIndex(where: { $0.session === session }) else { return }
            visits[i].status = status
            let all = FastServerStatus.combined(visits.compactMap(\.status))
            Task { @MainActor in self.onStatus?(all) }
        }
        session.onProblem = { [weak self] in self?.report($0) }
        visits.append((session, hello.deviceName, keyID, hello.window, nil))
        session.start()
    }

    private func visit(_ link: any Link) -> FastSession? { visits.first { $0.session.link === link }?.session }

    private func ended(_ link: any Link) {
        if removePending(link) { link.cancel() }
        guard let gone = visit(link) else { return }
        gone.close()
        visits.removeAll { $0.session === gone }
        if visits.isEmpty { Task { @MainActor in self.onStatus?(FastServerStatus()) } }
    }
}

/// One connected iPad. Everything runs on the server's queue.
final class FastSession: @unchecked Sendable {
    let link: any Link
    var fingerprint: Data?
    private let name: String
    private let knowsSizes: Bool
    private var sentSizes: ScreenSizes?
    private var sentDisplays: Displays?
    private var sentApps: RunningApps?
    private var sentMenus: MacMenuBar?
    /// Reading a busy app's menus can take a second, which must not hold up the picture.
    private let menuQueue = DispatchQueue(label: "farside.menus", qos: .userInitiated)
    private var sentWindow: UInt32 = 0
    private var sendingPictures = false
    /// What was last listed for this iPad. Nothing else is opened.
    private var listed: Set<String> = []
    private var isListing = false
    private var activeFetches: [UInt32: FetchTask] = [:]
    private var incoming: FileTransfer.Incoming?
    private var filePlace = FilePlace.downloads
    private var micDecoder: SoundCodec.Decoder?
    private var sentArea = Data()
    private let knowsCover: Bool
    private var sentCover = ""
    private var sentLocked: Bool?
    private let knowsExtras: Bool
    private var soundSends = 0
    private let knowsCapabilities: Bool
    private var theirs: Capabilities = []
    private var gate = SilenceGate()
    private var soundEncoder: SoundCodec.Encoder?
    private let screen: any SharedScreen
    private let queue: DispatchQueue
    var onStatus: ((FastServerStatus) -> Void)?
    var onProblem: ((String) -> Void)?

    private struct Captured: @unchecked Sendable { var image: CVPixelBuffer; var time: CMTime }
    private var pacer = FramePacer<Captured>()
    private var bitrate = BitrateController()
    private var captureSize = SizeController()
    private var lastMoved = DispatchTime.now(), sharpened = true, boosted = false
    private var encoder: VideoEncoder?
    private var frameRate = 60, fullColour = false
    private var lastFrame: Captured?
    private var sequence: UInt32 = 0
    private var sentAt: [UInt32: (sent: DispatchTime, captured: CMTime)] = [:]
    private var timers: [any DispatchSourceTimer] = []
    private var lastPointer: PointerPosition?
    private var pointerSends = 0
    private var closed = false, ending = false

    private var roundTrips = LatencyStats(), ages = LatencyStats(), encodes = LatencyStats()
    private var bytesThisSecond = 0

    init(_ link: any Link, name: String, knowsSizes: Bool, knowsCover: Bool, knowsExtras: Bool, knowsCapabilities: Bool, screen: any SharedScreen, queue: DispatchQueue) {
        self.link = link; self.name = name; self.knowsSizes = knowsSizes; self.knowsCover = knowsCover; self.knowsExtras = knowsExtras; self.knowsCapabilities = knowsCapabilities; self.screen = screen; self.queue = queue
    }

    func start() {
        Task { [self] in
            do {
                try await screen.start(onFrame: { [weak self] image, time in
                    let frame = Captured(image: image, time: time)
                    guard let self else { return }
                    queue.async { self.lastMoved = .now(); self.sharpened = false; self.captured(frame) }
                }, onEnd: { [weak self] in
                    guard let self else { return }
                    queue.async { self.close() }
                })
                queue.async { self.speak() }
            } catch {
                queue.async { self.onProblem?(error.localizedDescription); self.close() }
            }
        }
    }

    /// Only once the picture is on its way. Until then the iPad hears nothing, and uses Screen Sharing if this fails.
    private func speak() {
        guard !closed, !ending else { return }
        send(.heartbeat, Data())
        every(0.008) { $0.sendPointer() }
        every(0.05) { if let shape = $0.screen.pointerShape(fresh: false) { $0.send(.pointerShape, shape.encode()) } }
        every(0.5) { if let clip = $0.screen.newClip() { $0.send(clip) } }
        every(1) { $0.everySecond() }
        every(0.3) { $0.sendArea(); $0.sendWindow() }
        every(0.1) { $0.sharpen() }
        sendCover()                                       // before the sizes, so a remembered one is not applied under a cover
        sendSizes()
        if let shape = screen.pointerShape(fresh: true) { send(.pointerShape, shape.encode()) }
        if knowsCapabilities { send(.capabilities, Capabilities.mine.encode()) }      // before the sound, so the answer comes first
        if knowsExtras {
            if screen.hasSound { send(.soundReady, Data()) }
            // Asking runs other programs, which must not hold up the picture.
            DispatchQueue.global(qos: .utility).async { [weak self, screen, queue] in
                guard let info = screen.wakeInfo() else { return }
                queue.async { if let self, !self.closed, !self.ending { self.send(.wakeInfo, info.encode()) } }
            }
        }
    }

    func handle(_ type: UInt8, _ payload: Data) {
        guard !closed, !ending else { return }
        do {
            switch MessageType(rawValue: type) {
            case .input: screen.handle(try InputEvent.decode(payload))
            case .ping: send(.pong, Data())
            case .frameReceived:
                var r = ByteReader(payload)
                confirmed(try r.u32())
            case .keyframeRequest:
                encoder?.needsKeyframe = true
                resend()                                       // a still screen sends nothing new by itself
            case .clipboard:
                guard payload.count <= FastLinkInfo.maxClipboard else { throw LinkError.tooLarge }
                setClipboard(Clip(text: String(decoding: payload, as: UTF8.self)))
            case .mic:
                if payload.isEmpty {
                    micDecoder = nil
                    screen.speak(nil)
                } else if screen.hasMicrophone {
                    if micDecoder == nil { micDecoder = SoundCodec.Decoder() }
                    if let data = micDecoder?.decode(payload), !data.isEmpty { screen.speak(data) }
                }
            case .filePlace:
                filePlace = payload.first.flatMap(FilePlace.init) ?? .downloads
            case .fileStart:
                var r = ByteReader(payload)
                let id = try r.u32(), size = UInt64(try r.u32()) << 32 | UInt64(try r.u32())
                incoming?.discard()
                incoming = screen.fileFolder().flatMap { FileTransfer.Incoming(id: id, size: size, name: String(decoding: r.remaining, as: UTF8.self), folder: $0) }
                if incoming == nil { fileDone(id, nil) }
            case .fileData:
                var r = ByteReader(payload)
                let id = try r.u32()
                if incoming?.id == id, incoming?.add(Data(r.remaining)) == false { incoming = nil; fileDone(id, nil) }
            case .fileEnd:
                var r = ByteReader(payload)
                let id = try r.u32()
                if let file = incoming, file.id == id {
                    incoming = nil
                    let place = filePlace
                    filePlace = .downloads
                    let name = file.finish()
                    guard let name, place != .downloads, let folder = screen.fileFolder() else { fileDone(id, name); break }
                    screen.deliver(folder.appending(path: name), to: place) { [weak self, queue] url in
                        // The folder comes back with the name, after a slash, so the iPad can say where it went.
                        queue.async { self?.fileDone(id, url.lastPathComponent + "/" + url.deletingLastPathComponent().lastPathComponent) }
                    }
                }
            case .clip:
                setClipboard(try Clip.decode(payload))
            case .useScreenSize:
                var r = ByteReader(payload)
                screen.use(try ScreenSize.read(&r))
                sentSizes = nil                            // always answered, so the iPad knows when nothing changed
                sendSizes()
            case .capabilities:
                theirs = try Capabilities.decode(payload)
                if theirs.contains(.helperVersion), let version = screen.helperVersion() { send(.helperVersion, Data(version.text.utf8)) }
                if theirs.contains(.health) { send(.health, Data([screen.takesInput() ? 1 : 0])) }
                sendLocked()
                sendDisplays()
                sendApps()
                sendMenus()
                if theirs.contains(.microphone) { send(.micReady, Data([screen.hasMicrophone ? 1 : 0])) }
                if theirs.contains(.quic), let fingerprint { send(.quic, fingerprint) }
                if theirs.contains(.addresses) {
                    DispatchQueue.global(qos: .utility).async { [weak self, screen, queue] in
                        let found = screen.addresses()
                        guard !found.isEmpty else { return }
                        queue.async { if let self, !self.closed, !self.ending { self.send(.addresses, Reach.encode(found)) } }
                    }
                }
            case .viewSize:
                var r = ByteReader(payload)
                let width = Int(try r.u16()), height = Int(try r.u16())
                guard (200...8_192).contains(width), (200...8_192).contains(height) else { throw LinkError.unexpected }
                screen.fit(width: width, height: height)
            case .viewer:
                var r = ByteReader(payload)
                let rate = Int(try r.u16()), flags = try r.u8()
                guard (24...240).contains(rate) else { throw LinkError.unexpected }
                frameRate = min(rate, 120)
                fullColour = flags & 1 != 0
                // Travel mode: the iPad asks for less, so as to use less.
                if flags & 4 != 0 { bitrate = BitrateController(start: 6_000_000, cap: 8_000_000); encoder?.setBitrate(bitrate.current) }
                screen.tune(framesPerSecond: frameRate, fullColour: fullColour, highRange: flags & 2 != 0)
                resend()                                       // a still screen would keep the old picture
            case .window:
                var r = ByteReader(payload)
                screen.showWindow(app: try r.u32())
            case .wantPictures:
                // One round at a time, so asking again and again cannot pile up screenshots.
                guard !sendingPictures else { break }
                sendingPictures = true
                screen.windowPictures({ [weak self, queue] app, jpeg in
                    queue.async {
                        guard let self, !self.closed, !self.ending, jpeg.count <= WindowPicture.maxBytes else { return }
                        var w = ByteWriter(); w.u32(app); self.send(.picture, w.data + jpeg)
                    }
                }, done: { [weak self, queue] in queue.async { self?.sendingPictures = false } })
            case .wantApplications:
                guard !isListing else { break }
                isListing = true
                menuQueue.async { [weak self, screen, queue] in
                    let found = Array(screen.applications().prefix(ApplicationsWire.limit))
                    queue.async {
                        guard let self, !self.closed, !self.ending else { return }
                        self.isListing = false
                        self.listed = Set(found.map(\.id))
                        self.send(.applications, ApplicationsWire.encode(found))
                    }
                }
            case .launch:
                let wanted = try ApplicationsWire.identifier(payload)
                if listed.contains(wanted) { screen.launch(application: wanted) }
            case .openMenu:
                let wanted = try MenuWire.path(payload)
                menuQueue.async { [weak self, screen, queue] in
                    let items = Array(screen.menuItems(wanted.path).prefix(MenuWire.maxItems))
                    queue.async {
                        guard let self, !self.closed, !self.ending, let data = MenuWire.encode(MenuContents(path: wanted.path, items: items)) else { return }
                        self.send(.menuItems, data)
                    }
                }
            case .chooseMenu:
                let wanted = try MenuWire.path(payload)
                guard let app = wanted.app, let title = wanted.title else { throw LinkError.unexpected }
                menuQueue.async { [screen] in screen.chooseMenu(app: app, path: wanted.path, title: title) }
            case .useApp:
                var r = ByteReader(payload)
                screen.activate(app: try r.u32())
            case .useDisplay:
                var r = ByteReader(payload)
                screen.show(display: try r.u32())
                sentSizes = nil
                sendDisplays()
                sendSizes()
            case .setSound:
                soundEncoder = theirs.contains(.compressedSound) ? SoundCodec.Encoder() : nil
                gate = SilenceGate()
                let forward: @Sendable (Data) -> Void = { [weak self] data in self?.queue.async { self?.sendSound(data) } }
                screen.sound(payload.first == 1 ? forward : nil)
            case .searchFiles:
                var r = ByteReader(payload)
                let id = try r.u32()
                guard r.remaining.count <= 256 else { throw LinkError.tooLarge }
                let query = String(decoding: r.remaining, as: UTF8.self)
                menuQueue.async { [weak self, screen, queue] in
                    let found = screen.searchFiles(query)
                    queue.async {
                        guard let self, !self.closed, !self.ending else { return }
                        var w = ByteWriter(); w.u32(id); w.bytes(FoundFileWire.encode(found))
                        self.send(.searchResults, w.data)
                    }
                }
            case .fetchFile:
                var r = ByteReader(payload)
                let id = try r.u32()
                guard !r.remaining.isEmpty, r.remaining.count <= FoundFileWire.maxPath else { throw LinkError.tooLarge }
                let relativePath = String(decoding: r.remaining, as: UTF8.self)
                let task = FetchTask()
                activeFetches[id]?.cancel()
                activeFetches[id] = task
                DispatchQueue.global(qos: .utility).async { [weak self, screen, queue] in
                    self?.runFetch(id: id, relativePath: relativePath, task: task, screen: screen, queue: queue)
                }
            default: throw LinkError.unexpected
            }
        } catch { close() }
    }

    /// Ended on purpose. Holds itself until the iPad has been told, because the server has already let go of it.
    func end() {
        guard !closed, !ending else { return }
        ending = true
        stopTimers()
        cancelFetches()
        screen.releaseAll()
        // Closed a moment later: closing at once can throw the goodbye away if the iPad is still sending.
        link.send(frame(.ended)) { self.queue.asyncAfter(deadline: .now() + 0.2) { self.close() } }
        queue.asyncAfter(deadline: .now() + 0.5) { self.close() }        // a dead network never takes the message
    }

    private func stopTimers() {
        timers.forEach { $0.cancel() }
        timers = []
    }

    private func cancelFetches() {
        activeFetches.values.forEach { $0.cancel() }
        activeFetches = [:]
    }

    func close() {
        guard !closed else { return }
        closed = true
        stopTimers()
        cancelFetches()
        incoming?.discard()
        screen.releaseAll()
        screen.stop()
        encoder = nil
        link.cancel()
    }

    private final class FetchTask: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private let gate = DispatchSemaphore(value: 0)
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() {
            lock.withLock { cancelled = true }
            gate.signal()
        }
        func signalSendDone() { gate.signal() }
        func waitSendDone() { gate.wait() }
    }

    private func runFetch(id: UInt32, relativePath: String, task: FetchTask, screen: any SharedScreen, queue: DispatchQueue) {
        func finishFetch(status: UInt8) {
            queue.async { [weak self] in
                guard let self else { return }
                if self.activeFetches[id] === task { self.activeFetches.removeValue(forKey: id) }
                guard !self.closed, !self.ending, !task.isCancelled else { return }
                var w = ByteWriter(); w.u32(id); w.u8(status)
                self.send(.fetchFileDone, w.data)
            }
        }
        guard !task.isCancelled,
              let url = screen.resolveHomeFile(relativePath),
              let handle = try? FileHandle(forReadingFrom: url) else {
            finishFetch(status: 1)
            return
        }
        defer { try? handle.close() }
        while !task.isCancelled {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: FileTransfer.chunk) } catch {
                finishFetch(status: 1)
                return
            }
            guard let chunk, !chunk.isEmpty else {
                finishFetch(status: 0)
                return
            }
            var w = ByteWriter(); w.u32(id); w.bytes(chunk)
            let frameData = frame(.fetchFileData, w.data)
            queue.async { [weak self] in
                guard let self, !self.closed, !self.ending, !task.isCancelled else {
                    task.signalSendDone()
                    return
                }
                self.link.send(frameData) { task.signalSendDone() }
            }
            task.waitSendDone()
        }
        finishFetch(status: 1)
    }

    private func every(_ seconds: Double, _ body: @escaping (FastSession) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds)
        timer.setEventHandler { [weak self] in if let self, !closed { body(self) } }
        timer.resume()
        timers.append(timer)
    }

    private func send(_ type: MessageType, _ payload: Data) { link.send(frame(type, payload), done: nil) }

    private func captured(_ frame: Captured) {
        guard !closed else { return }
        lastFrame = frame
        if let now = pacer.offer(frame) { encode(now) }
    }

    /// The last frame again, timed from now, so that how long the screen sat still does not count as delay.
    private func resend() {
        if let lastFrame { captured(Captured(image: lastFrame.image, time: CMClockGetTime(CMClockGetHostTimeClock()))) }
    }

    private func encode(_ captured: Captured) {
        let width = CVPixelBufferGetWidth(captured.image), height = CVPixelBufferGetHeight(captured.image)
        // By the frame itself, so a frame captured before a change is still encoded as what it is.
        let highRange = CVPixelBufferGetPixelFormatType(captured.image) == kCVPixelFormatType_ARGB2101010LEPacked
        if encoder?.width != width || encoder?.height != height || encoder?.fps != frameRate || encoder?.fullColour != fullColour
            || encoder?.highRange != highRange {
            do { encoder = try VideoEncoder(width: width, height: height, fps: frameRate, bitrate: bitrate.current, fullColour: fullColour, highRange: highRange) } catch {
                onProblem?(error.localizedDescription)
                close()
                return
            }
            if encoder?.refusedFullColour == true {
                fullColour = false
                screen.tune(framesPerSecond: frameRate, fullColour: false, highRange: highRange)
            }
        }
        let began = DispatchTime.now()
        // Frame times must rise, and the last frame is sent again when a keyframe is asked for on a still screen.
        encoder?.encode(captured.image, at: CMClockGetTime(CMClockGetHostTimeClock())) { [weak self] encoded in
            let took = Double(DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1e6
            guard let self else { return }
            queue.async { self.encoded(encoded, captured, took) }
        }
    }

    /// On a slow link the last thing drawn is soft. Once the screen stops, it is sent once more with room to be sharp.
    private func sharpen() {
        guard !sharpened, pacer.inFlight == 0, bitrate.current <= 4 * BitrateController.floor,
              DispatchTime.now().uptimeNanoseconds - lastMoved.uptimeNanoseconds > 300_000_000 else { return }
        sharpened = true
        boosted = true
        encoder?.setBitrate(bitrate.cap)
        resend()
    }

    private func encoded(_ encoded: EncodedFrame?, _ captured: Captured, _ ms: Double) {
        guard !closed else { return }
        if boosted { boosted = false; encoder?.setBitrate(bitrate.current) }
        guard let encoded else {
            encoder?.needsKeyframe = true
            if let next = pacer.finished() { encode(next) }
            return
        }
        encodes.add(ms)
        sequence &+= 1
        sentAt[sequence] = (.now(), captured.time)
        var message = encoded.config.map { frame(.videoConfig, $0.encode()) } ?? Data()
        var w = ByteWriter()
        w.u32(sequence); w.u8(encoded.isKeyframe ? 1 : 0); w.bytes(encoded.data)
        message.append(frame(.videoFrame, w.data))
        bytesThisSecond += message.count
        link.send(message, done: nil)
    }

    private func confirmed(_ number: UInt32) {
        guard let times = sentAt.removeValue(forKey: number) else { return }
        roundTrips.add(Double(DispatchTime.now().uptimeNanoseconds - times.sent.uptimeNanoseconds) / 1e6)
        ages.add((CMClockGetTime(CMClockGetHostTimeClock()) - times.captured).seconds * 1000)
        if let next = pacer.finished() { encode(next) }
    }

    /// Skipped while the network is behind. The next one says where the pointer is now, which is all that matters.
    private func sendPointer() {
        let now = screen.pointer()
        guard now != lastPointer, pointerSends < 4 else { return }
        lastPointer = now
        pointerSends += 1
        link.send(frame(.pointer, now.encode())) { [weak self] in self?.queue.async { self?.pointerSends -= 1 } }
    }

    /// Dropped while the network is behind, so sound never piles up behind the picture.
    private func sendSound(_ data: Data) {
        guard !closed, !ending, gate.passes(data), soundSends < 12 else { return }
        let messages = soundEncoder.map { $0.encode(data).map { frame(.soundPacket, $0) } } ?? [frame(.sound, data)]
        for message in messages {
            soundSends += 1
            link.send(message) { [weak self] in self?.queue.async { self?.soundSends -= 1 } }
        }
    }

    private func sendCover() {
        guard knowsCover else { return }
        let cover = String((screen.coveredBy() ?? "").prefix(60))
        guard cover != sentCover else { return }
        sentCover = cover
        send(.covered, Data(cover.utf8))
    }

    private func sendLocked() {
        guard theirs.contains(.lockState), let locked = screen.isLocked(), locked != sentLocked else { return }
        sentLocked = locked
        send(.locked, Data([locked ? 1 : 0]))
    }

    private func sendDisplays() {
        guard theirs.contains(.displays), let displays = screen.displays(), displays != sentDisplays else { return }
        sentDisplays = displays
        send(.displays, displays.encode())
    }

    private func sendWindow() {
        let shown = screen.windowShown()
        guard theirs.contains(.window), shown != sentWindow else { return }
        sentWindow = shown
        var w = ByteWriter(); w.u32(shown)
        send(.window, w.data)
    }

    private func sendApps() {
        guard theirs.contains(.apps), let apps = screen.runningApps(), apps != sentApps else { return }
        sentApps = apps
        send(.apps, apps.encode())
    }

    private func sendMenus() {
        guard theirs.contains(.menus), let menus = screen.menuBar(), menus != sentMenus, let data = MenuWire.encode(menus) else { return }
        sentMenus = menus
        send(.menus, data)
    }

    /// An iPad that knows only text is given the text, or the link.
    private func send(_ clip: Clip) {
        if theirs.contains(.clips), clip.isRich, clip.size <= Clip.limit { return send(.clip, clip.encode()) }
        guard let text = clip.text ?? clip.url, text.utf8.count <= FastLinkInfo.maxClipboard else { return }
        send(.clipboard, Data(text.utf8))
    }

    /// The name it was saved under, or nil if it was not saved.
    private func fileDone(_ id: UInt32, _ name: String?) {
        var w = ByteWriter(); w.u32(id); w.bytes(Data((name ?? "").utf8))
        send(.fileDone, w.data)
    }

    private func sendArea() {
        guard theirs.contains(.focus) else { return }
        let area = FieldArea.encode(screen.typingArea())
        guard area != sentArea else { return }
        sentArea = area
        send(.focus, area)
    }

    private func sendSizes() {
        guard knowsSizes, let sizes = screen.sizes(), sizes != sentSizes else { return }
        sentSizes = sizes
        if let message = sizes.encode() { send(.screenSizes, message) }
    }

    private func setClipboard(_ clip: Clip) {
        // An older app sends Command-V without waiting to be told, so the clipboard has to be set before the next message is read.
        guard theirs.contains(.quicStreams) else { return screen.setClipboard(clip) }
        screen.setClipboard(clip) { [weak self, queue] in
            queue.async { if let self, !self.closed, !self.ending { self.send(.clipAck, Data()) } }
        }
    }

    private func everySecond() {
        send(.heartbeat, Data())
        sendCover()
        sendLocked()
        sendDisplays()
        sendApps()
        sendMenus()
        sendSizes()
        var status = FastServerStatus()
        status.deviceName = name
        status.framesPerSecond = roundTrips.count
        status.megabitsPerSecond = Double(bytesThisSecond) * 8 / 1e6
        status.encodeMs = encodes.average
        status.ageMs = ages.average
        onStatus?(status)
        if let next = bitrate.update(averageMs: roundTrips.average, fastestMs: roundTrips.fastest, frames: roundTrips.count,
                                     sentBitsPerSecond: Double(bytesThisSecond) * 8) { encoder?.setBitrate(next) }
        if let factor = captureSize.update(bitrate: bitrate.current, cap: bitrate.cap) { screen.shrink(factor) }
        pacer.limit = FramePacer<Captured>.window(roundTripMs: bitrate.bestRoundTrip, framesPerSecond: frameRate)
        // The confirmation's own way back is taken off, leaving capture to arrival.
        if theirs.contains(.timing), ages.count > 0, bitrate.bestRoundTrip.isFinite {
            var w = ByteWriter(); w.u16(UInt16(min(max(ages.percentile(0.5) - bitrate.bestRoundTrip / 2, 0), 60_000).rounded()))
            send(.timing, w.data)
        }
        roundTrips.reset(); ages.reset(); encodes.reset()
        bytesThisSecond = 0
    }
}

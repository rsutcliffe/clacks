import CoreMedia
import Foundation
import Network
import QuartzCore

public enum FastEvent: Sendable {
    case size(width: Int, height: Int)
    /// A compressed frame, marked to be shown the moment it is decoded.
    case frame(VideoSample)
    case pointer(PointerPosition)
    case pointerShape(PointerShape)
    case clipboard(String)
    case clip(Clip)
    /// The helper takes pictures, links and styled text.
    case clipsReady
    /// The helper takes files.
    case filesReady
    /// A sent file can also go to the front Finder window, or be opened.
    case filePlacesReady
    /// The helper can search and send files from the Mac's home folder.
    case fileSearchReady
    /// The Mac does not let the helper click and type.
    case inputBlocked
    /// The helper takes mouse movements and a pencil.
    case preciseReady
    /// The helper can send pictures of the open windows.
    case picturesReady
    case picture(app: UInt32, jpeg: Data)
    /// The helper can list and open installed apps.
    case launcherReady
    case applications([MacApplication])
    /// The helper takes a microphone, and whether that Mac has somewhere to play it.
    case micReady(Bool)
    /// Sent at the start, after every change, and in answer to `use`. An older helper never sends it.
    case sizes(ScreenSizes)
    /// The app now filling the Mac's screen over everything else, or nil when nothing is.
    case covered(String?)
    /// Whether the Mac is at its lock screen. An older helper never sends it.
    case locked(Bool)
    /// This helper can send the Mac's sound.
    case soundReady
    /// Arrives only while asked for with `useSound`.
    case sound(Data)
    case wakeInfo(WakeInfo)
    case addresses([String])
    /// Nil from a helper too old to say.
    /// How long the last `ping` took, in milliseconds.
    case roundTrip(Int)
    case helperVersion(HelperVersion?)
    case displays(Displays)
    case apps(RunningApps)
    /// The app whose window is shown on its own, 0 for the whole screen.
    case window(UInt32)
    /// The box being typed in on the Mac, or none.
    case typingAt(CGRect?)
    /// The fingerprint to come back with over QUIC.
    case quic(Data, streams: Bool)
    /// Milliseconds from capture on the Mac to a frame reaching here. An older helper never sends it.
    case timing(Int)
    /// The menus of the app at the front. An older helper never sends them.
    case menus(MacMenuBar)
    /// In answer to `openMenu`.
    case menuItems(path: [Int], [MacMenuItem])
}

public struct VideoSample: @unchecked Sendable {
    public let buffer: CMSampleBuffer
    public let isKeyframe: Bool
    /// When it came off the network, on the media clock.
    public let arrived: Double
}

/// The iPad's end of the fast link.
public final class FastClient: @unchecked Sendable {
    private var link: (any Link)?
    private var connection: NWConnection?
    private let host: String, port: UInt16, key: PairedKey
    /// Set when this client comes in over QUIC.
    private let pin: Data?
    private let streams: Bool
    /// Set when the Mac was found by looking nearby, and is reached through its announcement and not an address.
    private let nearby: NWEndpoint?
    /// The cable's interface, to which the connection is then held.
    private let cable: NWInterface?
    private let deviceName: String
    private let queue = DispatchQueue(label: "farside.client", qos: .userInteractive)
    private let onEvent: @Sendable (FastEvent) -> Void

    private var ready: CheckedContinuation<Void, any Error>?
    private var ending: CheckedContinuation<Void, any Error>?
    private var result: Result<Void, any Error>?
    private var format: CMVideoFormatDescription?
    private var waitingForKeyframe = true
    private var lastHeard = DispatchTime.now()
    private var watchdog: (any DispatchSourceTimer)?
    private var movesInFlight = 0
    var speaksCapabilities = true      // off in tests, to stand in for an older app
    private var soundDecoder: SoundCodec.Decoder?
    /// The viewer's size in points, for a helper that can fit its screen to it. Set before connecting.
    public var viewSize: (width: Int, height: Int)?
    /// How often the viewer's screen draws. Set before connecting.
    public var framesPerSecond = 60
    /// Whether the viewer's screen can go brighter than white. Set before connecting.
    public var showsHighRange = false
    /// Use less: neither full colour nor high range, and a lower ceiling on the Mac's side. Set before connecting.
    public var travels = false
    /// Which of this device's windows the connection is for. Set before connecting.
    public var window = 0
    private var waitingMove: InputEvent?
    private let counting = NSLock()
    private var received = 0

    /// Bytes of messages that have arrived since the last call.
    public func takeBytes() -> Int { counting.withLock { defer { received = 0 }; return received } }

    /// With `quic`, the fingerprint the helper gave on an earlier visit, it connects that way instead.
    /// `streams` says the helper takes the extra stream and the bound proof, as `.quic` said on an earlier visit.
    public init(host: String, port: UInt16 = FastLinkInfo.port, key: PairedKey, quic: Data? = nil, streams: Bool = false, nearby: NWEndpoint? = nil, cable: NWInterface? = nil, deviceName: String, onEvent: @escaping @Sendable (FastEvent) -> Void) {
        self.host = host; self.port = port; self.key = key; pin = quic; self.streams = streams; self.nearby = nearby; self.cable = cable
        self.deviceName = deviceName
        self.onEvent = onEvent
    }

    /// Returns once the Mac has accepted this device. Gives up after `timeout`, so the app can fall back to Screen Sharing.
    public func connect(timeout: Double = 3) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                queue.async { [self] in
                    if result != nil { continuation.resume(throwing: LinkError.closed); return }     // closed before it began
                    ready = continuation
                    begin()
                    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        if self?.ready != nil { self?.finish(.failure(LinkError.unreachable("The Mac helper did not answer."))) }
                    }
                }
            }
        } onCancel: { close() }
    }

    /// Runs until the connection ends. Returns normally only when the person at the Mac ended it.
    public func waitUntilEnded() async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in if let result { continuation.resume(with: result) } else { ending = continuation } }
        }
    }

    public func close() { queue.async { self.finish(.failure(LinkError.closed)) } }

    // MARK: Sending

    public func send(_ event: InputEvent) {
        queue.async { [self] in
            guard result == nil else { return }
            if case .move = event {
                if movesInFlight >= 2 { waitingMove = event } else { sendMove(event) }
                return
            }
            if let move = waitingMove { waitingMove = nil; send(.input, move.encode()) }
            send(.input, event.encode())
        }
    }

    /// Times a round trip on the link itself. The answer arrives as `.roundTrip`. False with a helper too old to answer.
    public func ping() async -> Bool {
        await withCheckedContinuation { waiter in
            queue.async { [self] in
                if answersPings, result == nil, pinged == nil { pinged = .now(); send(.ping, Data()) }
                waiter.resume(returning: answersPings)
            }
        }
    }
    private var answersPings = false
    private var pinged: DispatchTime?

    /// Waits until the Mac says the clipboard just sent is set. False with a helper too old to say, or after five seconds.
    public func clipboardTaken() async -> Bool {
        await withCheckedContinuation { waiter in
            queue.async { [self] in
                guard newerHelper, result == nil else { waiter.resume(returning: false); return }
                let ask = taken.add { waiter.resume(returning: $0) }
                queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.taken.expire(ask) }
            }
        }
    }
    private var taken = Waiters()
    private var newerHelper = false
    private func answerTaken(_ yes: Bool) { taken.answer(yes) }

    /// Only after `clipsReady`.
    public func send(_ clip: Clip) throws {
        guard clip.size <= Clip.limit else { throw LinkError.refused("That is too big for the clipboard. The limit is 8 MB.") }
        queue.async { self.send(.clip, clip.encode()) }
    }

    /// Only after `micReady(true)`. 48 kHz, two channels, 16-bit. Nil says the microphone is off.
    public func speak(_ data: Data?) {
        queue.async { [self] in
            guard let data else { micEncoder = nil; send(.mic, Data()); return }
            if micEncoder == nil { micEncoder = SoundCodec.Encoder() }
            for packet in micEncoder?.encode(data) ?? [] { send(.mic, packet) }
        }
    }
    private var micEncoder: SoundCodec.Encoder?

    /// Only after `filesReady`, and one at a time. Returns the name the Mac saved it under. With a `place` other
    /// than Downloads, which needs `filePlacesReady`, the name is followed by a slash and the folder it went to.
    public func send(file url: URL, to place: FilePlace = .downloads) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard size <= FileTransfer.limit else { throw LinkError.refused("That file is too big. The limit is 4 GB.") }
        let id = UInt32.random(in: 1 ... .max)
        var start = ByteWriter()
        start.u32(id); start.u32(UInt32(size >> 32)); start.u32(UInt32(truncatingIfNeeded: size)); start.bytes(Data(url.lastPathComponent.utf8))
        if place != .downloads { try await sent(.filePlace, Data([place.rawValue])) }
        try await sent(.fileStart, start.data)
        while let piece = try handle.read(upToCount: FileTransfer.chunk), !piece.isEmpty {
            try Task.checkCancellation()
            var w = ByteWriter(); w.u32(id); w.bytes(piece)
            try await sent(.fileData, w.data)                  // one piece on the way at a time, so input gets through between
        }
        let name: String = try await withCheckedThrowingContinuation { waiter in
            queue.async { [self] in
                guard result == nil else { return waiter.resume(throwing: LinkError.closed) }
                fileWaiter[id] = waiter
                var w = ByteWriter(); w.u32(id)
                send(.fileEnd, w.data)
            }
        }
        guard !name.isEmpty else { throw LinkError.refused("The Mac could not save that file.") }
        return name
    }

    /// Returns once the network has taken it.
    private func sent(_ type: MessageType, _ payload: Data) async throws {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard result == nil, let link else { return waiter.resume(throwing: LinkError.closed) }
                link.send(frame(type, payload)) { waiter.resume() }
            }
        }
    }

    public func sendClipboard(_ text: String) throws {
        guard text.utf8.count <= FastLinkInfo.maxClipboard else { throw LinkError.refused("That is too much text for the clipboard. The limit is 1 MB.") }
        queue.async { self.send(.clipboard, Data(text.utf8)) }
    }

    /// Only after the Mac has said which sizes it has.
    public func use(_ size: ScreenSize) { queue.async { self.send(.useScreenSize, size.encode()) } }

    /// Only after `displays`.
    public func show(display: UInt32) { queue.async { var w = ByteWriter(); w.u32(display); self.send(.useDisplay, w.data) } }

    /// Only after `apps`.
    public func activate(app: UInt32) { queue.async { var w = ByteWriter(); w.u32(app); self.send(.useApp, w.data) } }

    /// Only after `picturesReady`.
    public func askForPictures() { queue.async { self.send(.wantPictures, Data()) } }

    /// Only after `launcherReady`. Answered with `applications`.
    public func askForApplications() { queue.async { self.send(.wantApplications, Data()) } }

    /// Only one that was listed.
    public func launch(application: String) { queue.async { self.send(.launch, Data(application.utf8)) } }

    /// Only after `apps`. 0 shows the whole screen again.
    /// `viewSize` is the viewer's size now, which the window on the Mac is made to match.
    public func showWindow(app: UInt32, viewSize: (width: Int, height: Int)? = nil) {
        queue.async {
            if let viewSize, app != 0 { self.sendViewSize(viewSize) }
            var w = ByteWriter(); w.u32(app); self.send(.window, w.data)
        }
    }

    /// The helper refuses a size outside these limits and ends the visit, so none is sent.
    private func sendViewSize(_ size: (width: Int, height: Int)) {
        guard (200...8_192).contains(size.width), (200...8_192).contains(size.height) else { return }
        var w = ByteWriter()
        w.u16(UInt16(size.width)); w.u16(UInt16(size.height))
        send(.viewSize, w.data)
    }

    /// Only after `menus`. Answered with `menuItems`.
    public func openMenu(_ path: [Int]) { queue.async { if let data = MenuWire.encode(MenuPath(path: path)) { self.send(.openMenu, data) } } }

    /// Only after `menus`.
    public func chooseMenu(app: String, path: [Int], title: String) {
        queue.async { if let data = MenuWire.encode(MenuPath(path: path, app: app, title: title)) { self.send(.chooseMenu, data) } }
    }

    /// Only after `soundReady`.
    public func useSound(_ on: Bool) { queue.async { self.send(.setSound, Data([on ? 1 : 0])) } }

    /// Only after `fileSearchReady`. Searches files in the Mac's home folder.
    public func searchFiles(_ query: String) async throws -> [FoundFile] {
        let queryData = Data(query.utf8)
        guard queryData.count <= 256 else { throw LinkError.refused("That search is too long.") }
        let id = UInt32.random(in: 1 ... .max)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                queue.async { [self] in
                    guard result == nil, link != nil else { waiter.resume(throwing: LinkError.closed); return }
                    searchWaiters[id] = waiter
                    var w = ByteWriter(); w.u32(id); w.bytes(queryData)
                    send(.searchFiles, w.data)
                }
            }
        } onCancel: {
            queue.async { [self] in
                searchWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    /// Only after `fileSearchReady`. Downloads a file resolved from `searchFiles` to `destination`.
    public func fetchFile(
        _ relativePath: String,
        to destination: URL,
        progress: @escaping @Sendable (UInt64) -> Void = { _ in }
    ) async throws {
        let pathData = Data(relativePath.utf8)
        guard !pathData.isEmpty, pathData.count <= FoundFileWire.maxPath else {
            throw LinkError.refused("That file path is invalid.")
        }
        let id = UInt32.random(in: 1 ... .max)
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, any Error>) in
                queue.async { [self] in
                    guard result == nil, link != nil else {
                        continuation.finish(throwing: LinkError.closed)
                        started.resume(throwing: LinkError.closed)
                        return
                    }
                    fetchStreams[id] = continuation
                    var w = ByteWriter(); w.u32(id); w.bytes(pathData)
                    send(.fetchFile, w.data)
                    started.resume()
                }
            }
            var completed = false
            defer { if !completed { try? FileManager.default.removeItem(at: destination) } }
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw LinkError.refused("Could not create the destination file.")
            }
            let handle = try FileHandle(forWritingTo: destination)
            var handleOpen = true
            defer { if handleOpen { try? handle.close() } }
            var written: UInt64 = 0
            for try await chunk in stream {
                try Task.checkCancellation()
                try handle.write(contentsOf: chunk)
                written += UInt64(chunk.count)
                progress(written)
            }
            try handle.close()
            handleOpen = false
            completed = true
        } onCancel: {
            queue.async { [self] in
                fetchStreams.removeValue(forKey: id)?.finish(throwing: CancellationError())
            }
        }
    }

    var isDecodingSound: Bool { queue.sync { soundDecoder != nil } }

    /// The decoder lost its place.
    public func requestKeyframe() { queue.async { self.askForKeyframe() } }

    private func askForKeyframe() {
        waitingForKeyframe = true
        send(.keyframeRequest, Data())
    }

    private func sendMove(_ event: InputEvent) {
        movesInFlight += 1
        link?.send(frame(.input, event.encode())) { [weak self] in
            self?.queue.async {
                guard let self else { return }
                self.movesInFlight -= 1
                if let next = self.waitingMove { self.waitingMove = nil; self.sendMove(next) }
            }
        }
    }

    private func send(_ type: MessageType, _ payload: Data) { link?.send(frame(type, payload), done: nil) }

    // MARK: Receiving, on the queue

    private func begin() {
        if let pin { beginQuic(pin) } else { beginTCP() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in      // the Mac speaks every second, so silence means the link is gone
            guard let self, ready == nil, DispatchTime.now().uptimeNanoseconds - lastHeard.uptimeNanoseconds > 5_000_000_000 else { return }
            finish(.failure(LinkError.closed))
        }
        timer.resume()
        watchdog = timer
    }

    private var unreachable: LinkError { .unreachable("The Mac helper is not reachable, or no longer accepts this device.") }
    private var greeting: Data { Hello(version: FastLinkInfo.version, deviceName: deviceName, knowsCapabilities: speaksCapabilities, window: window).encode() }

    private func listen(to stream: NWConnection) {
        stream.receiveFrames(limit: FastLinkInfo.maxMessage, onMessage: { [weak self] in self?.handle($0, $1) },
                             onEnd: { [weak self] in self?.finish(.failure(LinkError.closed)) })
    }

    private func beginTCP() {
        let parameters = linkParameters(keys: [key])
        parameters.includePeerToPeer = nearby != nil && cable == nil
        parameters.requiredInterface = cable
        let connection = NWConnection(to: nearby ?? .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!), using: parameters)
        self.connection = connection
        link = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, let connection = self.connection else { return }
            switch state {
            case .ready:
                guard connection.isProperlyEncrypted else { finish(.failure(LinkError.refused("The connection was not encrypted as expected."))); return }
                send(.hello, greeting)
            // Only before the Mac has spoken. After that the reading ends by itself, and first hands over what
            // had arrived, which may be the Mac's goodbye.
            case .failed, .waiting: if ready != nil { finish(.failure(unreachable)) }
            default: break
            }
        }
        connection.start(queue: queue)
        listen(to: connection)
    }

    private func beginQuic(_ pin: Data) {
        let parameters = Quic.calling(pin, queue: queue)
        parameters.includePeerToPeer = nearby != nil && cable == nil
        parameters.requiredInterface = cable
        let endpoint = nearby ?? .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        let group = NWConnectionGroup(with: NWMultiplexGroup(to: endpoint), using: parameters)
        let quic = QuicLink(group, queue: queue)
        link = quic
        group.newConnectionHandler = { $0.cancel() }                 // the helper opens none
        group.stateUpdateHandler = { [weak self, weak quic] state in
            guard let self, let quic else { return }
            switch state {
            case .ready where quic.control == nil:
                var opened: [NWConnection] = []
                for _ in 0..<(self.streams ? 4 : 3) {
                    guard let stream = NWConnection(from: quic.group) else { finish(.failure(unreachable)); return }
                    stream.start(queue: queue)
                    listen(to: stream)
                    quic.hold(stream)
                    opened.append(stream)
                }
                quic.control = opened[0]
                opened[1].send(frame(.channel, Data([Quic.video])), done: nil)
                opened[2].send(frame(.channel, Data([Quic.sound])), done: nil)
                // An older helper takes the microphone on the first stream only, and knows no fourth.
                if self.streams {
                    quic.sound = opened[2]
                    quic.bulk = opened[3]
                    send(.proof, Quic.proof(key, fingerprint: pin, session: Quic.session(of: quic.group)))
                    let helloData = greeting
                    opened[3].send(frame(.channel, Data([Quic.bulk]))) { [weak self] in
                        self?.queue.async {
                            guard let self, self.result == nil else { return }
                            self.send(.hello, helloData)
                        }
                    }
                } else {
                    send(.proof, Quic.proof(key, fingerprint: pin, session: nil))
                    send(.hello, greeting)
                }
            case .failed: finish(.failure(unreachable))
            default: break                                           // waiting passes by itself here; the time limit covers the rest
            }
        }
        group.start(queue: queue)
    }

    private var fileWaiter: [UInt32: CheckedContinuation<String, any Error>] = [:]
    private var searchWaiters: [UInt32: CheckedContinuation<[FoundFile], any Error>] = [:]
    private var fetchStreams: [UInt32: AsyncThrowingStream<Data, any Error>.Continuation] = [:]

    private func finish(_ outcome: Result<Void, any Error>) {
        guard result == nil else { return }
        result = outcome
        watchdog?.cancel()
        link?.cancel()
        ready?.resume(with: outcome.flatMap { .failure(LinkError.closed) })
        ready = nil
        ending?.resume(with: outcome)
        ending = nil
        let failureError: any Error = if case .failure(let error) = outcome { error } else { LinkError.closed }
        fileWaiter.values.forEach { $0.resume(throwing: LinkError.closed) }
        fileWaiter = [:]
        searchWaiters.values.forEach { $0.resume(throwing: failureError) }
        searchWaiters = [:]
        fetchStreams.values.forEach { $0.finish(throwing: failureError) }
        fetchStreams = [:]
        answerTaken(false)
    }

    private func handle(_ type: UInt8, _ payload: Data) {
        guard result == nil else { return }
        lastHeard = .now()
        counting.withLock { received += payload.count }
        if let ready { self.ready = nil; ready.resume() }
        do {
            switch MessageType(rawValue: type) {
            case .heartbeat: break
            case .clipAck: answerTaken(true)
            case .health: if payload.first == 0 { onEvent(.inputBlocked) }
            case .pong:
                if let sent = pinged { pinged = nil; onEvent(.roundTrip(Int((DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000))) }
            case .videoConfig:
                let config = try VideoConfig.decode(payload)
                guard let next = Self.format(config) else { throw LinkError.unexpected }
                format = next
                onEvent(.size(width: Int(config.width), height: Int(config.height)))
            case .videoFrame:
                var r = ByteReader(payload)
                let number = try r.u32(), isKeyframe = try r.u8() & 1 == 1
                var w = ByteWriter()
                w.u32(number)
                send(.frameReceived, w.data)
                if waitingForKeyframe, !isKeyframe { return }
                guard let format, let sample = Self.sample(r.remaining, format) else { askForKeyframe(); return }
                waitingForKeyframe = false
                onEvent(.frame(VideoSample(buffer: sample, isKeyframe: isKeyframe, arrived: CACurrentMediaTime())))
            case .pointer: onEvent(.pointer(try PointerPosition.decode(payload)))
            case .pointerShape: onEvent(.pointerShape(try PointerShape.decode(payload)))
            case .clipboard:
                guard payload.count <= FastLinkInfo.maxClipboard else { throw LinkError.tooLarge }
                onEvent(.clipboard(String(decoding: payload, as: UTF8.self)))
            case .fileDone:
                var r = ByteReader(payload)
                let id = try r.u32(), name = String(decoding: r.remaining, as: UTF8.self)
                fileWaiter.removeValue(forKey: id)?.resume(returning: name)
            case .micReady: onEvent(.micReady(payload.first == 1))
            case .clip: onEvent(.clip(try Clip.decode(payload)))
            case .screenSizes: onEvent(.sizes(try ScreenSizes.decode(payload)))
            case .covered: onEvent(.covered(try cleanName(payload).isEmpty ? nil : cleanName(payload)))
            case .locked: onEvent(.locked(payload.first == 1))
            case .soundReady: onEvent(.soundReady)
            case .sound: onEvent(.sound(payload))
            case .capabilities:
                let theirs = try Capabilities.decode(payload)
                if theirs.contains(.compressedSound) { soundDecoder = SoundCodec.Decoder() }
                answersPings = theirs.contains(.ping)
                newerHelper = theirs.contains(.quicStreams)
                var mine = Capabilities.mine
                if soundDecoder == nil { mine.remove(.compressedSound) }
                send(.capabilities, mine.encode())
                if !theirs.contains(.helperVersion) { onEvent(.helperVersion(nil)) }
                if theirs.contains(.clips) { onEvent(.clipsReady) }
                if theirs.contains(.files) { onEvent(.filesReady) }
                if theirs.contains([.files, .filePlaces]) { onEvent(.filePlacesReady) }
                if theirs.contains(.fileSearch) { onEvent(.fileSearchReady) }
                if theirs.contains(.precise) { onEvent(.preciseReady) }
                if theirs.contains(.pictures) { onEvent(.picturesReady) }
                if theirs.contains(.launcher) { onEvent(.launcherReady) }
                if theirs.contains(.viewSize), let viewSize { sendViewSize(viewSize) }
                if theirs.contains(.viewer) {
                    var w = ByteWriter()
                    w.u16(UInt16(clamping: framesPerSecond)); w.u8(travels ? 4 : (FullColour.canDecode ? 1 : 0) | (showsHighRange ? 2 : 0))
                    send(.viewer, w.data)
                }
            case .applications: onEvent(.applications(try ApplicationsWire.decode(payload)))
            case .picture:
                var r = ByteReader(payload)
                let app = try r.u32(), jpeg = Data(payload.dropFirst(4))
                guard jpeg.count <= WindowPicture.maxBytes else { throw LinkError.tooLarge }
                onEvent(.picture(app: app, jpeg: jpeg))
            case .soundPacket:
                if let data = soundDecoder?.decode(payload), !data.isEmpty { onEvent(.sound(data)) }
            case .quic:
                guard payload.count == 32 else { throw LinkError.unexpected }
                onEvent(.quic(Data(payload), streams: newerHelper))
            case .focus: onEvent(.typingAt(try FieldArea.decode(payload)))
            case .menus: onEvent(.menus(try MenuWire.bar(payload)))
            case .menuItems:
                let found = try MenuWire.contents(payload)
                onEvent(.menuItems(path: found.path, found.items))
            case .timing:
                var r = ByteReader(payload)
                onEvent(.timing(Int(try r.u16())))
            case .window:
                var r = ByteReader(payload)
                onEvent(.window(try r.u32()))
            case .apps: onEvent(.apps(try RunningApps.decode(payload)))
            case .displays: onEvent(.displays(try Displays.decode(payload)))
            case .addresses: onEvent(.addresses(try Reach.decode(payload)))
            case .helperVersion: onEvent(.helperVersion(HelperVersion(text: String(decoding: payload, as: UTF8.self))))
            case .wakeInfo: onEvent(.wakeInfo(try WakeInfo.decode(payload)))
            case .searchResults:
                var r = ByteReader(payload)
                let id = try r.u32()
                let waiter = searchWaiters.removeValue(forKey: id)
                do {
                    let found = try FoundFileWire.decode(r.remaining)
                    waiter?.resume(returning: found)
                } catch {
                    waiter?.resume(throwing: error)
                    throw error
                }
            case .fetchFileData:
                var r = ByteReader(payload)
                let id = try r.u32()
                fetchStreams[id]?.yield(Data(r.remaining))
            case .fetchFileDone:
                var r = ByteReader(payload)
                let id = try r.u32(), status = try r.u8()
                let continuation = fetchStreams.removeValue(forKey: id)
                if status == 0 {
                    continuation?.finish()
                } else {
                    continuation?.finish(throwing: LinkError.refused("The Mac could not send that file."))
                }
            case .ended: finish(.success(()))
            default: throw LinkError.unexpected
            }
        } catch { finish(.failure(error)) }
    }

    static func format(_ config: VideoConfig) -> CMVideoFormatDescription? {
        let sets = config.parameterSets.map { $0 as NSData }
        var out: CMFormatDescription?
        let status = withExtendedLifetime(sets) {
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: sets.count,
                parameterSetPointers: sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }, parameterSetSizes: sets.map(\.length),
                nalUnitHeaderLength: Int32(config.nalHeaderLength), extensions: nil, formatDescriptionOut: &out)
        }
        return status == noErr ? out : nil
    }

    static func sample(_ data: Data, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard !data.isEmpty, CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
                                                                customBlockSource: nil, offsetToData: 0, dataLength: data.count,
                                                                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }) == noErr
        else { return nil }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                        sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}

extension FastClient {
    /// Whether a paired helper is listening there. No visit starts, and whoever is viewing is left alone.
    public static func answers(host: String, port: UInt16 = FastLinkInfo.port, key: PairedKey, timeout: Double = 2) async -> Bool {
        await answers(.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!), key: key, timeout: timeout)
    }

    /// The paired Mac among the helpers announcing themselves here, direct wireless included. Only the right Mac
    /// accepts the key, so no name has to match. Nil when none does within `timeout`.
    public static func nearby(key: PairedKey, timeout: Double = 6) async -> NWEndpoint? {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: FastLinkInfo.serviceType, domain: nil), using: parameters)
        let accepted = AsyncStream.makeStream(of: NWEndpoint.self)
        let queue = DispatchQueue(label: "farside.nearby")
        nonisolated(unsafe) var seen: Set<NWEndpoint> = []          // only touched on the queue
        browser.browseResultsChangedHandler = { results, _ in
            for endpoint in results.map(\.endpoint) where seen.insert(endpoint).inserted {
                Task { if await answers(endpoint, key: key, timeout: 4) { accepted.continuation.yield(endpoint) } }
            }
        }
        browser.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { accepted.continuation.finish() }
        defer { browser.cancel() }
        for await endpoint in accepted.stream { return endpoint }
        return nil
    }

    static func answers(_ endpoint: NWEndpoint, key: PairedKey, timeout: Double, through interface: NWInterface? = nil) async -> Bool {
        let parameters = linkParameters(keys: [key])
        parameters.includePeerToPeer = interface == nil
        parameters.requiredInterface = interface
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "farside.answers")
        return await withCheckedContinuation { continuation in
            nonisolated(unsafe) var done = false                 // every callback is on the queue
            let finish: @Sendable (Bool) -> Void = { ok in
                guard !done else { return }
                done = true
                connection.cancel()
                continuation.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(connection.isProperlyEncrypted)
                case .failed, .waiting: finish(false)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
            connection.start(queue: queue)
        }
    }
}

/// Asks a paired helper to wake another Mac. No visit starts.
public enum FastWake {
    public static func send(_ addresses: [String], through host: String, port: UInt16 = FastLinkInfo.port, key: PairedKey) async -> Bool {
        let payload = addresses.compactMap(WakeSignal.bytes).prefix(4).reduce(into: Data()) { $0.append(contentsOf: $1) }
        guard !payload.isEmpty else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: linkParameters(keys: [key]))
        let queue = DispatchQueue(label: "farside.wake")
        return await withCheckedContinuation { continuation in
            nonisolated(unsafe) var done = false                 // every callback is on the queue
            let finish: @Sendable (Bool) -> Void = { ok in
                guard !done else { return }
                done = true
                connection.cancel()
                continuation.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard connection.isProperlyEncrypted else { finish(false); return }
                    connection.send(content: frame(.wake, payload), completion: .idempotent)
                    connection.receiveFrames(limit: 64, onMessage: { type, _ in finish(type == MessageType.woken.rawValue) }, onEnd: { finish(false) })
                case .failed, .waiting: finish(false)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 3) { finish(false) }
            connection.start(queue: queue)
        }
    }
}

/// Those waiting for one answer from the Mac, each giving up on its own time.
struct Waiters {
    private var last = 0
    private var waiting: [Int: (Bool) -> Void] = [:]

    mutating func add(_ waiter: @escaping (Bool) -> Void) -> Int {
        last += 1
        waiting[last] = waiter
        return last
    }

    mutating func expire(_ ask: Int) { waiting.removeValue(forKey: ask)?(false) }

    mutating func answer(_ yes: Bool) {
        let all = waiting.values
        waiting = [:]
        all.forEach { $0(yes) }
    }
}

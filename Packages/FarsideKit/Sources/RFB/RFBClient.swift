import Foundation

public enum RFBEvent: Sendable {
    /// A new screen size. Pixels arrive in this buffer from now on.
    case screen(Framebuffer)
    /// One whole update has been decoded.
    case updated([PixelRect])
    case cursor(CursorImage?)
    /// The pointer moved on the Mac itself.
    case pointer(x: Int, y: Int)
    case name(String)
    case clipboard(String)
}

/// One Screen Sharing connection. `run` signs in, then decodes until the connection ends.
/// Only one screen request is ever outstanding: asking ahead raises the update rate but also the delay.
public final class RFBClient: @unchecked Sendable {
    private enum Pseudo {
        static let cursor: Int32 = -239, desktopSize: Int32 = -223, lastRect: Int32 = -224
        static let pointerPosition: Int32 = -232, name: Int32 = -307
    }

    private let transport: any ByteTransport
    private let reader: StreamReader
    private let input: InputSender
    private let decoder = RectDecoder()
    private let onEvent: @Sendable (RFBEvent) -> Void
    private let credentials: Credentials

    private let lock = NSLock()
    private var wantedDepth: ColourDepth
    private var screen: Framebuffer?
    private var updates = 0, busy: UInt64 = 0, busySince: UInt64?
    private var received = 0

    /// Bytes that have arrived since the last call.
    public func takeBytes() -> Int { lock.withLock { defer { received = 0 }; return received } }

    /// Since the last call: pictures finished, and seconds spent receiving and decoding them. A still screen costs neither,
    /// so time spent here is what tells a slow link from a quiet one.
    public func takeLoad() -> (updates: Int, busy: Double) {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            if let since = busySince { busy += now - since; busySince = now }        // one still arriving counts too
            defer { updates = 0; busy = 0 }
            return (updates, Double(busy) / 1e9)
        }
    }

    public init(transport: any ByteTransport, credentials: Credentials, depth: ColourDepth = .full,
                onEvent: @escaping @Sendable (RFBEvent) -> Void) {
        self.transport = transport
        self.credentials = credentials
        self.onEvent = onEvent
        reader = StreamReader(transport)
        input = InputSender(transport)
        wantedDepth = depth
        reader.onRead = { [weak self] count in if let self { lock.withLock { received += count } } }
    }

    // MARK: Input, safe from any thread

    public func pointer(x: Int, y: Int, buttons: PointerButtons) { input.pointer(x: x, y: y, buttons: buttons) }
    public func key(_ keysym: UInt32, down: Bool) { input.key(keysym, down: down) }

    /// Takes effect after the next update, when no picture in the old format can still be on its way.
    public func setDepth(_ depth: ColourDepth) { lock.withLock { wantedDepth = depth } }

    public func close() { transport.close() }

    // MARK: Connection

    public func run(onReady: @Sendable () -> Void = {}) async throws {
        try await withTaskCancellationHandler {
            // A server that goes quiet during sign-in must not leave the person waiting for ever.
            let timedOut = Flag()
            let watchdog = Task { [transport] in
                try await Task.sleep(for: .seconds(20))
                timedOut.set()
                transport.close()
            }
            do {
                try await signIn()
                try await startSession()
                watchdog.cancel()
            } catch {
                watchdog.cancel()
                transport.close()
                throw timedOut.isSet ? RFBError.timedOut : error
            }
            onReady()
            do { while true { try await message() } } catch { transport.close(); throw error }
        } onCancel: {
            transport.close()
        }
    }

    private func signIn() async throws {
        let greeting = String(decoding: try await reader.bytes(12), as: UTF8.self)
        // "RFB 003.008". A Mac says 003.889 and speaks 3.8.
        guard greeting.hasPrefix("RFB "), let major = Int(greeting.dropFirst(4).prefix(3)),
              let minor = Int(greeting.dropFirst(8).prefix(3)), major >= 3 else { throw RFBError.notVNC }
        let version = major > 3 || minor >= 8 ? 8 : minor == 7 ? 7 : 3
        input.send(Data("RFB 003.00\(version)\n".utf8))

        var offered: [UInt8]
        if version == 3 {
            offered = [UInt8(truncatingIfNeeded: try await reader.u32())]
            if offered == [0] { offered = [] }
        } else {
            offered = try await reader.bytes(Int(try await reader.u8()))
        }
        guard !offered.isEmpty else { throw RFBError.loginRefused(try? await reader.string(limit: 4096)) }

        let method = try Login.choose(from: offered, hasUsername: !credentials.username.isEmpty)
        if version > 3 { input.send(Data([method])) }
        switch method {
        case Login.mac:
            let generator = try await reader.u16(), size = Int(try await reader.u16())
            guard (64...512).contains(size) else { throw RFBError.badData("key of \(size) bytes") }
            let prime = try await reader.bytes(size), theirs = try await reader.bytes(size)
            input.send(try Login.macResponse(generator: generator, prime: prime, serverPublic: theirs, credentials: credentials))
        case Login.vncPassword:
            input.send(try Login.vncResponse(challenge: try await reader.bytes(16), password: credentials.password))
        default:
            if version < 8 { return }        // older servers send no result when there was nothing to check
        }
        guard try await reader.u32() == 0 else {
            throw RFBError.loginRefused(version == 8 ? try? await reader.string(limit: 4096) : nil)
        }
    }

    private func startSession() async throws {
        input.send(Data([1]))                // share the screen with anyone already connected
        let width = Int(try await reader.u16()), height = Int(try await reader.u16())
        try await reader.skip(16)            // the server's own pixel format, replaced below
        let name = try await reader.string(limit: 4096)
        try setScreen(width, height)
        onEvent(.name(name))

        applyDepth(lock.withLock { wantedDepth })
        let encodings: [Int32] = [RectDecoder.Encoding.zrle, RectDecoder.Encoding.zlib, RectDecoder.Encoding.hextile,
                                  RectDecoder.Encoding.copyRect, RectDecoder.Encoding.raw,
                                  Pseudo.cursor, Pseudo.pointerPosition, Pseudo.desktopSize, Pseudo.lastRect, Pseudo.name]
        var message = Data([2, 0])
        message.append(u16: UInt16(encodings.count))
        for encoding in encodings { message.append(u32: UInt32(bitPattern: encoding)) }
        input.send(message)
        requestUpdate(incremental: false)
    }

    private func setScreen(_ width: Int, _ height: Int) throws {
        let next = try Framebuffer(width: width, height: height)
        screen = next
        onEvent(.screen(next))
    }

    private func applyDepth(_ depth: ColourDepth) {
        decoder.depth = depth
        input.send(Data([0, 0, 0, 0] + depth.wireFormat))
    }

    private func requestUpdate(incremental: Bool) {
        guard let screen else { return }
        var message = Data([3, incremental ? 1 : 0, 0, 0, 0, 0])
        message.append(u16: UInt16(clamping: screen.width))
        message.append(u16: UInt16(clamping: screen.height))
        input.send(message)
    }

    private func message() async throws {
        switch try await reader.u8() {
        case 0: try await update()
        case 1:                              // colour map: never used with true colour
            try await reader.skip(3)
            try await reader.skip(Int(try await reader.u16()) * 6)
        case 2: break                        // bell
        case 3:
            try await reader.skip(3)
            let length = Int(Int32(bitPattern: try await reader.u32()))
            if (0...1_048_576).contains(length) {
                let bytes = try await reader.bytes(length)
                onEvent(.clipboard(String(bytes: bytes, encoding: .isoLatin1) ?? ""))
            } else {
                try await reader.skip(abs(length))
            }
        case let other: throw RFBError.badData("message \(other)")
        }
    }

    private func update() async throws {
        try await reader.skip(1)
        let count = Int(try await reader.u16())
        var changed: [PixelRect] = []
        var full = false
        lock.withLock { busySince = DispatchTime.now().uptimeNanoseconds }
        defer {
            lock.withLock {
                if let since = busySince { busy += DispatchTime.now().uptimeNanoseconds - since }
                busySince = nil
                if !changed.isEmpty { updates += 1 }
            }
        }
        for _ in 0..<count {
            let r = PixelRect(x: Int(try await reader.u16()), y: Int(try await reader.u16()),
                              width: Int(try await reader.u16()), height: Int(try await reader.u16()))
            let encoding = Int32(bitPattern: try await reader.u32())
            if encoding == Pseudo.lastRect { break }
            switch encoding {
            case Pseudo.cursor: try await cursor(r)
            case Pseudo.pointerPosition: onEvent(.pointer(x: r.x, y: r.y))
            case Pseudo.name: onEvent(.name(try await reader.string(limit: 4096)))
            case Pseudo.desktopSize:
                try setScreen(r.width, r.height)
                changed = []
                full = true
            default:
                guard let screen else { return }
                try await decoder.decode(encoding, r, into: screen, from: reader)
                changed.append(r)
            }
        }
        if !changed.isEmpty { onEvent(.updated(changed)) }
        let depth = lock.withLock { wantedDepth }
        if depth != decoder.depth { applyDepth(depth); full = true }
        requestUpdate(incremental: !full)
    }

    private func cursor(_ r: PixelRect) async throws {
        guard r.width <= 1024, r.height <= 1024 else { throw RFBError.badData("pointer size") }
        guard r.width > 0, r.height > 0 else { onEvent(.cursor(nil)); return }
        let size = decoder.depth.bytesPerPixel, rowBytes = (r.width + 7) / 8
        let pixels = try await reader.bytes(r.width * r.height * size)
        let mask = try await reader.bytes(rowBytes * r.height)
        var out = [UInt8](repeating: 0, count: r.width * r.height * 4)
        pixels.withUnsafeBufferPointer { source in
            for y in 0..<r.height {
                for x in 0..<r.width where mask[y * rowBytes + x / 8] >> (7 - x % 8) & 1 == 1 {
                    let i = y * r.width + x
                    let value = decoder.depth.pixel(source.baseAddress! + i * size)
                    out[i * 4] = UInt8(value & 0xFF)
                    out[i * 4 + 1] = UInt8(value >> 8 & 0xFF)
                    out[i * 4 + 2] = UInt8(value >> 16 & 0xFF)
                    out[i * 4 + 3] = 255
                }
            }
        }
        onEvent(.cursor(CursorImage(width: r.width, height: r.height, hotX: min(r.x, r.width - 1), hotY: min(r.y, r.height - 1), bgra: out)))
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

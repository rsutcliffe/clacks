import CommonCrypto
import CryptoKit
import Foundation
import Network
import RFB
import zlib

/// Speaks Screen Sharing the way a Mac does: type 30 or type 2 sign-in, then ZRLE, one update per request.
public final class FakeVNC: @unchecked Sendable {
    public struct Options: Sendable {
        public var username = "test", password = "test"
        /// Offers only the plain VNC password.
        public var passwordOnly = false
        /// Never sends a picture, to prove input does not wait for one.
        public var stallsPicture = false
        /// Pretends to be further away: delay each way in seconds, and bytes a second.
        public var link: (delay: Double, speed: Double)?
        public init() {}
    }

    public let desktop: FakeDesktop
    private let options: Options
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fakemac.vnc")
    private let lock = NSLock()
    private var transports: [TCPTransport] = []

    /// Port 0 picks a free one. Only this computer can connect unless `everywhere`.
    public init(desktop: FakeDesktop, options: Options = Options(), port: UInt16 = 0, everywhere: Bool = false) throws {
        self.desktop = desktop
        self.options = options
        let parameters = TCPTransport.parameters()
        parameters.allowLocalEndpointReuse = true
        if !everywhere { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }
        listener = everywhere ? try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!) : try NWListener(using: parameters)
    }

    /// Returns the port once it is listening.
    public func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let transport = TCPTransport(connection)
            lock.withLock { transports.append(transport) }
            connection.start(queue: queue)
            Task {
                do { try await self.serve(transport) } catch {}
                transport.close()
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error), .waiting(let error): listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func dropConnections() { lock.withLock { defer { transports = [] }; return transports }.forEach { $0.close() } }
    public func stop() { listener.cancel(); dropConnections() }

    // MARK: One connection

    private func serve(_ transport: TCPTransport) async throws {
        let reader = StreamReader(transport)
        func send(_ data: Data) { transport.write(data, completion: {}) }
        send(Data("RFB 003.889\n".utf8))
        _ = try await reader.bytes(12)
        guard try await signIn(reader, send) else {
            var refusal = Data([0, 0, 0, 1])
            let why = "authentication failed"
            refusal.append(u32: UInt32(why.utf8.count))
            send(refusal + Data(why.utf8))
            try await Task.sleep(for: .milliseconds(300))
            return
        }
        send(Data([0, 0, 0, 0]))
        _ = try await reader.u8()

        let session = Session(desktop: desktop, transport: transport, link: options.link)
        var hello = Data()
        hello.append(u16: UInt16(desktop.width))
        hello.append(u16: UInt16(desktop.height))
        hello.append(contentsOf: [32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
        hello.append(u32: 7)
        send(hello + Data("FakeMac".utf8))

        let pictures = Task { [options] in if !options.stallsPicture { try await session.sendPictures() } }
        defer { pictures.cancel() }
        var buttons: UInt8 = 0
        var modifiers = Set<UInt32>()
        while true {
            switch try await reader.u8() {
            case 0:
                try await reader.skip(3)
                session.setDepth(bits: try await reader.bytes(16)[0])
            case 2:
                try await reader.skip(1)
                try await reader.skip(Int(try await reader.u16()) * 4)
            case 3:
                session.request(incremental: try await reader.u8() != 0)
                try await reader.skip(8)
            case 4:
                let down = try await reader.u8() != 0
                try await reader.skip(2)
                key(try await reader.u32(), down, &modifiers)
            case 5:
                let next = try await reader.u8()
                let point = CGPoint(x: Int(try await reader.u16()), y: Int(try await reader.u16()))
                pointer(point, from: buttons, to: next)
                buttons = next
            case 6:
                return                        // a real Mac ends the connection on clipboard messages it does not know
            case let other: throw RFBError.badData("client message \(other)")
            }
        }
    }

    private func signIn(_ reader: StreamReader, _ send: (Data) -> Void) async throws -> Bool {
        send(options.passwordOnly ? Data([1, 2]) : Data([2, 30, 2]))
        switch try await reader.u8() {
        case Login.vncPassword:
            let challenge = Login.random(16)
            send(Data(challenge))
            return try await Data(reader.bytes(16)) == Login.vncResponse(challenge: challenge, password: options.password)
        case Login.mac:
            let secret = Login.random(128)
            var message = Data([0, 2, 0, 128])
            message.append(contentsOf: Self.prime)
            message.append(contentsOf: ModPow.compute(base: [2], exponent: secret, modulus: Self.prime)!)
            send(message)
            let sealed = try await reader.bytes(128), theirs = try await reader.bytes(128)
            let shared = ModPow.compute(base: theirs, exponent: secret, modulus: Self.prime)!
            let plain = try Login.crypt(sealed, key: Array(Insecure.MD5.hash(data: shared)), algorithm: CCAlgorithm(kCCAlgorithmAES), decrypt: true)
            func field(_ part: ArraySlice<UInt8>) -> String { String(decoding: part.prefix { $0 != 0 }, as: UTF8.self) }
            return field(plain[0..<64]) == options.username && field(plain[64..<128]) == options.password
        default: return false
        }
    }

    private func pointer(_ p: CGPoint, from old: UInt8, to new: UInt8) {
        if old == new { desktop.move(to: p); return }
        for (bit, name) in [(UInt8(1), FakeDesktop.Click.left), (2, .middle), (4, .right)] where (old ^ new) & bit != 0 {
            desktop.button(name, down: new & bit != 0, at: p)
        }
        for (bit, lines) in [(UInt8(8), -1.0), (16, 1.0)] where new & bit != 0 && old & bit == 0 { desktop.scroll(by: lines) }
        for (bit, name) in [(UInt8(32), "scroll left"), (64, "scroll right")] where new & bit != 0 && old & bit == 0 { desktop.note(name) }
    }

    private func key(_ keysym: UInt32, _ down: Bool, _ modifiers: inout Set<UInt32>) {
        let names: [UInt32: String] = [Keysym.command: "command", Keysym.option: "option", Keysym.control: "control", Keysym.shift: "shift"]
        if let name = names[keysym] {
            if down { modifiers.insert(keysym) } else { modifiers.remove(keysym) }
            desktop.note("\(name) \(down ? "down" : "up")")
            return
        }
        guard down else { return }
        let held = modifiers.subtracting([Keysym.shift]).compactMap { names[$0] }.sorted()
        if !held.isEmpty { desktop.note("shortcut \(held.joined(separator: "+"))+\(Self.name(keysym))"); return }
        switch keysym {
        case Keysym.backspace: desktop.deleteBack()
        case Keysym.returnKey: desktop.type("\n")
        case 0x20...0x7E, 0xA0...0xFF: desktop.type(String(Unicode.Scalar(keysym)!))
        case 0x0100_0000...0x0110_FFFF: desktop.type(Unicode.Scalar(keysym & 0xFF_FFFF).map(String.init) ?? "?")
        default: desktop.note("key \(Self.name(keysym))")
        }
    }

    private static func name(_ keysym: UInt32) -> String {
        (0x21...0x7E).contains(keysym) ? String(Unicode.Scalar(keysym)!) : "0x" + String(keysym, radix: 16)
    }

    /// The 1024-bit prime from RFC 2409, group 2. A Mac uses the same size.
    private static let prime: [UInt8] = {
        let hex = "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD"
            + "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
            + "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381FFFFFFFFFFFFFFFF"
        let digits = Array(hex.utf8)
        return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(decoding: digits[$0..<($0 + 2)], as: UTF8.self), radix: 16)! }
    }()
}

/// Sends what changed since the last update, and only when asked.
private final class Session: @unchecked Sendable {
    private let desktop: FakeDesktop, transport: TCPTransport, link: (delay: Double, speed: Double)?
    private let lock = NSLock()
    private var wanted = false, full = true, bits: UInt8 = 32
    private var stream = z_stream()
    private var sent: [UInt32] = [], sentWidth = 0, sentHeight = 0, sentVersion = -1, sentCursor = false

    init(desktop: FakeDesktop, transport: TCPTransport, link: (delay: Double, speed: Double)?) {
        self.desktop = desktop; self.transport = transport; self.link = link
        sentWidth = desktop.width; sentHeight = desktop.height
        deflateInit_(&stream, 1, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    }
    deinit { deflateEnd(&stream) }

    func request(incremental: Bool) {
        let take = { [self] in lock.withLock { wanted = true; if !incremental { full = true } } }
        // Both ways at once, which gives the same round trip.
        if let link { DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + link.delay * 2, execute: take) } else { take() }
    }
    func setDepth(bits: UInt8) { lock.withLock { self.bits = bits } }

    func sendPictures() async throws {
        while true {
            try await Task.sleep(for: .milliseconds(6))
            let version = desktop.version
            let job: (Bool, UInt8)? = lock.withLock {
                guard wanted, full || version != sentVersion else { return nil }
                defer { full = false }
                return (full, bits)
            }
            guard let (everything, bits) = job else { continue }
            guard let message = update(everything, bits) else { sentVersion = version; continue }
            lock.withLock { wanted = false }
            sentVersion = version
            guard let link else { await write(message); continue }
            let start = ContinuousClock.now
            for from in stride(from: 0, to: message.count, by: 65_536) {
                let to = min(from + 65_536, message.count)
                try await Task.sleep(until: start + .seconds(Double(to) / link.speed), tolerance: .zero)
                await write(message.subdata(in: from..<to))
            }
        }
    }

    private func write(_ data: Data) async { await withCheckedContinuation { done in transport.write(data) { done.resume() } } }

    private func update(_ everything: Bool, _ bits: UInt8) -> Data? {
        desktop.withPicture { pixels, width, height in
            var body = Data()
            var count = 0
            func header(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ encoding: Int32) {
                for v in [x, y, w, h] { body.append(u16: UInt16(v)) }
                body.append(u32: UInt32(bitPattern: encoding))
                count += 1
            }
            let resized = width != sentWidth || height != sentHeight
            if resized { header(0, 0, width, height, -223); (sentWidth, sentHeight) = (width, height) }
            if !sentCursor { sentCursor = true; header(2, 2, 24, 36, -239); body.append(Self.cursor(bits)) }
            let all = everything || resized || sent.count != width * height
            // Rows of 64 that changed, sent as one strip from the first to the last changed column.
            for top in stride(from: 0, to: height, by: 64) {
                let rows = min(64, height - top)
                var left = all ? 0 : width, right = all ? width : 0
                if !all {
                    sent.withUnsafeBufferPointer { old in
                        for y in top..<(top + rows) where memcmp(old.baseAddress! + y * width, pixels + y * width, width * 4) != 0 {
                            var l = 0, r = width
                            while old[y * width + l] == pixels[y * width + l] { l += 1 }
                            while old[y * width + r - 1] == pixels[y * width + r - 1] { r -= 1 }
                            left = min(left, l); right = max(right, r)
                        }
                    }
                }
                guard right > left else { continue }
                header(left, top, right - left, rows, 16)
                let data = zrle(pixels, width, PixelRect(x: left, y: top, width: right - left, height: rows), bits)
                body.append(u32: UInt32(data.count))
                body.append(data)
            }
            guard count > 0 else { return nil }
            sent = Array(UnsafeBufferPointer(start: pixels, count: width * height))
            var message = Data([0, 0])
            message.append(u16: UInt16(count))
            return message + body
        }
    }

    private static func put(_ p: UInt32, _ bits: UInt8, compact: Bool, into out: inout [UInt8]) {
        if bits == 16 {
            let v = (p >> 19 & 31) << 11 | (p >> 10 & 63) << 5 | (p >> 3 & 31)
            out.append(UInt8(v & 0xFF)); out.append(UInt8(v >> 8))
        } else {
            out.append(UInt8(p & 0xFF)); out.append(UInt8(p >> 8 & 0xFF)); out.append(UInt8(p >> 16 & 0xFF))
            if !compact { out.append(0) }
        }
    }

    private func zrle(_ pixels: UnsafePointer<UInt32>, _ stride: Int, _ r: PixelRect, _ bits: UInt8) -> Data {
        var plain: [UInt8] = []
        plain.reserveCapacity(r.width * r.height * 3)
        for x in Swift.stride(from: r.x, to: r.x + r.width, by: 64) {
            let w = min(64, r.x + r.width - x), first = pixels[r.y * stride + x]
            let solid = (0..<r.height).allSatisfy { y in (0..<w).allSatisfy { pixels[(r.y + y) * stride + x + $0] == first } }
            plain.append(solid ? 1 : 0)
            if solid { Self.put(first, bits, compact: true, into: &plain); continue }
            for y in r.y..<(r.y + r.height) { for i in x..<(x + w) { Self.put(pixels[y * stride + i], bits, compact: true, into: &plain) } }
        }
        var out = [UInt8](repeating: 0, count: Int(deflateBound(&stream, UInt(plain.count))) + 64)
        let size = out.count
        let left = plain.withUnsafeMutableBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                stream.next_in = input.baseAddress; stream.avail_in = UInt32(input.count)
                stream.next_out = output.baseAddress; stream.avail_out = UInt32(size)
                deflate(&stream, Z_SYNC_FLUSH)
                return Int(stream.avail_out)
            }
        }
        return Data(out.prefix(size - left))
    }

    /// A black arrow with a white edge.
    private static func cursor(_ bits: UInt8) -> Data {
        var pixels: [UInt8] = [], mask = [UInt8](repeating: 0, count: 3 * 36)
        for y in 0..<36 {
            for x in 0..<24 {
                let inside = x <= y * 2 / 3 && y < 34 - x / 3
                let edge = inside && (x == 0 || x >= y * 2 / 3 - 1 || y >= 32 - x / 3)
                put(edge ? 0xFFFFFF : 0, bits, compact: false, into: &pixels)
                if inside { mask[y * 3 + x / 8] |= 0x80 >> UInt8(x % 8) }
            }
        }
        return Data(pixels + mask)
    }
}

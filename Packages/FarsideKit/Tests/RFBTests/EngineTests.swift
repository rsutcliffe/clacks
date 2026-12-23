import Foundation
import Testing
import zlib
@testable import RFB

private func unhex(_ s: String) -> [UInt8] {
    let c = Array(s.utf8)
    return stride(from: 0, to: c.count, by: 2).map { UInt8(String(decoding: c[$0...($0 + 1)], as: UTF8.self), radix: 16)! }
}

/// Plays back fixed bytes, a few at a time, and keeps what was sent.
final class ScriptedTransport: ByteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: [UInt8]
    private let step: Int
    private var held: [@Sendable () -> Void] = []
    private(set) var sent = Data()
    var holdsCompletions = false

    init(_ incoming: [UInt8], step: Int = 7) { self.incoming = incoming; self.step = step }
    func read() async throws -> Data {
        try lock.withLock {
            guard !incoming.isEmpty else { throw RFBError.closed }
            defer { incoming.removeFirst(min(step, incoming.count)) }
            return Data(incoming.prefix(step))
        }
    }
    func write(_ data: Data, completion: @escaping @Sendable () -> Void) {
        let hold = lock.withLock { sent.append(data); if holdsCompletions { held.append(completion) }; return holdsCompletions }
        if !hold { completion() }
    }
    func release() { let all = lock.withLock { defer { held = [] }; return held }; all.forEach { $0() } }
    func close() {}
}

private func be32(_ v: Int) -> [UInt8] { (0..<4).reversed().map { UInt8(v >> ($0 * 8) & 255) } }

@Suite struct LoginTests {
    @Test func agreesWithOpenSSL() throws {
        for v in Vectors.agreements {
            let prime = unhex(Vectors.prime), theirs = unhex(Vectors.serverPublic), secret = unhex(v.secret)
            #expect(ModPow.compute(base: [2], exponent: secret, modulus: prime) == unhex(v.ours))
            #expect(ModPow.compute(base: theirs, exponent: secret, modulus: prime) == unhex(v.shared))
            let answer = try Login.macResponse(generator: 2, prime: prime, serverPublic: theirs,
                                               credentials: Credentials(username: "rémi", password: "påss " + String(repeating: "w", count: 57)),
                                               privateKey: secret, padding: Array(0..<128))
            #expect(Array(answer) == unhex(v.cipher) + unhex(v.ours))
        }
    }

    @Test func vncPassword() throws {
        #expect(Array(try Login.vncResponse(challenge: Array(0..<16), password: "secret1234")) == unhex(Vectors.desResponse))
    }

    @Test func refusesUnsafeKeys() {
        let prime = unhex(Vectors.prime), me = Credentials(username: "a", password: "b")
        var last = prime; last[127] -= 1
        for bad in [[UInt8](repeating: 0, count: 128), [UInt8](repeating: 0, count: 127) + [1], last, prime] {
            #expect(throws: RFBError.self) { try Login.macResponse(generator: 2, prime: prime, serverPublic: bad, credentials: me) }
        }
        #expect(throws: RFBError.self) { try Login.macResponse(generator: 2, prime: [UInt8](repeating: 0, count: 128), serverPublic: unhex(Vectors.serverPublic), credentials: me) }
        #expect(ModPow.compute(base: [2], exponent: [5], modulus: [0, 0]) == nil)
        #expect(ModPow.compute(base: [2], exponent: [5], modulus: [0, 1]) == nil)
        #expect(ModPow.compute(base: [2], exponent: [5], modulus: [0, 23]) == [0, 9])
    }

    @Test func longPasswordIsAnErrorNotATruncation() {
        #expect(throws: RFBError.credentialTooLong) {
            try Login.macResponse(generator: 2, prime: unhex(Vectors.prime), serverPublic: unhex(Vectors.serverPublic),
                                  credentials: Credentials(username: "a", password: String(repeating: "å", count: 32)))
        }
    }

    @Test func picksTheRightMethod() throws {
        #expect(try Login.choose(from: [30, 33, 36, 35, 2], hasUsername: true) == 30)
        #expect(try Login.choose(from: [30, 2], hasUsername: false) == 2)
        #expect(throws: RFBError.needsUsername) { try Login.choose(from: [30, 35], hasUsername: false) }
        #expect(throws: RFBError.unsupportedLogin([19])) { try Login.choose(from: [19], hasUsername: true) }
    }
}

@Suite struct DecoderTests {
    private func decode(_ encoding: Int32, _ r: PixelRect, _ bytes: [UInt8], _ screen: Framebuffer, _ decoder: RectDecoder = RectDecoder()) async throws {
        try await decoder.decode(encoding, r, into: screen, from: StreamReader(ScriptedTransport(bytes)))
    }

    @Test func zrleEveryTileKind() async throws {
        let screen = try Framebuffer(width: 266, height: 4), decoder = RectDecoder()
        let data = unhex(Vectors.zrle)
        try await decode(16, PixelRect(x: 0, y: 0, width: 266, height: 4), be32(data.count) + data, screen, decoder)
        let crc = screen.withPixels { crc32(0, UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self), uInt(266 * 4 * 4)) }
        #expect(UInt(crc) == Vectors.zrleCRC)
        // The zlib stream carries on from one rectangle to the next.
        let next = unhex(Vectors.zrleNext)
        try await decode(16, PixelRect(x: 1, y: 1, width: 3, height: 2), be32(next.count) + next, screen, decoder)
        #expect(screen.withPixels { $0[266 + 1] } == 0xFF00FF00)
        #expect(screen.withPixels { $0[266 + 4] } == 0xFFFF0000)
    }

    @Test func zrleSixteenBit() async throws {
        let screen = try Framebuffer(width: 8, height: 8), decoder = RectDecoder()
        decoder.depth = .reduced
        let data = unhex(Vectors.zrle16)
        try await decode(16, PixelRect(x: 0, y: 0, width: 8, height: 8), be32(data.count) + data, screen, decoder)
        #expect(screen.withPixels { $0[63] } == 0xFFFF00FF)
    }

    @Test func rawAndCopyOverlap() async throws {
        let screen = try Framebuffer(width: 2, height: 4)
        try await decode(0, PixelRect(x: 0, y: 0, width: 2, height: 4), (0..<8).flatMap { [UInt8($0), 0, 0, 0] }, screen)
        try await decode(1, PixelRect(x: 0, y: 1, width: 2, height: 3), [0, 0, 0, 0], screen)
        #expect(screen.withPixels { p in (0..<8).map { p[$0] & 0xFF } } == [0, 1, 0, 1, 2, 3, 4, 5])
    }

    @Test func hextile() async throws {
        let screen = try Framebuffer(width: 4, height: 4)
        // Background blue, foreground red, one 2 x 1 block at (1, 2).
        try await decode(5, PixelRect(x: 0, y: 0, width: 4, height: 4), [2 | 4 | 8, 255, 0, 0, 0, 0, 0, 255, 0, 1, 0x12, 0x10], screen)
        #expect(screen.withPixels { $0[9] } == 0xFFFF0000)
        #expect(screen.withPixels { $0[10] } == 0xFFFF0000)
        #expect(screen.withPixels { $0[11] } == 0xFF0000FF)
        await #expect(throws: RFBError.self) {
            try await decode(5, PixelRect(x: 0, y: 0, width: 4, height: 4), [8, 1, 0x30, 0x10], screen)
        }
    }

    @Test func badPicturesThrowAndNeverCrash() async throws {
        let screen = try Framebuffer(width: 266, height: 4), whole = PixelRect(x: 0, y: 0, width: 266, height: 4)
        await #expect(throws: RFBError.self) { try await decode(0, PixelRect(x: 260, y: 0, width: 10, height: 1), [], screen) }
        await #expect(throws: RFBError.self) { try await decode(1, PixelRect(x: 0, y: 0, width: 5, height: 1), [255, 255, 0, 0], screen) }
        await #expect(throws: RFBError.self) { try await decode(16, whole, [0x7F, 255, 255, 255], screen) }
        // Every damaged version of a good picture must end in pixels or an error.
        let good = unhex(Vectors.zrle)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var bad = good
            for _ in 0..<Int.random(in: 1...4, using: &generator) { bad[.random(in: 0..<bad.count)] = .random(in: 0...255) }
            try? await decode(16, whole, be32(bad.count) + bad, screen)
        }
        // The same, with damage inside the tiles instead of the zlib wrapper.
        let inflater = Inflater()
        let count = try inflater.inflate(good, limit: 1 << 16)
        let tiles = Array(UnsafeBufferPointer(start: inflater.output, count: count))
        for _ in 0..<3000 {
            var bad = tiles
            for _ in 0..<Int.random(in: 1...3, using: &generator) { bad[.random(in: 0..<bad.count)] = .random(in: 0...255) }
            if Bool.random() { bad.removeLast(.random(in: 1..<bad.count)) }
            var size = compressBound(uLong(bad.count)), packed = [UInt8](repeating: 0, count: Int(size))
            compress(&packed, &size, bad, uLong(bad.count))
            try? await decode(16, whole, be32(Int(size)) + packed.prefix(Int(size)), screen)
        }
    }

    @Test func refusesHugeScreens() {
        #expect(throws: RFBError.self) { try Framebuffer(width: 65535, height: 65535) }
        #expect(throws: RFBError.self) { try Framebuffer(width: 0, height: 5) }
    }
}

@Suite struct InputTests {
    @Test func slowLinkKeepsNewestMoveAndEveryClick() {
        let transport = ScriptedTransport([])
        transport.holdsCompletions = true
        let input = InputSender(transport)
        for x in 1...50 { input.pointer(x: x, y: 0, buttons: []) }
        input.pointer(x: 50, y: 0, buttons: .left)
        input.pointer(x: 50, y: 0, buttons: [])
        input.key(0x61, down: true)
        let messages = stride(from: 0, to: 30, by: 6).map { Array(transport.sent)[$0..<($0 + 6)] }
        #expect(messages.map { $0[$0.startIndex + 3] } == [1, 2, 50, 50, 50])     // two sent, 47 replaced, the newest before the click
        #expect(messages.map { $0[$0.startIndex + 1] } == [0, 0, 0, 1, 0])
        #expect(transport.sent.count == 38)
    }

    /// A closed SSH channel fails a write at once and calls back before `write` returns.
    @Test(.timeLimit(.minutes(1))) func aCallbackInsideAWriteDoesNotLockUp() {
        let transport = ScriptedTransport([])
        transport.holdsCompletions = true
        let input = InputSender(transport)
        for x in 1...3 { input.pointer(x: x, y: 0, buttons: []) }
        transport.holdsCompletions = false
        transport.release()
        input.pointer(x: 4, y: 0, buttons: [])
        #expect(transport.sent.count == 24)
    }

    @Test func screensNoTextureCanHoldAreRefused() {
        #expect(throws: RFBError.self) { try Framebuffer(width: 65_535, height: 100) }
        #expect(throws: Never.self) { try Framebuffer(width: 16_384, height: 100) }
    }

    @Test func charactersBecomeKeysyms() {
        #expect(Keysym.character("a") == 0x61)
        #expect(Keysym.character("é") == 0xE9)
        #expect(Keysym.character("€") == 0x010020AC)
        #expect(Keysym.character("\n") == Keysym.returnKey)
        #expect(Keysym.function(12) == 0xFFC9)
    }
}

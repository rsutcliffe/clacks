import AVFoundation
import CoreMedia
import FakeMac
import Foundation
import Synchronization
import Testing
@testable import FastLink

private final class TestBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    var now: T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
    func change(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}

struct ReviewFixTests {
    @Test func anOldTimeoutDoesNotCancelANewerWait() {
        var waiters = Waiters()
        var answers: [String] = []
        let first = waiters.add { answers.append("first \($0)") }
        waiters.answer(true)
        _ = waiters.add { answers.append("second \($0)") }
        waiters.expire(first)
        #expect(answers == ["first true"])
        waiters.answer(true)
        #expect(answers == ["first true", "second true"])
    }

    @Test func windowsAddUpToOneStatus() {
        var one = FastServerStatus(), two = FastServerStatus()
        (one.framesPerSecond, one.megabitsPerSecond, one.ageMs) = (60, 20, 8)
        (two.framesPerSecond, two.megabitsPerSecond, two.ageMs) = (30, 10, 12)
        let both = FastServerStatus.combined([one, two])
        #expect(both.framesPerSecond == 90 && both.megabitsPerSecond == 30 && both.ageMs == 12)
    }

    @Test func quicReturnsMatchedKeyIDAndRejectsV1Replay() {
        let keyA = PairedKey.make(), keyB = PairedKey.make()
        let fingerprint = Data(repeating: 7, count: 32)
        let session = Data(repeating: 9, count: 32)
        let replay = Quic.ReplayCache(limit: 4)

        let v2Proof = Quic.proof(keyB, fingerprint: fingerprint, session: session)
        let matchedV2 = Quic.isPaired(v2Proof, fingerprint: fingerprint, session: session, keys: [keyA, keyB], replay: replay)
        #expect(matchedV2 == keyB.id)
        #expect(Quic.isPaired(v2Proof, fingerprint: fingerprint, session: Data(repeating: 8, count: 32), keys: [keyA, keyB], replay: replay) == nil)

        // V1 fallback proof works once and returns keyA.id, then replay of the exact proof is rejected.
        let v1Proof = Quic.proof(keyA, fingerprint: fingerprint)
        #expect(Quic.isPaired(v1Proof, fingerprint: fingerprint, session: session, keys: [keyA, keyB], replay: replay) == keyA.id)
        #expect(Quic.isPaired(v1Proof, fingerprint: fingerprint, session: session, keys: [keyA, keyB], replay: replay) == nil)
        #expect(Quic.isPaired(v1Proof, fingerprint: fingerprint, session: nil, keys: [keyA, keyB], replay: replay) == nil)
    }

    @Test func twoPairedDevicesWithSameNameEvictEachOtherOverQuic() async throws {
        let desktop = FakeDesktop(width: 640, height: 400)
        let key1 = PairedKey.make(), key2 = PairedKey.make()
        let server = FastServer(port: 48_101, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.identity = QuicIdentity.make()
        server.start(keys: [key1, key2])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(250))

        let pin = TestBox<Data?>(nil)
        let probe = FastClient(host: "127.0.0.1", port: 48_101, key: key1, deviceName: "iPad") {
            if case .quic(let d, _) = $0 { pin.set(d) }
        }
        try await probe.connect()
        for _ in 0..<100 where pin.now == nil { try await Task.sleep(for: .milliseconds(20)) }
        let fingerprint = try #require(pin.now)
        probe.close()
        try await Task.sleep(for: .milliseconds(100))

        let first = FastClient(host: "127.0.0.1", port: 48_101, key: key1, quic: fingerprint, streams: true, deviceName: "iPad") { _ in }
        first.window = 0
        defer { first.close() }
        try await first.connect()

        let firstEnded = TestBox(false)
        Task {
            try? await first.waitUntilEnded()
            firstEnded.set(true)
        }

        let second = FastClient(host: "127.0.0.1", port: 48_101, key: key2, quic: fingerprint, streams: true, deviceName: "iPad") { _ in }
        second.window = 1
        defer { second.close() }
        try await second.connect()

        for _ in 0..<150 where !firstEnded.now { try await Task.sleep(for: .milliseconds(20)) }
        #expect(firstEnded.now)
    }

    @Test func foundFileWireRoundTripsAndEnforcesCaps() throws {
        let longPath = String(repeating: "a", count: FoundFileWire.maxPath + 1)
        let files = (0..<205).map { i in
            FoundFile(path: "docs/file-\(i).txt", name: "file-\(i).txt", size: UInt64(i * 1024), modified: Date(timeIntervalSinceReferenceDate: Double(i)))
        } + [FoundFile(path: longPath, name: "too-long.txt", size: 1, modified: Date(timeIntervalSinceReferenceDate: 0))]

        let encoded = FoundFileWire.encode(files)
        let decoded = try FoundFileWire.decode(encoded)
        #expect(decoded.count == FoundFileWire.limit)
        #expect(decoded.first == files.first)
        #expect(decoded.last == files[FoundFileWire.limit - 1])
    }

    @Test func searchFilesAndFetchFileRoundTripOverQuic() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "farside-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "Notes"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let payload = Data((0..<(600 * 1024)).map { UInt8($0 & 0xFF) })
        let sourceURL = root.appending(path: "Notes/report.bin")
        try payload.write(to: sourceURL)

        let desktop = FakeDesktop(width: 640, height: 400)
        let key = PairedKey.make()
        let modified = Date(timeIntervalSinceReferenceDate: 750_000_000)
        let indexed = [
            FoundFile(path: "Notes/report.bin", name: "report.bin", size: UInt64(payload.count), modified: modified),
            FoundFile(path: "Photos/cat.jpg", name: "cat.jpg", size: 42, modified: modified),
        ]

        let server = FastServer(port: 48_102, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.searchableFiles = indexed
            screen.fileRoot = root
            return screen
        }
        server.identity = QuicIdentity.make()
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(250))

        let pin = TestBox<Data?>(nil)
        let probe = FastClient(host: "127.0.0.1", port: 48_102, key: key, deviceName: "iPad") {
            if case .quic(let d, _) = $0 { pin.set(d) }
        }
        try await probe.connect()
        for _ in 0..<100 where pin.now == nil { try await Task.sleep(for: .milliseconds(20)) }
        let fingerprint = try #require(pin.now)
        probe.close()
        try await Task.sleep(for: .milliseconds(100))

        let ready = TestBox(false)
        let client = FastClient(host: "127.0.0.1", port: 48_102, key: key, quic: fingerprint, streams: true, deviceName: "iPad") {
            if case .fileSearchReady = $0 { ready.set(true) }
        }
        defer { client.close() }
        try await client.connect()
        for _ in 0..<100 where !ready.now { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ready.now)

        let results = try await client.searchFiles("report")
        #expect(results == [indexed[0]])

        let destination = root.appending(path: "downloaded.bin")
        let progressBytes = TestBox<[UInt64]>([])
        try await client.fetchFile("Notes/report.bin", to: destination) { bytes in
            progressBytes.change { $0.append(bytes) }
        }
        #expect(try Data(contentsOf: destination) == payload)
        #expect(progressBytes.now.last == UInt64(payload.count))
        #expect(progressBytes.now.count >= 2)

        // Missing or escaping paths fail cleanly and do not leave partial destination files behind.
        let missingDest = root.appending(path: "missing.bin")
        await #expect(throws: LinkError.self) {
            try await client.fetchFile("../etc/passwd", to: missingDest)
        }
        #expect(!FileManager.default.fileExists(atPath: missingDest.path))
    }

    @Test func recorderHandlesLargeSilenceGapWithoutStalling() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "farside-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var pixelBuffer: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer) == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)

        var formatDesc: CMVideoFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &formatDesc) == noErr)
        let format = try #require(formatDesc)

        func makeSample(at ptsSeconds: Double) throws -> CMSampleBuffer {
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 90_000), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
            return try #require(sample)
        }

        let s1 = try makeSample(at: 0)
        let s2 = try makeSample(at: 120)

        let failed = TestBox<[String]>([])
        let recorder = Recorder(folder: folder, name: "gap", withSound: true) { why in
            failed.change { $0.append(why) }
        }

        let start = ContinuousClock.now
        recorder.add(VideoSample(buffer: s1, isKeyframe: true, arrived: 100.0))
        // Simulate a 120-second silence gap between video frames.
        recorder.add(VideoSample(buffer: s2, isKeyframe: true, arrived: 220.0))
        let files = await recorder.finish()
        let elapsed = ContinuousClock.now - start

        #expect(elapsed < .seconds(2))
        #expect(failed.now.isEmpty)
        #expect(files.count == 1)
    }

    @Test func stunParsesXorMappedIPv4AndIPv6AndRejectsMismatchedTx() throws {
        let txID = Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        let req = STUN.bindingRequest(transactionID: txID)
        #expect(req.count == 20)
        #expect(req[0] == 0x00 && req[1] == 0x01)
        #expect(req.suffix(12) == txID)

        // Build Binding Success Response with XOR-MAPPED-ADDRESS for 203.0.113.45:51234
        // Cookie: 0x21 0x12 0xA4 0x42
        let port: UInt16 = 51234
        let xPort = port ^ 0x2112
        let ip: [UInt8] = [203, 0, 113, 45]
        let cookie: [UInt8] = [0x21, 0x12, 0xA4, 0x42]
        let xIP = zip(ip, cookie).map(^)

        var v4Attr = ByteWriter()
        v4Attr.u16(0x0020) // XOR-MAPPED-ADDRESS
        v4Attr.u16(8)
        v4Attr.u8(0); v4Attr.u8(0x01) // IPv4
        v4Attr.u16(xPort)
        v4Attr.bytes(Data(xIP))

        var v4Resp = ByteWriter()
        v4Resp.u16(0x0101)
        v4Resp.u16(UInt16(v4Attr.data.count))
        v4Resp.u32(STUN.magicCookie)
        v4Resp.bytes(txID)
        v4Resp.bytes(v4Attr.data)

        #expect(STUN.parseBindingResponse(v4Resp.data, transactionID: txID) == PeerEndpoint(host: "203.0.113.45", port: 51234))
        #expect(STUN.parseBindingResponse(v4Resp.data, transactionID: Data(repeating: 0, count: 12)) == nil)

        // Build Binding Success Response with XOR-MAPPED-ADDRESS for 2001:db8::1:47810
        let v6Raw: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        let mask = cookie + Array(txID)
        let xV6 = zip(v6Raw, mask).map(^)
        var v6Attr = ByteWriter()
        v6Attr.u16(0x0020)
        v6Attr.u16(20)
        v6Attr.u8(0); v6Attr.u8(0x02) // IPv6
        v6Attr.u16(47810 ^ 0x2112)
        v6Attr.bytes(Data(xV6))

        var v6Resp = ByteWriter()
        v6Resp.u16(0x0101)
        v6Resp.u16(UInt16(v6Attr.data.count))
        v6Resp.u32(STUN.magicCookie)
        v6Resp.bytes(txID)
        v6Resp.bytes(v6Attr.data)

        #expect(STUN.parseBindingResponse(v6Resp.data, transactionID: txID) == PeerEndpoint(host: "2001:db8::1", port: 47810))

        // MAPPED-ADDRESS fallback
        var mappedAttr = ByteWriter()
        mappedAttr.u16(0x0001)
        mappedAttr.u16(8)
        mappedAttr.u8(0); mappedAttr.u8(0x01)
        mappedAttr.u16(47810)
        mappedAttr.bytes(Data([198, 51, 100, 7]))
        var mappedResp = ByteWriter()
        mappedResp.u16(0x0101)
        mappedResp.u16(UInt16(mappedAttr.data.count))
        mappedResp.u32(STUN.magicCookie)
        mappedResp.bytes(txID)
        mappedResp.bytes(mappedAttr.data)
        #expect(STUN.parseBindingResponse(mappedResp.data, transactionID: txID) == PeerEndpoint(host: "198.51.100.7", port: 47810))
    }

    @Test func rendezvousSealOpenAndRejectsWrongKeyExpiryAndReplay() throws {
        let key = PairedKey.make(), other = PairedKey.make()
        let endpoints = [PeerEndpoint(host: "203.0.113.10", port: 47810), PeerEndpoint(host: "192.168.1.5", port: 47810)]
        let created = Date(timeIntervalSince1970: 1_700_000_000)

        let sealed = try Rendezvous.seal(endpoints, key: key, now: created)
        let guardCache = Rendezvous.ReplayGuard(limit: 8)

        let opened = try Rendezvous.open(sealed, key: key, now: created.addingTimeInterval(30), maxAge: 300, replayGuard: guardCache)
        #expect(opened == endpoints)

        // Replay rejected
        #expect(throws: RendezvousError.replayed) {
            _ = try Rendezvous.open(sealed, key: key, now: created.addingTimeInterval(31), maxAge: 300, replayGuard: guardCache)
        }

        // Expired rejected
        #expect(throws: RendezvousError.expired) {
            _ = try Rendezvous.open(sealed, key: key, now: created.addingTimeInterval(301), maxAge: 300)
        }

        // Wrong key rejected
        #expect(throws: RendezvousError.authenticationFailed) {
            _ = try Rendezvous.open(sealed, key: other, now: created)
        }
    }

    @Test func fastSessionHandlesSearchAndFetchInProcess() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "farside-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let payload = Data((0..<(300 * 1024)).map { UInt8(($0 &* 7) & 0xFF) })
        try payload.write(to: root.appending(path: "sample.bin"))

        let screen = FakeScreen(desktop: FakeDesktop(width: 640, height: 400))
        let modified = Date(timeIntervalSinceReferenceDate: 750_000_000)
        screen.searchableFiles = [
            FoundFile(path: "sample.bin", name: "sample.bin", size: UInt64(payload.count), modified: modified),
            FoundFile(path: "other.txt", name: "other.txt", size: 5, modified: modified),
        ]
        screen.fileRoot = root

        final class CaptureLink: Link, @unchecked Sendable {
            private let lock = NSLock()
            var frames: [(UInt8, Data)] = []
            func send(_ data: Data, done: (@Sendable () -> Void)?) {
                if data.count >= 5 {
                    let type = data[data.startIndex]
                    let body = Data(data.dropFirst(5))
                    lock.withLock { frames.append((type, body)) }
                }
                done?()
            }
            func cancel() {}
            var snapshot: [(UInt8, Data)] { lock.withLock { frames } }
        }

        let link = CaptureLink()
        let queue = DispatchQueue(label: "test.session")
        let session = FastSession(link, name: "iPad", knowsSizes: true, knowsCover: true, knowsExtras: true, knowsCapabilities: true, screen: screen, queue: queue)
        defer { queue.sync { session.close() } }

        var searchReq = ByteWriter(); searchReq.u32(42); searchReq.bytes(Data("sample".utf8))
        queue.sync { session.handle(MessageType.searchFiles.rawValue, searchReq.data) }
        for _ in 0..<100 where !link.snapshot.contains(where: { $0.0 == MessageType.searchResults.rawValue }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let searchFrame = try #require(link.snapshot.first { $0.0 == MessageType.searchResults.rawValue })
        var sr = ByteReader(searchFrame.1)
        #expect(try sr.u32() == 42)
        #expect(try FoundFileWire.decode(sr.remaining) == [screen.searchableFiles[0]])

        var fetchReq = ByteWriter(); fetchReq.u32(99); fetchReq.bytes(Data("sample.bin".utf8))
        queue.sync { session.handle(MessageType.fetchFile.rawValue, fetchReq.data) }
        for _ in 0..<100 where !link.snapshot.contains(where: { $0.0 == MessageType.fetchFileDone.rawValue }) {
            try await Task.sleep(for: .milliseconds(10))
        }

        let frames = link.snapshot
        var assembled = Data()
        for (type, body) in frames where type == MessageType.fetchFileData.rawValue {
            var dr = ByteReader(body)
            #expect(try dr.u32() == 99)
            assembled.append(dr.remaining)
        }
        #expect(assembled == payload)
        let doneFrame = try #require(frames.first { $0.0 == MessageType.fetchFileDone.rawValue })
        var doneReader = ByteReader(doneFrame.1)
        #expect(try doneReader.u32() == 99)
        #expect(try doneReader.u8() == 0)

        var badReq = ByteWriter(); badReq.u32(100); badReq.bytes(Data("../secret".utf8))
        queue.sync { session.handle(MessageType.fetchFile.rawValue, badReq.data) }
        for _ in 0..<100 where frames.count == link.snapshot.count || !link.snapshot.contains(where: {
            $0.0 == MessageType.fetchFileDone.rawValue && $0.1.prefix(4) == Data([0, 0, 0, 100])
        }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let failFrame = try #require(link.snapshot.last { $0.0 == MessageType.fetchFileDone.rawValue })
        var failReader = ByteReader(failFrame.1)
        #expect(try failReader.u32() == 100)
        #expect(try failReader.u8() == 1)
    }
}

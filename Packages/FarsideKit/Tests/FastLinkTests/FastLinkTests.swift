import CoreMedia
import FakeMac
import Foundation
import Network
import Testing
import VideoToolbox
@testable import FastLink

private func eventually(_ what: Comment, seconds: Double = 10, _ check: @Sendable () -> Bool) async throws {
    let end = Date.now + seconds
    while !check() {
        try #require(Date.now < end, what)
        try await Task.sleep(for: .milliseconds(10))
    }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func set(_ v: T) { lock.withLock { value = v } }
    func change(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
    var now: T { lock.withLock { value } }
}

struct WireTests {
    @Test func messagesSurviveTheTrip() throws {
        let at = ScreenPoint(x: 250_000, y: 999_999)
        let events: [InputEvent] = [.move(at), .button(.right, down: true, clicks: 2, at: at), .scroll(dx: -3, dy: 120, at: at),
                                    .key(code: 8, down: true, modifiers: [.command, .shift], isRepeat: false), .text("é€\n", modifiers: [])]
        for event in events { #expect(try InputEvent.decode(event.encode()) == event) }
        let pointer = PointerPosition(visible: true, point: at)
        #expect(try PointerPosition.decode(pointer.encode()) == pointer)
        let shape = PointerShape(hotX: 1, hotY: 2, width: 30, height: 40, png: Data([1, 2, 3]))
        #expect(try PointerShape.decode(shape.encode()) == shape)
        let config = VideoConfig(width: 3024, height: 1964, nalHeaderLength: 4, parameterSets: [Data([1]), Data([2, 3]), Data([4])])
        #expect(try VideoConfig.decode(config.encode()) == config)
        #expect(try Hello.decode(Hello(version: 1, deviceName: "My iPad\n\u{7}").encode()).deviceName == "My iPad")
    }

    @Test func damagedMessagesAreRefusedWithoutCrashing() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            let data = Data((0..<Int.random(in: 0...60, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            _ = try? InputEvent.decode(data); _ = try? PointerPosition.decode(data); _ = try? PointerShape.decode(data)
            _ = try? VideoConfig.decode(data); _ = try? Hello.decode(data)
        }
        #expect(throws: LinkError.self) { try InputEvent.decode(InputEvent.text(String(repeating: "a", count: 5000), modifiers: []).encode()) }
        #expect(throws: LinkError.self) { try InputEvent.decode(InputEvent.scroll(dx: 0, dy: .max, at: ScreenPoint(x: 0, y: 0)).encode()) }
    }
}

struct PacingTests {
    @Test func onlyTheNewestFrameWaits() {
        var pacer = FramePacer<Int>()
        #expect(pacer.offer(1) == 1)
        #expect(pacer.offer(2) == 2)
        #expect(pacer.offer(3) == nil)
        #expect(pacer.offer(4) == nil)
        #expect(pacer.replaced == 1)
        #expect(pacer.finished() == 4)
        #expect(pacer.finished() == nil)
        #expect(pacer.inFlight == 1)
    }

    @Test func bitrateFallsFastAndClimbsSlowly() {
        var rate = BitrateController(start: 20_000_000, cap: 24_000_000)
        #expect(rate.update(averageMs: 8, fastestMs: 5, frames: 60, sentBitsPerSecond: 1_000_000) == nil)      // quiet
        for _ in 0..<2 { #expect(rate.update(averageMs: 8, fastestMs: 5, frames: 60, sentBitsPerSecond: 15e6) == nil) }
        #expect(rate.update(averageMs: 8, fastestMs: 5, frames: 60, sentBitsPerSecond: 15e6) == 23_000_000)
        #expect(rate.update(averageMs: 90, fastestMs: 5, frames: 20, sentBitsPerSecond: 15e6) == 16_100_000)
        for _ in 0..<30 { _ = rate.update(averageMs: 200, fastestMs: 5, frames: 5, sentBitsPerSecond: 1e6) }
        #expect(rate.current == BitrateController.floor)
        // A distant Mac is not a slow one: 60 ms there and back, every time, is the link and not a queue.
        var far = BitrateController(start: 20_000_000)
        #expect(far.update(averageMs: 65, fastestMs: 60, frames: 60, sentBitsPerSecond: 15e6) == nil)
    }
}

struct PairingTests {
    @Test func bothSidesShowTheSameCodeAndShareAKey() throws {
        var guest = PairingInitiator(), host = PairingResponder(key: .make())
        let step = try guest.receiveResponse(try host.receiveCommit(guest.commitMessage()))
        #expect(try host.receiveReveal(step.reveal) == step.code)
        #expect(step.code.count == 6)
        #expect(try guest.openKey(try host.sealedKey()) == host.key)
    }

    @Test func aChangedRevealIsRefused() throws {
        let guest = PairingInitiator()
        var other = PairingInitiator(), host = PairingResponder(key: .make())
        let response = try host.receiveCommit(guest.commitMessage())
        let swapped = try other.receiveResponse(response).reveal
        #expect(throws: LinkError.self) { try host.receiveReveal(swapped) }
        #expect(throws: LinkError.self) { try host.sealedKey() }
    }

    @Test func someoneInTheMiddleGivesTwoDifferentCodes() throws {
        var guest = PairingInitiator(), host = PairingResponder(key: .make())
        var fakeHost = PairingResponder(key: .make()), fakeGuest = PairingInitiator()
        let seenByGuest = try guest.receiveResponse(try fakeHost.receiveCommit(guest.commitMessage())).code
        let step = try fakeGuest.receiveResponse(try host.receiveCommit(fakeGuest.commitMessage()))
        #expect(try host.receiveReveal(step.reveal) != seenByGuest)      // equal once in a million
    }

    @MainActor @Test func pairingOverTheNetwork() async throws {
        let port: UInt16 = 47_921
        for agree in [true, false] {
            let host = PairingHost(port: port), guest = PairingGuest(host: "127.0.0.1", port: port, deviceName: "Test iPad")
            let hostEnd = Box<PairingOutcome?>(nil), guestEnd = Box<PairingOutcome?>(nil), codes = Box<[String]>([])
            host.onCode = { code in if let code { codes.change { $0.append(code) }; host.confirm(true, code: "wrong!"); host.confirm(agree, code: code) } }
            host.onFinished = { hostEnd.set($0) }
            guest.onCode = { code in codes.change { $0.append(code) }; guest.confirm(true) }
            guest.onFinished = { guestEnd.set($0) }
            try host.start()
            try await Task.sleep(for: .milliseconds(100))
            guest.start()
            try await eventually("both finish") { hostEnd.now != nil && guestEnd.now != nil }
            #expect(Set(codes.now).count == 1 && codes.now.count == 2)
            #expect(hostEnd.now == guestEnd.now)
            #expect(host.guestName == "Test iPad")
            if case .paired = hostEnd.now { #expect(agree) } else { #expect(!agree && hostEnd.now == .rejected) }
        }
    }

    @MainActor @Test func threeFailuresCloseTheWindow() async throws {
        let host = PairingHost(port: 47_922), end = Box<PairingOutcome?>(nil)
        host.onFinished = { end.set($0) }
        try host.start()
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(150))
            let bad = NWConnection(host: "127.0.0.1", port: 47_922, using: .tcp)
            bad.start(queue: .global())
            bad.send(content: frame(.pairReveal, Data(count: 48)), completion: .idempotent)
        }
        try await eventually("closed") { end.now == .tooManyFailures }
    }
}

/// Decodes what the iPad would show, to prove the video is a real, matching picture.
private final class Decoder: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private(set) var last: CVPixelBuffer?
    func decode(_ sample: CMSampleBuffer) {
        if session == nil {
            VTDecompressionSessionCreate(allocator: nil, formatDescription: CMSampleBufferGetFormatDescription(sample)!, decoderSpecification: nil,
                                         imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        }
        VTDecompressionSessionDecodeFrame(session!, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [self] _, _, image, _, _ in if let image { last = image } }
    }
}

@Suite(.serialized) struct StreamTests {
    private func pair(_ port: UInt16, _ desktop: FakeDesktop, _ onEvent: @escaping @Sendable (FastEvent) -> Void) async throws -> (FastServer, FastClient, PairedKey) {
        let key = PairedKey.make()
        let server = FastServer(port: port, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [.make(), key])          // a second paired device must not get in the way
        try await Task.sleep(for: .milliseconds(200))
        let client = FastClient(host: "127.0.0.1", port: port, key: key, deviceName: "Test", onEvent: onEvent)
        return (server, client, key)
    }

    @Test func theDesktopArrivesAndInputGoesBack() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), decoder = Decoder()
        let frames = Box(0), keyframes = Box(0), clipboard = Box(""), pointers = Box(0), shapes = Box(0)
        let (server, client, _) = try await pair(47_931, desktop) { event in
            switch event {
            case .frame(let f): decoder.decode(f.buffer); frames.change { $0 += 1 }; if f.isKeyframe { keyframes.change { $0 += 1 } }
            case .clipboard(let t): clipboard.set(t)
            case .pointer: pointers.change { $0 += 1 }
            case .pointerShape: shapes.change { $0 += 1 }
            case .size(let w, let h): #expect(w == 1600 && h == 1000)
            }
        }
        defer { server.stop(); client.close() }
        try await client.connect()
        try await eventually("first frame") { decoder.last != nil }

        let button = desktop.buttons[0].1
        let at = ScreenPoint(CGPoint(x: button.midX / 1600, y: button.midY / 1000))
        client.send(.move(at)); client.send(.button(.left, down: true, clicks: 1, at: at)); client.send(.button(.left, down: false, clicks: 1, at: at))
        client.send(.key(code: 4, down: true, modifiers: .shift, isRepeat: false)); client.send(.text("ello", modifiers: []))
        try client.sendClipboard("from the iPad")
        try await eventually("input") { desktop.clickCount == 1 && desktop.typedText == "Hello" && desktop.clipboardText == "from the iPad" }
        desktop.setClipboard("from the Mac")
        try await eventually("clipboard, pointer") { clipboard.now == "from the Mac" && pointers.now > 0 && shapes.now > 0 }

        // A still screen must answer a keyframe request too.
        try await Task.sleep(for: .milliseconds(400))
        let before = keyframes.now
        client.requestKeyframe()
        try await eventually("keyframe on a still screen") { keyframes.now > before }

        try await Task.sleep(for: .milliseconds(200))
        let error = try difference(decoder.last!, desktop)
        #expect(error < 6, "average colour difference \(error) of 255")
    }

    private func difference(_ image: CVPixelBuffer, _ desktop: FakeDesktop) throws -> Double {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(image)!, stride = CVPixelBufferGetBytesPerRow(image)
        return desktop.withPicture { pixels, w, h in
            var sum = 0, count = 0
            for y in Swift.stride(from: 0, to: h, by: 5) {
                let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
                let want = UnsafeRawPointer(pixels + y * w).assumingMemoryBound(to: UInt8.self)
                for x in Swift.stride(from: 0, to: w, by: 5) { for c in 0..<3 { sum += abs(Int(row[x * 4 + c]) - Int(want[x * 4 + c])); count += 1 } }
            }
            return Double(sum) / Double(count)
        }
    }

    @Test func aStrangerIsRefusedAndTheMacCanEndIt() async throws {
        let desktop = FakeDesktop(width: 640, height: 480), frames = Box(0)
        let (server, client, _) = try await pair(47_932, desktop) { if case .frame = $0 { frames.change { $0 += 1 } } }
        defer { server.stop() }
        let stranger = FastClient(host: "127.0.0.1", port: 47_932, key: .make(), deviceName: "Stranger") { _ in Issue.record("a stranger got data") }
        await #expect(throws: LinkError.self) { try await stranger.connect() }

        try await client.connect()
        try await eventually("frames") { frames.now > 0 }
        server.disconnect()
        try await client.waitUntilEnded()                 // returns normally: the person at the Mac chose to stop
        #expect(desktop.events.contains("released all"))
    }

    @Test func removingADeviceDropsIt() async throws {
        let desktop = FakeDesktop(width: 640, height: 480)
        let (server, client, _) = try await pair(47_933, desktop) { _ in }
        defer { server.stop() }
        try await client.connect()
        server.start(keys: [.make()])
        try await client.waitUntilEnded()
        try await eventually("lets go of the Mac") { desktop.events.contains("released all") }
        let again = FastClient(host: "127.0.0.1", port: 47_933, key: .make(), deviceName: "Again") { _ in }
        await #expect(throws: LinkError.self) { try await again.connect() }
    }
}

@Suite(.serialized) struct SharedMacTests {
    @Test func silentConnectionsCannotKeepAPairedDeviceOut() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 480)
        let server = FastServer(port: 47_934, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let silent = (0..<20).map { _ in NWConnection(host: "127.0.0.1", port: 47_934, using: .tcp) }
        silent.forEach { $0.start(queue: .global()) }
        defer { silent.forEach { $0.cancel() } }
        try await Task.sleep(for: .milliseconds(300))
        let client = FastClient(host: "127.0.0.1", port: 47_934, key: key, deviceName: "Test") { _ in }
        try await client.connect()
        client.close()
    }

    @Test func aSecondDeviceTakesOverAndTheFirstIsTold() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 480)
        let server = FastServer(port: 47_935, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let first = FastClient(host: "127.0.0.1", port: 47_935, key: key, deviceName: "First") { _ in }
        let second = FastClient(host: "127.0.0.1", port: 47_935, key: key, deviceName: "Second") { _ in }
        try await first.connect()
        try await second.connect()
        try await first.waitUntilEnded()                  // returns normally, so it does not come back by itself
        #expect(throws: LinkError.self) { try second.sendClipboard(String(repeating: "x", count: 1_048_577)) }
        second.close()
        let late = FastClient(host: "127.0.0.1", port: 47_935, key: key, deviceName: "Late") { _ in }
        late.close()
        await #expect(throws: LinkError.self) { try await late.connect() }
    }
}

#if !DEBUG
/// `swift test -c release --filter SpeedTests` prints the frame rate and age of a moving Retina screen over this Mac's own network stack.
@Suite(.serialized) struct FastSpeedTests {
    @Test func aMovingRetinaScreen() async throws {
        let desktop = FakeDesktop(width: 3456, height: 2234, animating: true), key = PairedKey.make()
        let reports = Box([FastServerStatus]())
        let server = FastServer(port: 47_941, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.onStatus = { status in reports.change { $0.append(status) } }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let client = FastClient(host: "127.0.0.1", port: 47_941, key: key, deviceName: "Test") { _ in }
        defer { client.close() }
        try await client.connect()
        try await Task.sleep(for: .seconds(6))
        for r in reports.now { print("SPEED \(r.framesPerSecond) frames a second, encode \(Int(r.encodeMs)) ms, capture to confirmed \(Int(r.ageMs)) ms, \(Int(r.megabitsPerSecond)) Mbps") }
        #expect((reports.now.last?.framesPerSecond ?? 0) > 10)
    }
}
#endif

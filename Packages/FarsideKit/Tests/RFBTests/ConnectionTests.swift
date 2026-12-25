import FakeMac
import Foundation
import Network
import Testing
@testable import RFB

/// Collects what a connection reports.
private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [RFBEvent] = []
    func add(_ e: RFBEvent) { lock.withLock { events.append(e) } }
    var all: [RFBEvent] { lock.withLock { events } }
    var screen: Framebuffer? { all.compactMap { if case .screen(let s) = $0 { s } else { nil } }.last }
    var updates: Int { all.filter { if case .updated = $0 { true } else { false } }.count }
}

private func eventually(_ what: Comment, seconds: Double = 10, _ check: () -> Bool) async throws {
    let end = Date.now + seconds
    while !check() {
        try #require(Date.now < end, what)
        try await Task.sleep(for: .milliseconds(10))
    }
}

private func matches(_ screen: Framebuffer?, _ desktop: FakeDesktop) -> Bool {
    guard let screen else { return false }
    return desktop.withPicture { expected, w, h in
        guard w == screen.width, h == screen.height else { return false }
        return screen.withPixels { got in (0..<(w * h)).allSatisfy { got[$0] | 0xFF00_0000 == expected[$0] | 0xFF00_0000 } }
    }
}

@Suite(.serialized) struct ConnectionTests {
    private func connect(_ mac: FakeVNC, user: String = "test", password: String = "test", depth: ColourDepth = .full, _ seen: Seen) async throws -> (RFBClient, Task<Void, any Error>) {
        let port = try await mac.start()
        let transport = try await TCPTransport.connect(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        let client = RFBClient(transport: transport, credentials: Credentials(username: user, password: password), depth: depth, onEvent: seen.add)
        return (client, Task { try await client.run() })
    }

    @Test func macLoginThenThePictureMatchesThroughInputAndResize() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1400), mac = try FakeVNC(desktop: desktop), seen = Seen()
        let (client, run) = try await connect(mac, seen)
        defer { mac.stop(); run.cancel() }
        try await eventually("first picture") { matches(seen.screen, desktop) }
        #expect(seen.all.contains { if case .cursor(let c?) = $0 { c.width == 24 && c.hotX == 2 } else { false } })

        let button = desktop.buttons[0].1
        client.pointer(x: Int(button.midX), y: Int(button.midY), buttons: [])
        client.pointer(x: Int(button.midX), y: Int(button.midY), buttons: .left)
        client.pointer(x: Int(button.midX), y: Int(button.midY), buttons: [])
        for c in "Hé €".unicodeScalars { client.key(Keysym.character(c), down: true); client.key(Keysym.character(c), down: false) }
        client.key(Keysym.command, down: true); client.key(Keysym.character("c"), down: true)
        client.key(Keysym.character("c"), down: false); client.key(Keysym.command, down: false)
        try await eventually("input arrives") { desktop.clickCount == 1 && desktop.typedText == "Hé €" && desktop.events.contains("shortcut command+c") }
        try await eventually("changed areas match") { matches(seen.screen, desktop) }

        desktop.resize()
        try await eventually("resized picture") { seen.screen?.width == 1600 * 2 / 3 && matches(seen.screen, desktop) }
    }

    @Test func plainPasswordAndSixteenBitColour() async throws {
        var options = FakeVNC.Options()
        options.passwordOnly = true
        let desktop = FakeDesktop(width: 1000, height: 1400), mac = try FakeVNC(desktop: desktop, options: options), seen = Seen()
        let (client, run) = try await connect(mac, user: "", depth: .reduced, seen)
        defer { mac.stop(); run.cancel() }
        try await eventually("picture") { seen.updates > 0 }
        #expect(!matches(seen.screen, desktop))            // colours are rounded
        client.setDepth(.full)
        desktop.type("x")
        try await eventually("exact again in full colour") { matches(seen.screen, desktop) }
    }

    @Test func theProbeReportsAServerWithoutTight() async throws {
        let mac = try FakeVNC(desktop: FakeDesktop(width: 400, height: 300))
        defer { mac.stop() }
        let port = try await mac.start()
        let transport = try await TCPTransport.connect(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        let found = try await RFBClient(transport: transport, credentials: Credentials(username: "test", password: "test"), onEvent: { _ in }).probe(seconds: 5)
        #expect(!found.usesTight && !found.continuousUpdates && !found.fences)
    }

    @Test func wrongPasswordSaysSo() async throws {
        let mac = try FakeVNC(desktop: FakeDesktop(width: 400, height: 300)), seen = Seen()
        defer { mac.stop() }
        let (_, run) = try await connect(mac, password: "wrong", seen)
        do { try await run.value; Issue.record("signed in") } catch {
            #expect((error as? RFBError)?.isSignInProblem == true)
        }
    }

    @Test func inputDoesNotWaitForAStalledPicture() async throws {
        var options = FakeVNC.Options()
        options.stallsPicture = true
        let desktop = FakeDesktop(width: 400, height: 300), mac = try FakeVNC(desktop: desktop, options: options), seen = Seen()
        let (client, run) = try await connect(mac, seen)
        defer { mac.stop(); run.cancel() }
        try await eventually("connected") { seen.screen != nil }
        for c in "still typing".unicodeScalars { client.key(Keysym.character(c), down: true) }
        try await eventually("keys arrive", seconds: 2) { desktop.typedText == "still typing" }
        #expect(seen.updates == 0)
    }

    @Test func aDroppedConnectionIsReported() async throws {
        let mac = try FakeVNC(desktop: FakeDesktop(width: 400, height: 300)), seen = Seen()
        defer { mac.stop() }
        let (_, run) = try await connect(mac, seen)
        try await eventually("connected") { seen.updates > 0 }
        mac.dropConnections()
        await #expect(throws: RFBError.closed) { try await run.value }
    }

    @Test func nothingListeningFailsAtOnce() async throws {
        await #expect(throws: RFBError.self) { _ = try await TCPTransport.connect(to: .hostPort(host: "127.0.0.1", port: 1)) }
    }
}

#if !DEBUG
/// How old each picture is when it is ready to show.
private final class Ages: @unchecked Sendable {
    private let lock = NSLock()
    private var screen: Framebuffer?, ages: [Int] = []
    func add(_ e: RFBEvent) {
        lock.withLock {
            if case .screen(let s) = e { screen = s }
            guard case .updated = e, let screen else { return }
            let drawn = screen.withPixels { $0[FakeDesktop.clock.y * screen.width + FakeDesktop.clock.x] & 0xFF_FFFF }
            ages.append(Int((FakeDesktop.milliseconds() &- drawn) & 0xFF_FFFF))
        }
    }
    func reset() { lock.withLock { ages = [] } }
    var summary: (count: Int, middle: Int) { lock.withLock { ages.isEmpty ? (0, 0) : (ages.count, ages.sorted()[ages.count / 2]) } }
}

/// `swift test -c release --filter SpeedTests` prints how long a big Retina screen takes, with the pretend Mac's own compression included.
@Suite(.serialized) struct SpeedTests {
    @Test func aFullRetinaScreen() async throws {
        let desktop = FakeDesktop(width: 3456, height: 2234), mac = try FakeVNC(desktop: desktop), seen = Seen()
        let port = try await mac.start()
        let transport = try await TCPTransport.connect(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        let client = RFBClient(transport: transport, credentials: Credentials(username: "test", password: "test"), onEvent: seen.add), clock = ContinuousClock()
        let start = clock.now
        let run = Task { try await client.run() }
        defer { mac.stop(); run.cancel() }
        while seen.updates == 0 { try await Task.sleep(for: .milliseconds(1)) }
        print("SPEED first full picture, login included: \(clock.now - start)")
        var trips: [Duration] = []
        for i in 0..<40 {
            let before = seen.updates, sent = clock.now
            client.key(Keysym.character(Unicode.Scalar(97 + UInt8(i % 26))), down: true)
            while seen.updates == before { try await Task.sleep(for: .microseconds(200)) }
            trips.append(clock.now - sent)
            try await Task.sleep(for: .milliseconds(20))
        }
        trips.sort()
        print("SPEED key press to changed picture: middle \(trips[20]), slowest \(trips[39])")
        #expect(trips[20] < .milliseconds(200))
    }

    @Test func aPageOfArtworkScrolling() async throws {
        for (width, height, depth) in [(2560, 1600, ColourDepth.full), (2560, 1600, .reduced), (1280, 800, .full), (1280, 800, .reduced)] {
            var options = FakeVNC.Options()
            options.link = (delay: 0.002, speed: 60e6)              // good Wi-Fi
            let desktop = FakeDesktop(width: width, height: height, artwork: true), mac = try FakeVNC(desktop: desktop, options: options), ages = Ages()
            let transport = try await TCPTransport.connect(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: try await mac.start())!))
            let client = RFBClient(transport: transport, credentials: Credentials(username: "test", password: "test"), depth: depth, onEvent: ages.add)
            let run = Task { try await client.run() }
            try await Task.sleep(for: .seconds(1))
            ages.reset()
            try await Task.sleep(for: .seconds(5))
            let (count, middle) = ages.summary
            run.cancel(); mac.stop()
            // Fewer colours round the time away.
            print("SPEED artwork scrolling, \(width) x \(height), \(depth == .full ? "full colour: \(middle) ms old," : "fewer colours:") \(Double(count) / 5) frames a second")
            #expect(count > 0)
        }
    }
}
#endif

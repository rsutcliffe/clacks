import os
import AVFoundation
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
        #expect(try Hello.decode(Hello(version: 1, deviceName: "Old", knowsSizes: false).encode()) == Hello(version: 1, deviceName: "Old", knowsSizes: false))
        #expect(try Hello.decode(Hello(version: 1, deviceName: String(repeating: "x", count: 200)).encode()).knowsSizes)
        let small = ScreenSize(width: 1280, height: 800, pixelWidth: 2560), own = ScreenSize(width: 1800, height: 1169, pixelWidth: 3600)
        let sizes = ScreenSizes(own: own, now: small, all: [small, own])
        #expect(try ScreenSizes.decode(#require(sizes.encode())) == sizes)
        let odd = ScreenSizes(own: own, now: own, all: [own, ScreenSize(width: 100, height: 50, pixelWidth: 100)])
        #expect(try ScreenSizes.decode(#require(odd.encode())).all == [own])
    }

    @Test func damagedMessagesAreRefusedWithoutCrashing() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            let data = Data((0..<Int.random(in: 0...60, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            _ = try? InputEvent.decode(data); _ = try? PointerPosition.decode(data); _ = try? PointerShape.decode(data)
            _ = try? VideoConfig.decode(data); _ = try? Hello.decode(data); _ = try? ScreenSizes.decode(data)
        }
        #expect(throws: LinkError.self) { try InputEvent.decode(InputEvent.text(String(repeating: "a", count: 5000), modifiers: []).encode()) }
        #expect(throws: LinkError.self) { try InputEvent.decode(InputEvent.scroll(dx: 0, dy: .max, at: ScreenPoint(x: 0, y: 0)).encode()) }
    }
}

struct SizeTests {
    private func all(_ list: [(Int, Int, Int)]) -> ScreenSizes {
        let sizes = list.map { ScreenSize(width: $0.0, height: $0.1, pixelWidth: $0.2) }
        return ScreenSizes(own: sizes[0], now: sizes[0], all: sizes)
    }

    @Test func theBestSizeSuitsTheDevice() {
        // A real MacBook's list. An 11-inch iPad is 1180 by 820.
        let book = all([(1800, 1169, 3600), (960, 600, 1920), (1024, 665, 2048), (1147, 716, 2294), (1147, 745, 2294), (1280, 800, 2560), (1512, 982, 3024), (3024, 1964, 3024)])
        #expect(book.best(for: CGSize(width: 1180, height: 820))?.width == 1147)
        #expect(book.best(for: CGSize(width: 820, height: 1180))?.height == 745)
        #expect(book.best(for: CGSize(width: 874, height: 402))?.width ?? 0 >= 1024)
        #expect(book.choices.allSatisfy(\.isSharp) && !book.choices.contains { $0.width < 1024 })
        // A plain monitor has no sharp sizes, so it offers what it has.
        #expect(all([(1920, 1080, 1920), (1280, 720, 1280)]).best(for: CGSize(width: 1180, height: 820))?.width == 1280)
    }
}

struct PacingTests {
    @Test func oneFrameWaitsForEachRefreshOnlyWhenSmoothing() {
        var newest = FrameQueue<Int>()
        newest.push(1); newest.push(2)
        #expect(newest.pop() == 2 && newest.pop() == nil && newest.skipped == 1)
        var smooth = FrameQueue<Int>()
        smooth.limit = 2
        smooth.push(1); smooth.push(2); smooth.push(3)
        #expect(smooth.pop() == 2 && smooth.pop() == 3 && smooth.pop() == nil && smooth.skipped == 1)
    }

    @Test func aLateFrameIsCountedAndAStillScreenIsNot() {
        var timing = FrameTiming()
        for time in [0.0, 0.016, 0.033, 0.050, 0.083, 0.100, 0.600] { timing.shown(at: time) }
        let first = timing.take()
        #expect(first.shown == 6 && first.stutters == 1)
        #expect(timing.take() == (0, 0))
    }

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

    @Test func aDistantMacHasMoreFramesOnTheWay() {
        #expect(FramePacer<Int>.window(roundTripMs: .infinity, framesPerSecond: 60) == 2)       // nothing measured yet
        #expect(FramePacer<Int>.window(roundTripMs: 8, framesPerSecond: 60) == 2)
        #expect(FramePacer<Int>.window(roundTripMs: 80, framesPerSecond: 60) == 6)
        #expect(FramePacer<Int>.window(roundTripMs: 400, framesPerSecond: 120) == 8)
        var pacer = FramePacer<Int>()
        pacer.limit = 3
        #expect([1, 2, 3, 4].compactMap { pacer.offer($0) } == [1, 2, 3])
        pacer.limit = 2                                     // narrowed: nothing more goes until it has drained
        #expect(pacer.finished() == nil)
        #expect(pacer.finished() == 4)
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

    @Test func startingAgainAtOnceStillListens() async throws {       // the helper does this as it starts
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make(), heard = Box(false)
        let server = FastServer(port: 48_073, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        try await Task.sleep(for: .milliseconds(200))
        server.start(keys: [key])
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(500))
        let client = FastClient(host: "127.0.0.1", port: 48_073, key: key, deviceName: "Test") { if case .size = $0 { heard.set(true) } }
        defer { client.close() }
        try await client.connect(timeout: 5)
        try await eventually("a picture") { heard.now }
    }

    @Test func aPairedMacIsFoundByLookingNearby() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make(), heard = Box(false)
        let server = FastServer(port: 48_065, serviceName: "Nearby test") { FakeScreen(desktop: desktop) }
        server.peerToPeer = true
        server.start(keys: [key])
        defer { server.stop() }
        #expect(await FastClient.nearby(key: .make(), timeout: 2) == nil)           // another pair's Mac is not offered
        let found = try #require(await FastClient.nearby(key: key, timeout: 10))
        let client = FastClient(host: "192.0.2.1", port: 1, key: key, nearby: found, deviceName: "iPad") { if case .size = $0 { heard.set(true) } }
        defer { client.close() }
        try await client.connect(timeout: 20)
        try await eventually("a picture") { heard.now }
    }

    @Test func theViewerGetsAPictureOfEachWindowItAsksFor() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let ready = Box(false), got = Box([UInt32: Data]())
        let picture = FakeScreen.samplePicture(red: 1, green: 0, blue: 0)
        let server = FastServer(port: 48_067, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            // One too large to send is left out.
            screen.pictures = [7: picture, 8: Data(count: WindowPicture.maxBytes + 1)]
            return screen
        }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let client = FastClient(host: "127.0.0.1", port: 48_067, key: key, deviceName: "iPad") { event in
            if case .picturesReady = event { ready.set(true) }
            if case .picture(let app, let jpeg) = event { got.change { $0[app] = jpeg } }
        }
        defer { client.close() }
        try await client.connect()
        try await eventually("the helper says it can") { ready.now }
        try await Task.sleep(for: .milliseconds(100))
        client.askForPictures()
        try await eventually("the picture") { got.now[7] == picture }
        #expect(got.now.count == 1)
    }

    @Test func onlyAListedAppIsOpened() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let ready = Box(false), listed = Box([MacApplication]()), opened = Box([String]())
        let notes = MacApplication(id: "com.apple.Notes", name: "Notes")
        let server = FastServer(port: 48_071, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.installed = [notes]
            screen.onLaunch = { id in opened.change { $0.append(id) } }
            return screen
        }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let client = FastClient(host: "127.0.0.1", port: 48_071, key: key, deviceName: "iPad") { event in
            if case .launcherReady = event { ready.set(true) }
            if case .applications(let all) = event { listed.set(all) }
        }
        defer { client.close() }
        try await client.connect()
        try await eventually("the helper says it can") { ready.now }
        try await Task.sleep(for: .milliseconds(100))
        client.launch(application: notes.id)                     // not listed yet
        client.askForApplications()
        try await eventually("the list") { listed.now == [notes] }
        client.launch(application: "com.example.NotThere")
        client.launch(application: notes.id)
        try await eventually("the app opening") { opened.now == [notes.id] }
    }

    @Test func aDamagedListOfAppsIsRefused() {
        let good = ApplicationsWire.encode([MacApplication(id: "a.b", name: "A"), MacApplication(id: "", name: "No identifier")])
        #expect(try! ApplicationsWire.decode(good) == [MacApplication(id: "a.b", name: "A")])
        #expect(throws: LinkError.self) { try ApplicationsWire.decode(good.dropLast()) }
        #expect(throws: LinkError.self) { try ApplicationsWire.identifier(Data(count: ApplicationsWire.maxIdentifier + 1)) }
    }

    @Test func aRecordingPlaysBack() async throws {
        let desktop = FakeDesktop(width: 640, height: 400, animating: true), key = PairedKey.make()
        let server = FastServer(port: 48_069, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let failed = Box([String]()), recorder = Box<Recorder?>(nil)
        let client = FastClient(host: "127.0.0.1", port: 48_069, key: key, deviceName: "iPad") { event in
            if case .frame(let sample) = event { recorder.now?.add(sample) }
        }
        defer { client.close() }
        try await client.connect()
        try await Task.sleep(for: .milliseconds(300))
        let saving = Recorder(folder: folder, name: "test", withSound: true) { why in failed.change { $0.append(why) } }
        recorder.set(saving)
        client.requestKeyframe()
        try await Task.sleep(for: .milliseconds(500))
        saving.add(sound: Data(count: 48_000))              // a quarter of a second of quiet
        try await Task.sleep(for: .seconds(1))
        let files = await saving.finish()
        #expect(failed.now == [])
        let file = try #require(files.first)
        #expect(files.count == 1)
        let asset = AVURLAsset(url: file)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        // The silences are written too, so the sound lasts as long as the picture and stays in step.
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let heard = try await audio.load(.timeRange).duration.seconds, seen = try await video.load(.timeRange).duration.seconds
        #expect(abs(heard - seen) < 0.3, "sound \(heard) s, picture \(seen) s")
        #expect(try await asset.load(.duration).seconds > 1)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(sample) != nil { frames += 1 } }
        #expect(reader.status == .completed)
        #expect(frames > 20)
    }

    @Test func theViewerReadsTheMacsMenusAndPicksFromThem() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 48_063, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.menus = FakeScreen.sampleMenus
            return screen
        }
        server.start(keys: [key])
        let bar = Box<MacMenuBar?>(nil), lines = Box<[MacMenuItem]>([]), noted = Box<[String]>([])
        desktop.onLog = { line in noted.change { $0.append(line) } }
        let client = FastClient(host: "127.0.0.1", port: 48_063, key: key, deviceName: "iPad") {
            if case .menus(let found) = $0 { bar.set(found) }
            if case .menuItems([0, 1], let found) = $0 { lines.set(found) }
        }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(200))
        try await client.connect(timeout: 20)
        try await eventually("menu titles") { bar.now?.titles == ["File", "Edit", "View"] }
        client.openMenu([0, 1])
        try await eventually("a submenu") { lines.now.map(\.title) == ["PDF", "Markdown"] }
        client.chooseMenu(app: "Another app", path: [0, 1, 0], title: "PDF")      // the menus have since changed
        client.chooseMenu(app: "Notes", path: [0, 1, 0], title: "PDF")
        try await eventually("chosen") { noted.now.contains { $0.contains("menu chose PDF") } }
        #expect(noted.now.filter { $0.contains("menu chose") }.count == 1)
    }

    @Test func damagedMenuMessagesAreRefused() throws {
        #expect(throws: LinkError.self) { try MenuWire.path(Data("{\"path\":[]}".utf8)) }
        #expect(throws: LinkError.self) { try MenuWire.path(Data("{\"path\":[-1]}".utf8)) }
        #expect(throws: LinkError.self) { try MenuWire.bar(Data("nonsense".utf8)) }
        let long = MacMenuBar(app: "A", titles: Array(repeating: "t", count: 65))
        #expect(throws: LinkError.self) { try MenuWire.bar(#require(MenuWire.encode(long))) }
        let contents = MenuContents(path: [1], items: [.separator, MacMenuItem("Undo", shortcut: "\u{2318}Z")])
        #expect(try MenuWire.contents(#require(MenuWire.encode(contents))) == contents)
    }

    @Test func theViewerHearsHowLongAFrameTakesToArrive() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), heard = Box<Int?>(nil)
        let (server, client, _) = try await pair(48_061, desktop) { if case .timing(let ms) = $0 { heard.set(ms) } }
        defer { server.stop(); client.close() }
        try await client.connect(timeout: 20)
        // Something has to move, or there is no frame to time.
        for i in 0..<600 where heard.now == nil { desktop.move(to: CGPoint(x: i % 600, y: 100)); desktop.type("a"); try await Task.sleep(for: .milliseconds(10)) }
        #expect(try #require(heard.now) < 1000)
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
            default: break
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

    @Test func anIdentityWithZeroBytesStillConnects() async throws {
        let key = PairedKey(id: Data([0, 7, 0] + [UInt8](repeating: 9, count: 13)), secret: PairedKey.make().secret), desktop = FakeDesktop(width: 640, height: 480)
        let server = FastServer(port: 47_937, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [.make(), key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let client = FastClient(host: "127.0.0.1", port: 47_937, key: key, deviceName: "Test") { _ in }
        try await client.connect()
        client.close()
    }

    @Test func aSecondDeviceTakesOverAndTheFirstIsTold() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 480)
        let server = FastServer(port: 47_935, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(800))
        let first = FastClient(host: "127.0.0.1", port: 47_935, key: key, deviceName: "First") { _ in }
        let second = FastClient(host: "127.0.0.1", port: 47_935, key: key, deviceName: "Second") { _ in }
        try await first.connect(timeout: 20)                 // a busy computer is slow to answer
        try await second.connect(timeout: 20)
        try await first.waitUntilEnded()                  // returns normally, so it does not come back by itself
        #expect(throws: LinkError.self) { try second.sendClipboard(String(repeating: "x", count: 1_048_577)) }
        second.close()
        let late = FastClient(host: "127.0.0.1", port: 47_935, key: key, deviceName: "Late") { _ in }
        late.close()
        await #expect(throws: LinkError.self) { try await late.connect() }
    }
}

@Suite(.serialized) struct ScreenSizeTests {
    @Test func soundArrivesOnlyWhileAskedForAndAPairedMacWakesOthers() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), key = PairedKey.make()
        let buffer = SoundBuffer(), bytes = Box(0), ready = Box(false), info = Box<WakeInfo?>(nil), woken = Box<[String]>([])
        let wake = WakeInfo(addresses: ["02:00:00:00:00:01"], wakes: false)
        let server = FastServer(port: 47_945, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.wake = wake
            return screen
        }
        server.sendWake = { woken.set($0) }
        server.start(keys: [key])
        let client = FastClient(host: "127.0.0.1", port: 47_945, key: key, deviceName: "iPad") {
            switch $0 {
            case .soundReady: ready.set(true)
            case .sound(let data): bytes.change { $0 += data.count }; buffer.add(data)
            case .wakeInfo(let w): info.set(w)
            default: break
            }
        }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        try await eventually("says it has sound and how to wake it") { ready.now && info.now == wake }
        try await Task.sleep(for: .milliseconds(300))
        #expect(bytes.now == 0)

        client.useSound(true)
        try await eventually("sound") { bytes.now > 48_000 }
        var left = [Float](repeating: 0, count: 480), right = left
        buffer.read(left: &left, right: &right, frames: 480)
        #expect(zip(left, right).allSatisfy { abs($0 - $1) < 0.05 } && left.max()! > 0.2 && left.min()! < -0.2)

        client.useSound(false)
        try await Task.sleep(for: .milliseconds(500))
        let stopped = bytes.now
        try await Task.sleep(for: .milliseconds(500))
        #expect(bytes.now == stopped)

        #expect(await FastWake.send(wake.addresses, through: "127.0.0.1", port: 47_945, key: key))
        #expect(woken.now == wake.addresses)
        #expect(await !FastWake.send(wake.addresses, through: "127.0.0.1", port: 47_945, key: .make()))
        #expect(ready.now)                                  // waking through this Mac did not end the visit
    }

    @Test func theSoundBufferWaitsForACushionAndNeverFallsFarBehind() {
        let buffer = SoundBuffer()
        var left = [Float](repeating: 1, count: 100), right = left
        buffer.add(Data(repeating: 1, count: 400))
        buffer.read(left: &left, right: &right, frames: 100)
        #expect(left.allSatisfy { $0 == 0 } && buffer.queuedFrames == 100)          // still filling
        for _ in 0..<100 { buffer.add(Data(repeating: 1, count: 1_920)) }
        #expect(buffer.queuedFrames <= 48_000)                                      // never grows past its ring
        buffer.read(left: &left, right: &right, frames: 100)
        #expect(buffer.queuedFrames <= 3_840)                                       // and the reader skips forward
    }

    private static func samples(_ values: some Sequence<Int16>) -> Data {
        var data = Data()
        for v in values { for _ in 0..<2 { data.append(UInt8(UInt16(bitPattern: v) & 0xFF)); data.append(UInt8(UInt16(bitPattern: v) >> 8)) } }
        return data
    }

    @Test func theSoundBufferKeepsOrderAndFadesAtTheEdges() {
        let buffer = SoundBuffer()
        var next: Int16 = 0
        func add(_ count: Int) { buffer.add(Self.samples((0..<count).map { _ in next &+= 1; return next })) }
        var left = [Float](repeating: 0, count: 960), right = left, heard: [Float] = []
        add(3_840)
        for round in 0..<120 {                                      // more than once round the ring
            buffer.read(left: &left, right: &right, frames: 480)
            #expect(left == right)
            if round > 0, round < 60 { heard += left.prefix(480) }
            add(480)
            if next > 30_000 { next = 0 }
        }
        #expect(zip(heard, heard.dropFirst()).allSatisfy { abs($1 - $0 - 1 / 32_768) < 0.000001 })
        for _ in 0..<7 { buffer.read(left: &left, right: &right, frames: 480) }      // 480 frames are left
        buffer.read(left: &left, right: &right, frames: 960)
        #expect(left[0] != 0 && left[479] == 0 && left[959] == 0)   // runs dry quietly
    }

    @Test func compressedSoundComesBackAndIsSmall() throws {
        let encoder = try #require(SoundCodec.Encoder()), decoder = try #require(SoundCodec.Decoder())
        let tone = Self.samples((0..<48_000).map { Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / SoundBuffer.rate)) })
        let packets = encoder.encode(tone)
        #expect(packets.count > 90 && packets.reduce(0) { $0 + $1.count } < tone.count / 8)
        let back = packets.reduce(into: Data()) { $0 += decoder.decode($1) }
        let values = back.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.dropFirst(9_600)
        let loudness = sqrt(values.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(values.count))
        #expect(abs(loudness - 8_000 / sqrt(2)) < 600)
    }

    @Test func silenceStopsBeingSent() {
        var gate = SilenceGate()
        let quiet = Data(count: 1_920), loud = Data(repeating: 1, count: 1_920)
        let first = gate.passes(loud)
        #expect(first)
        var sent = 0
        for _ in 0..<100 where gate.passes(quiet) { sent += 1 }
        #expect(sent == 20)
        let again = gate.passes(loud), after = gate.passes(quiet)
        #expect(again && after)
    }

    @Test(arguments: [(true, true, true), (false, true, false), (true, false, false)])
    func soundWorksWithAnOlderSide(app: Bool, helper: Bool, compressed: Bool) async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let port: UInt16 = 47_960 + (app ? 0 : 1) + (helper ? 0 : 2)
        let bytes = Box(0), ready = Box(false), packed = Box(false)
        let server = FastServer(port: port, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.wake = WakeInfo(addresses: ["02:00:00:00:00:01"], wakes: true)
            screen.wakeTakes = 3
            return screen
        }
        server.speaksCapabilities = helper
        server.start(keys: [key])
        let woke = Box(false)
        let client = FastClient(host: "127.0.0.1", port: port, key: key, deviceName: "iPad") {
            switch $0 {
            case .soundReady: ready.set(true)
            case .sound(let data): bytes.change { $0 += data.count }
            case .wakeInfo: woke.set(true)
            default: break
            }
        }
        client.speaksCapabilities = app
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        try await eventually("sound offered before the slow waking details") { ready.now }
        #expect(!woke.now)
        client.useSound(true)
        try await eventually("sound") { bytes.now > 48_000 }
        packed.set(client.isDecodingSound)
        #expect(packed.now == compressed)
        try await eventually("waking details follow") { woke.now }
    }

    @Test func anUnchangedPointerIsNotDrawnTwice() throws {
        func image(_ grey: CGFloat) throws -> CGImage {
            let c = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(CGColor(gray: grey, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            return try #require(c.makeImage())
        }
        let first = PointerDrawing(try image(0.2), hotX: 1, hotY: 1)
        let same = PointerDrawing(try image(0.2), hotX: 1, hotY: 1)
        #expect(first != nil && first == same)
        #expect(first != PointerDrawing(try image(0.8), hotX: 1, hotY: 1))
        #expect(first != PointerDrawing(try image(0.2), hotX: 2, hotY: 1))
    }

    @Test func theViewerSaysItsSizeOnlyToAHelperThatListens() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        for (helper, port) in [(true, UInt16(47_970)), (false, 47_971)] {
            let said = Box<[Int]>([])
            let server = FastServer(port: port, serviceName: nil) {
                let screen = FakeScreen(desktop: desktop)
                screen.onFit = { said.set([$0, $1]) }
                return screen
            }
            server.speaksCapabilities = helper
            server.start(keys: [key])
            let client = FastClient(host: "127.0.0.1", port: port, key: key, deviceName: "iPad") { _ in }
            client.viewSize = (1180, 820)
            defer { server.stop(); client.close() }
            try await Task.sleep(for: .milliseconds(300))
            try await client.connect()
            try await Task.sleep(for: .milliseconds(500))
            #expect(said.now == (helper ? [1180, 820] : []))
        }
    }

    /// Red and blue one pixel apart: with shared colour they would both come out purple.
    @Test func fullColourKeepsNeighbouringPixelsApart() async throws {
        #expect(FullColour.canDecode)
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 256, 144, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let picture = try #require(made)
        CVPixelBufferLockBaseAddress(picture, [])
        let base = try #require(CVPixelBufferGetBaseAddress(picture)).assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(picture)
        for y in 0..<144 {
            for x in 0..<256 { (base[y * row + x * 4], base[y * row + x * 4 + 2], base[y * row + x * 4 + 1], base[y * row + x * 4 + 3]) = x % 2 == 0 ? (255, 0, 0, 255) : (0, 255, 0, 255) }
        }
        CVPixelBufferUnlockBaseAddress(picture, [])

        let encoder = try VideoEncoder(width: 256, height: 144, fps: 60, bitrate: 20_000_000, fullColour: true)
        let encoded: EncodedFrame? = await withCheckedContinuation { done in encoder.encode(picture, at: CMTime(value: 1, timescale: 60)) { done.resume(returning: $0) } }
        let frame = try #require(encoded), config = try #require(frame.config), format = try #require(FastClient.format(config))
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                     imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary, decompressionSessionOut: &session)
        nonisolated(unsafe) var out: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(try #require(session), sampleBuffer: try #require(FastClient.sample(frame.data, format)), flags: [], infoFlagsOut: nil) { _, _, image, _, _ in out = image }
        VTDecompressionSessionWaitForAsynchronousFrames(try #require(session))
        let shown = try #require(out)
        CVPixelBufferLockBaseAddress(shown, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(shown, .readOnly) }
        let pixels = try #require(CVPixelBufferGetBaseAddress(shown)).assumingMemoryBound(to: UInt8.self)
        let at = 72 * CVPixelBufferGetBytesPerRow(shown) + 128 * 4
        let blue = Int(pixels[at]) - Int(pixels[at + 4]), red = Int(pixels[at + 6]) - Int(pixels[at + 2])
        #expect(blue > 120 && red > 120, "blue \(blue) red \(red)")
    }

    @Test(arguments: [false, true]) func highRangeVideoArrivesWithTenBitsAndItsCurve(fullColour: Bool) async throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 256, 144, kCVPixelFormatType_ARGB2101010LEPacked, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let encoder = try VideoEncoder(width: 256, height: 144, fps: 60, bitrate: 20_000_000, fullColour: fullColour, highRange: true)
        let picture = try #require(made)
        let encoded: EncodedFrame? = await withCheckedContinuation { done in encoder.encode(picture, at: CMTime(value: 1, timescale: 60)) { done.resume(returning: $0) } }
        let frame = try #require(encoded), config = try #require(frame.config), format = try #require(FastClient.format(config))
        let sample = VideoSample(buffer: try #require(FastClient.sample(frame.data, format)), isKeyframe: true, arrived: 0)
        struct Picture: @unchecked Sendable { let buffer: CVPixelBuffer? }
        let arrived = AsyncStream.makeStream(of: Picture.self)
        let decoder = VideoDecoder(onPicture: { buffer, _ in arrived.continuation.yield(Picture(buffer: buffer)) }, onLost: { arrived.continuation.yield(Picture(buffer: nil)) })
        decoder.decode(sample)
        var shown: CVPixelBuffer?
        for await picture in arrived.stream { shown = picture.buffer; break }
        let out = try #require(shown)
        #expect(CVPixelBufferGetPixelFormatType(out) == kCVPixelFormatType_ARGB2101010LEPacked)
        #expect(CVBufferCopyAttachment(out, kCVImageBufferTransferFunctionKey, nil) as? String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    @Test func aMacsOtherAddressesReachTheViewer() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        for (helper, port) in [(true, UInt16(47_974)), (false, 47_975)] {
            let heard = Box<[String]>([])
            let server = FastServer(port: port, serviceName: nil) {
                let screen = FakeScreen(desktop: desktop)
                screen.otherAddresses = ["studio.local", "100.101.102.103", "not an address", "a/b"]
                return screen
            }
            server.speaksCapabilities = helper
            server.start(keys: [key])
            let client = FastClient(host: "127.0.0.1", port: port, key: key, deviceName: "iPad") { if case .addresses(let found) = $0 { heard.set(found) } }
            defer { server.stop(); client.close() }
            try await Task.sleep(for: .milliseconds(300))
            try await client.connect()
            try await Task.sleep(for: .milliseconds(500))
            #expect(heard.now == (helper ? ["studio.local", "100.101.102.103"] : []))
        }
    }

    @Test func theHelperSaysWhichVersionItIs() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let heard = Box<HelperVersion?>(nil)
        let server = FastServer(port: 47_957, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.version = HelperVersion(version: "1.0", build: 251)
            return screen
        }
        server.start(keys: [key])
        let client = FastClient(host: "127.0.0.1", port: 47_957, key: key, deviceName: "iPad") { if case .helperVersion(let found) = $0 { heard.set(found) } }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        try await Task.sleep(for: .milliseconds(500))
        #expect(heard.now == HelperVersion(version: "1.0", build: 251))
    }

    @Test func aRoundTripIsTimedOverTheLinkItself() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 400), heard = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let server = FastServer(port: 47_981, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        let client = FastClient(host: "127.0.0.1", port: 47_981, key: key, deviceName: "iPad") { if case .roundTrip(let ms) = $0 { heard.withLock { $0 = ms } } }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        try await Task.sleep(for: .milliseconds(500))
        #expect(await client.ping())
        try await Task.sleep(for: .milliseconds(500))
        #expect((heard.withLock { $0 } ?? -1) >= 0)
    }

    @Test func theAddressThatAnswersIsUsed() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 400)
        let server = FastServer(port: 47_976, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))
        // 192.0.2.1 is set aside for examples, so nothing is ever there.
        #expect(await Reach.first(["192.0.2.1", "127.0.0.1"], port: 47_976) == "127.0.0.1")
        #expect(await Reach.first(["127.0.0.1", "192.0.2.1"], port: 47_976) == "127.0.0.1")
        #expect(await Reach.first(["192.0.2.1"], port: 47_976, timeout: .milliseconds(500)) == nil)
    }

    @Test func thisMacListsItsOwnAddressesButNotItsLoopback() {
        let found = Reach.addresses()
        #expect(!found.contains("127.0.0.1"))
        #expect(found.allSatisfy(Reach.isAddress))
    }

    @Test func theViewerHearsOfTheMacsScreensAndCanSwitch() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_977, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.screens = Displays(current: 1, all: [.init(id: 1, name: "Built-in"), .init(id: 44, name: "Studio Display")])
            return screen
        }
        server.start(keys: [key])
        let heard = Box<[UInt32]>([])
        let client = FastClient(host: "127.0.0.1", port: 47_977, key: key, deviceName: "iPad") { if case .displays(let d) = $0 { heard.set([d.current, UInt32(d.all.count)]) } }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        for _ in 0..<500 where heard.now != [1, 2] { try await Task.sleep(for: .milliseconds(20)) }      // a busy computer is slow to answer
        #expect(heard.now == [1, 2])
        client.show(display: 44)
        for _ in 0..<500 where heard.now != [44, 2] { try await Task.sleep(for: .milliseconds(20)) }
        #expect(heard.now == [44, 2])
    }

    @Test func aSecondWayInIsOfferedAndCarriesPictureSoundAndInput() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_978, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.identity = try #require(QuicIdentity.make())
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))

        // The fingerprint arrives over the first way in.
        let pin = Box<Data?>(nil)
        let first = FastClient(host: "127.0.0.1", port: 47_978, key: key, deviceName: "iPad") { if case .quic(let d, _) = $0 { pin.set(d) } }
        try await first.connect()
        for _ in 0..<500 where pin.now == nil { try await Task.sleep(for: .milliseconds(20)) }
        first.close()
        let fingerprint = try #require(pin.now)

        let frames = Box(0), sounds = Box(0), ready = Box(false)
        let client = FastClient(host: "127.0.0.1", port: 47_978, key: key, quic: fingerprint, deviceName: "iPad") {
            switch $0 {
            case .frame: frames.change { $0 += 1 }
            case .sound: sounds.change { $0 += 1 }
            case .soundReady: ready.set(true)
            default: break
            }
        }
        defer { client.close() }
        try await client.connect()
        for _ in 0..<500 where !ready.now || frames.now == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(frames.now > 0)
        client.useSound(true)
        client.send(.button(.left, down: true, clicks: 1, at: ScreenPoint(x: 500_000, y: 500_000)))
        for _ in 0..<500 where sounds.now == 0 || !desktop.events.contains(where: { $0.hasPrefix("left down") }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(sounds.now > 0)
        #expect(desktop.events.contains { $0.hasPrefix("left down") })

        // Ending it at the Mac is still heard as that, not as a dropped link.
        server.disconnect()
        try await client.waitUntilEnded()

        // Neither a key that was never paired nor another certificate gets in.
        let stranger = FastClient(host: "127.0.0.1", port: 47_978, key: .make(), quic: fingerprint, deviceName: "Stranger") { _ in }
        await #expect(throws: LinkError.self) { try await stranger.connect(timeout: 2) }
        let fooled = FastClient(host: "127.0.0.1", port: 47_978, key: key, quic: Data(repeating: 1, count: 32), deviceName: "iPad") { _ in }
        await #expect(throws: LinkError.self) { try await fooled.connect(timeout: 2) }
    }

    @Test func aLinkThatStaysSlowGetsASmallerPictureAndAFastOneTheFullPictureAgain() {
        var size = SizeController()
        for _ in 0..<4 { #expect(size.update(bitrate: 3_000_000, cap: 80_000_000) == nil) }
        #expect(size.update(bitrate: 3_000_000, cap: 80_000_000) == 0.75)
        for _ in 0..<5 { _ = size.update(bitrate: 3_000_000, cap: 80_000_000) }
        for _ in 0..<20 { #expect(size.update(bitrate: 3_000_000, cap: 80_000_000) == nil) }   // never below half
        for _ in 0..<9 { #expect(size.update(bitrate: 20_000_000, cap: 80_000_000) == nil) }
        #expect(size.update(bitrate: 20_000_000, cap: 80_000_000) == 0.75)
        for _ in 0..<9 { _ = size.update(bitrate: 8_000_000, cap: 8_000_000) }
        #expect(size.update(bitrate: 8_000_000, cap: 8_000_000) == 1)      // travel mode's own ceiling counts as fast
    }

    @Test func inTravelModeAStillScreenIsSentOnceMore() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 400), frames = Box(0)
        let server = FastServer(port: 47_983, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        let client = FastClient(host: "127.0.0.1", port: 47_983, key: key, deviceName: "iPad") { if case .frame = $0 { frames.change { $0 += 1 } } }
        client.travels = true
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect(timeout: 20)
        for _ in 0..<500 where frames.now == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(1))
        let settled = frames.now
        desktop.resize()
        try await Task.sleep(for: .seconds(1))
        #expect(frames.now >= settled + 2)      // the change, and the sharper look at it
    }

    @Test func furtherWindowsOfOneDeviceStayAndTheSameWindowTakesItsOwnPlace() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 640, height: 400), ended = Box(0)
        let server = FastServer(port: 47_984, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))
        var clients: [FastClient] = []
        defer { clients.forEach { $0.close() } }
        func open(_ window: Int) async throws {
            let client = FastClient(host: "127.0.0.1", port: 47_984, key: key, deviceName: "Vision") { _ in }
            client.window = window
            clients.append(client)
            try await client.connect(timeout: 20)
            Task { try? await client.waitUntilEnded(); ended.change { $0 += 1 } }
        }
        try await open(0)
        try await open(1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(ended.now == 0)
        try await open(1)
        for _ in 0..<250 where ended.now == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ended.now == 1)
    }

    @Test func onlyAWiredInterfaceWithASelfAssignedAddressCountsAsACable() {
        let found = Cable.interfaces(among: [("lo0", "127.0.0.1"), ("en0", "169.254.1.1"), ("en2", "169.254.145.170"), ("en3", "192.168.4.9"), ("utun4", "100.84.1.1")])
        #expect(found == ["en2"])
    }

    @Test func aProofBoundToOneSessionIsNoUseInAnother() {
        let key = PairedKey.make(), print = Data(repeating: 1, count: 32), first = Data(repeating: 2, count: 32), second = Data(repeating: 3, count: 32)
        let bound = Quic.proof(key, fingerprint: print, session: first)
        #expect(Quic.isPaired(bound, fingerprint: print, session: first, keys: [key]))
        #expect(!Quic.isPaired(bound, fingerprint: print, session: second, keys: [key]))
        #expect(Quic.isPaired(Quic.proof(key, fingerprint: print), fingerprint: print, session: first, keys: [key]))   // the release before
    }

    @Test func overTheExtraStreamTheClipboardAndAFileArriveAndAreAnswered() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_982, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.identity = try #require(QuicIdentity.make())
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))

        let pin = Box<Data?>(nil), streams = Box(false)
        let first = FastClient(host: "127.0.0.1", port: 47_982, key: key, deviceName: "iPad") {
            if case .quic(let d, let s) = $0 { streams.set(s); pin.set(d) }
        }
        try await first.connect()
        for _ in 0..<500 where pin.now == nil { try await Task.sleep(for: .milliseconds(20)) }
        first.close()
        #expect(streams.now)

        let ready = Box(false)
        let client = FastClient(host: "127.0.0.1", port: 47_982, key: key, quic: try #require(pin.now), streams: true, deviceName: "iPad") {
            if case .clipsReady = $0 { ready.set(true) }
        }
        defer { client.close() }
        try await client.connect()
        for _ in 0..<500 where !ready.now { try await Task.sleep(for: .milliseconds(20)) }
        try client.sendClipboard("over the extra stream")
        #expect(await client.clipboardTaken())
        #expect(desktop.clipboardText == "over the extra stream")
    }

    @Test func theViewerHearsWhatIsOpenAndCanBringOneForward() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_976 + 20, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.apps = RunningApps(current: 7, all: [.init(id: 7, name: "Finder"), .init(id: 9, name: "Safari")])
            return screen
        }
        server.start(keys: [key])
        let heard = Box<[UInt32]>([]), alone = Box<UInt32>(0)
        let client = FastClient(host: "127.0.0.1", port: 47_996, key: key, deviceName: "iPad") {
            if case .apps(let a) = $0 { heard.set([a.current, UInt32(a.all.count)]) }
            if case .window(let app) = $0 { alone.set(app) }
        }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect(timeout: 20)
        for _ in 0..<500 where heard.now != [7, 2] { try await Task.sleep(for: .milliseconds(20)) }
        #expect(heard.now == [7, 2])
        client.activate(app: 9)
        for _ in 0..<500 where heard.now != [9, 2] { try await Task.sleep(for: .milliseconds(20)) }
        #expect(heard.now == [9, 2])
        client.showWindow(app: 9)
        for _ in 0..<500 where alone.now != 9 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(alone.now == 9)
        client.showWindow(app: 0)
        for _ in 0..<500 where alone.now != 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(alone.now == 0)
    }

    @Test func picturesLinksAndStyledTextCrossBothWays() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_976 + 22, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        let heard = Box<Clip?>(nil), ready = Box(false)
        let client = FastClient(host: "127.0.0.1", port: 47_998, key: key, deviceName: "iPad") {
            if case .clip(let clip) = $0 { heard.set(clip) }
            if case .clipsReady = $0 { ready.set(true) }
        }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect(timeout: 20)
        for _ in 0..<500 where !ready.now { try await Task.sleep(for: .milliseconds(20)) }
        // Larger than the old limit for text.
        let out = Clip(text: "a picture", rtf: Data("{}".utf8), png: Data(repeating: 7, count: 3_000_000))
        try client.send(out)
        for _ in 0..<500 where desktop.receivedClip != out { try await Task.sleep(for: .milliseconds(20)) }
        #expect(desktop.receivedClip == out)
        let back = Clip(url: "https://example.com", html: Data("<b>x</b>".utf8))
        desktop.copy(back)
        for _ in 0..<500 where heard.now != back { try await Task.sleep(for: .milliseconds(20)) }
        #expect(heard.now == back)
        #expect(throws: LinkError.self) { try client.send(Clip(png: Data(count: Clip.limit + 1))) }
    }

    @Test func aFileArrivesInPiecesAndWritesOverNothing() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let folder = FileManager.default.temporaryDirectory.appending(path: "farside-\(UUID().uuidString)")
        let downloads = folder.appending(path: "downloads"), source = folder.appending(path: "photo.bin")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: source)
        try Data("half".utf8).write(to: downloads.appending(path: ".farside-left-behind.part"))
        let server = FastServer(port: 47_976 + 24, serviceName: nil) { let screen = FakeScreen(desktop: desktop); screen.folder = downloads; return screen }
        server.start(keys: [key])
        let ready = Box(false)
        let client = FastClient(host: "127.0.0.1", port: 48_000, key: key, deviceName: "iPad") { if case .filesReady = $0 { ready.set(true) } }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect(timeout: 20)
        for _ in 0..<500 where !ready.now { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try await client.send(file: source) == "photo.bin")
        #expect(try await client.send(file: source) == "photo 2.bin")
        #expect(try Data(contentsOf: downloads.appending(path: "photo 2.bin")) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted() == ["photo 2.bin", "photo.bin"])
        #expect(FileTransfer.safeName("../../.ssh/authorized_keys") == "authorized_keys")
        #expect(FileTransfer.safeName("..") == "File")
        #expect(FileTransfer.safeName(".zshrc") == "zshrc")
        // Somewhere other than Downloads: the Mac is asked, and says the folder too. The next is Downloads again.
        #expect(try await client.send(file: source, to: .open) == "photo 3.bin/downloads")
        for _ in 0..<500 where !desktop.events.contains("deliver open photo 3.bin") { try await Task.sleep(for: .milliseconds(20)) }
        #expect(desktop.events.contains("deliver open photo 3.bin"))
        #expect(try await client.send(file: source) == "photo 4.bin")
    }

    @Test func theMacHearsTheMicrophoneOnlyWhereItCanPlayIt() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_976 + 26, serviceName: nil) { let screen = FakeScreen(desktop: desktop); screen.hasMicrophone = true; return screen }
        server.start(keys: [key])
        let ready = Box(false)
        let client = FastClient(host: "127.0.0.1", port: 48_002, key: key, deviceName: "iPad") { if case .micReady(true) = $0 { ready.set(true) } }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect(timeout: 20)
        for _ in 0..<500 where !ready.now { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ready.now)
        client.speak(Data((0..<19_200).map { UInt8($0 % 7) }))          // a tenth of a second
        for _ in 0..<500 where !desktop.events.contains("heard true") { try await Task.sleep(for: .milliseconds(20)) }
        client.speak(nil)
        for _ in 0..<500 where !desktop.events.contains("microphone off") { try await Task.sleep(for: .milliseconds(20)) }
        #expect(desktop.events.contains("heard true") && desktop.events.contains("microphone off"))
    }

    @Test func aPencilAndMouseMovementsReachAHelperThatTakesThem() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        let server = FastServer(port: 47_976 + 28, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        let ready = Box(false)
        let client = FastClient(host: "127.0.0.1", port: 48_004, key: key, deviceName: "iPad") { if case .preciseReady = $0 { ready.set(true) } }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect(timeout: 20)
        for _ in 0..<500 where !ready.now { try await Task.sleep(for: .milliseconds(20)) }
        client.send(.nudge(dx: -3, dy: 7))
        client.send(.press(.left, down: true))
        client.send(.pen(.down, at: ScreenPoint(x: 500_000, y: 500_000), pressure: 32_768, tiltX: -500, tiltY: 250, clicks: 1))
        let wanted = ["nudge -3 7", "press true", "pen down 32768 -500 250"]
        for _ in 0..<500 where !wanted.allSatisfy(desktop.events.contains) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(wanted.allSatisfy(desktop.events.contains))
    }

    @Test func theViewerSaysHowFastItDrawsOnlyToAHelperThatListens() async throws {
        let desktop = FakeDesktop(width: 640, height: 400), key = PairedKey.make()
        for (helper, port) in [(true, UInt16(47_972)), (false, 47_973)] {
            let said = Box<[Int]>([])
            let server = FastServer(port: port, serviceName: nil) {
                let screen = FakeScreen(desktop: desktop)
                screen.onTune = { rate, colour, range in said.set([rate, colour ? 1 : 0, range ? 1 : 0]) }
                return screen
            }
            server.speaksCapabilities = helper
            server.start(keys: [key])
            let client = FastClient(host: "127.0.0.1", port: port, key: key, deviceName: "iPad") { _ in }
            client.framesPerSecond = 120
            client.showsHighRange = true
            defer { server.stop(); client.close() }
            try await Task.sleep(for: .milliseconds(300))
            try await client.connect()
            try await Task.sleep(for: .milliseconds(500))
            #expect(said.now == (helper ? [120, FullColour.canDecode ? 1 : 0, 1] : []))
        }
    }

    @Test func aFittedScreenHasTheViewersShape() {
        let sizes = FittedScreen.sizes(width: 820, height: 1180)                    // held upright
        #expect(sizes.map(\.width) == [1180, 1474, 1770] || sizes.map(\.width) == [1180, 1475 / 2 * 2, 1770])
        #expect(sizes.allSatisfy { abs(Double($0.width) / Double($0.height) - 1180.0 / 820) < 0.005 && $0.width % 2 == 0 && $0.height % 2 == 0 })
        #expect(FittedScreen.sizes(width: 3000, height: 2000).allSatisfy { $0.width * 2 <= 4096 })
        #expect(FittedScreen.sizes(width: 852, height: 393)[0].width == 1024)      // an iPhone still gets a usable screen
        #expect(FittedScreen.sizes(width: 0, height: 0).isEmpty)
    }

    @Test func wakingDetailsAreReadFromAMac() throws {
        let ifconfig = """
        lo0: flags=8049<UP,LOOPBACK,RUNNING> mtu 16384
        \tinet 127.0.0.1 netmask 0xff000000
        en0: flags=8863<UP,BROADCAST,RUNNING> mtu 1500
        \tether 02:00:00:00:00:0a
        \tinet 10.1.2.3 netmask 0xffffff00 broadcast 10.1.2.255
        en3: flags=8963<UP,BROADCAST,RUNNING> mtu 1500
        \tether 02:00:00:00:00:0b
        utun0: flags=8051<UP,RUNNING> mtu 1380
        """
        #expect(WakeInfo.parse(ifconfig: ifconfig, pmset: " sleep 1\n womp                 1\n") == WakeInfo(addresses: ["02:00:00:00:00:0a"], wakes: true))
        #expect(WakeInfo.parse(ifconfig: "", pmset: "") == WakeInfo(addresses: [], wakes: nil))
        // macOS 27.3 hides an app's own addresses behind a placeholder. The port list and the system still tell.
        let hidden = "en0: flags=8863<UP> mtu 1500\n\tether 02:00:00:00:00:00\n\tinet 10.1.2.3\n"
        let ports = "Hardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 02:00:00:00:00:0c\n"
        #expect(WakeInfo.parse(ifconfig: hidden, pmset: "").addresses == [])
        #expect(WakeInfo.parse(ifconfig: hidden, pmset: "", ports: ports, current: ["en0": "02:00:00:00:00:0d"]).addresses
                == ["02:00:00:00:00:0d", "02:00:00:00:00:0c"])
        #expect(WakeInfo.parse(ifconfig: ifconfig, pmset: "", ports: ports).addresses == ["02:00:00:00:00:0a", "02:00:00:00:00:0c"])
        #expect(try WakeInfo.decode(Data([1, 2, 0, 0, 0, 0, 0])).addresses == [])
        let packet = WakeSignal.packet("02:00:00:00:00:0a")!
        #expect(packet.count == 102 && packet.prefix(6) == Data(repeating: 0xFF, count: 6) && packet.suffix(6) == Data([2, 0, 0, 0, 0, 10]))
        #expect(WakeSignal.packet("nonsense") == nil)
    }

    @Test func aLockedScreenIsSaidToBeSo() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), key = PairedKey.make(), heard = Box<Bool?>(nil)
        let server = FastServer(port: 47_946, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.locked = true
            return screen
        }
        server.start(keys: [key])
        let client = FastClient(host: "127.0.0.1", port: 47_946, key: key, deviceName: "iPad") {
            if case .locked(let locked) = $0 { heard.set(locked) }
        }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        try await eventually("locked") { heard.now == true }
    }

    @Test func aCoveredScreenIsNamed() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), key = PairedKey.make(), heard = Box("")
        let server = FastServer(port: 47_944, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.cover = "Other App"
            return screen
        }
        server.start(keys: [key])
        let client = FastClient(host: "127.0.0.1", port: 47_944, key: key, deviceName: "iPad Air 11-inch (M4)") {
            if case .covered(let name) = $0 { heard.set(name ?? "") }
        }
        defer { server.stop(); client.close() }
        try await Task.sleep(for: .milliseconds(300))
        try await client.connect()
        try await eventually("named") { heard.now == "Other App" }
    }

    @Test func theSizeChangesAndGoesBackHoweverTheVisitEnds() async throws {
        let key = PairedKey.make(), desktop = FakeDesktop(width: 1800, height: 1200)
        let server = FastServer(port: 47_936, serviceName: nil) { FakeScreen(desktop: desktop) }
        server.start(keys: [key])
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(200))
        for endedByMac in [true, false] {
            let sizes = Box<ScreenSizes?>(nil), picture = Box(0), answers = Box(0)
            let client = FastClient(host: "127.0.0.1", port: 47_936, key: key, deviceName: "Test") {
                if case .sizes(let s) = $0 { sizes.set(s); answers.change { $0 += 1 } }
                if case .size(let w, _) = $0 { picture.set(w) }
            }
            try await client.connect()
            try await eventually("sizes") { sizes.now != nil }
            let small = ScreenSize(width: 600, height: 400, pixelWidth: 1200)
            client.use(small)
            try await eventually("the picture follows") { sizes.now?.now == small && picture.now == 1200 }
            let before = answers.now
            client.use(ScreenSize(width: 999, height: 999, pixelWidth: 999))
            try await eventually("an answer, and no change") { answers.now > before }
            #expect(sizes.now?.now == small)
            if endedByMac { server.disconnect() } else { client.close() }
            try await eventually("its own size again") { desktop.width == 1800 }
        }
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

/// A Mac lists its sizes in no order. An unchanged list sent as a new one redrew the iPad's controls every second.
@Test func sizeListsInAnyOrderAreEqual() {
    let all = (1...8).map { ScreenSize(width: 320 * $0, height: 200 * $0, pixelWidth: 640 * $0) }
    let one = ScreenSizes(own: all[0], now: all[0], all: all)
    #expect(one == ScreenSizes(own: all[0], now: all[0], all: all.reversed()))
}

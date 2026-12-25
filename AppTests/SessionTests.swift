import FakeMac
import os
import FastLink
import Foundation
import Network
import RFB
import Testing
import UIKit
@testable import Farside

/// Whole visits: the app's own session and screen view, against a pretend Mac on this device.
@MainActor @Suite(.serialized) struct SessionTests {
    private func eventually(_ what: Comment, seconds: Double = 15, _ check: () -> Bool) async throws {
        let end = Date.now + seconds
        while !check() { try #require(Date.now < end, what); try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Not the helper's usual port, which a real helper on this computer may hold. A new one for each test: a pretend
    /// helper that is still stopping would otherwise answer the next test.
    private static var port: UInt16 = 47_980
    init() { Self.port += 1; Session.helperPort = Self.port }

    private func visit(_ computer: Computer, password: String?) throws -> (Session, ComputerStore, UIWindow) {
        let store = ComputerStore(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        var computer = computer
        computer.isMuted = true                     // the pretend Mac's tone would come out of this computer's speakers
        try store.save(computer)
        try Secrets.setPassword(password, computer.id)
        let session = Session(computer, store: store)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view = session.screen
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return (session, store, window)
    }

    @Test func screenSharingFromPasswordPromptToReconnection() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start())
        defer { mac.stop() }
        let computer = Computer(name: "Test", host: "127.0.0.1", screenSharingPort: port, usesTunnel: false)
        let (session, store, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }

        session.start()
        try await eventually("asks for a password") { session.phase == .signIn(nil) }
        session.signIn(username: "test", password: "wrong")
        try await eventually("says it was refused") { if case .signIn(let why?) = session.phase { why.contains("refused") } else { false } }
        session.signIn(username: "test", password: "test")
        try await eventually("connects") { session.phase == .live }
        #expect(session.route == .open)
        try await eventually("sizes the screen") { session.screen.viewport.content == CGSize(width: 1600, height: 1000) }

        session.screen.insertText("Hi")
        session.cycle(.command)
        #expect(session.modifiers[.command] == .once)
        session.screen.insertText("s")
        #expect(session.modifiers.isEmpty)                 // used once, then off
        session.screen.tapKey(0x2A)
        try await eventually("keys arrive") { desktop.typedText == "H" && desktop.events.contains("shortcut command+s") }

        session.isViewOnly = true
        session.screen.insertText("nothing")
        session.isViewOnly = false
        session.screen.insertText("!")
        try await eventually("look only sends nothing") { desktop.typedText == "H!" }

        mac.dropConnections()
        try await eventually("notices") { session.phase == .reconnecting }
        try await eventually("comes back by itself") { session.phase == .live }
        try await eventually("has a picture again") { session.screen.picture?.source.framebuffer != nil }
        session.stop()
        #expect(store.lastScreen(computer.id) != nil)
        #expect(store.computers.first?.lastUsed != nil)
    }

    @Test func aShortTripAwayKeepsTheConnectionAndALongOneMakesItAgain() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start())
        defer { mac.stop() }
        let computer = Computer(name: "Test", host: "127.0.0.1", username: "test", screenSharingPort: port, usesTunnel: false)
        let (session, _, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }
        session.connectUnencrypted()
        try await eventually("connects") { session.phase == .live }

        session.leaveScreen()
        #expect(session.phase == .live)                    // still there while iPadOS allows it
        session.returnToScreen()
        #expect(session.phase == .live)

        session.leaveScreen()
        session.disconnectForNow()                         // the time allowed has run out
        #expect(session.phase == .reconnecting)
        session.returnToScreen()
        try await eventually("comes back") { session.phase == .live }
    }

    @Test func anUnusedConnectionIsEndedAndTheMacLocked() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start())
        defer { mac.stop() }
        let computer = Computer(name: "Test", host: "127.0.0.1", username: "test", screenSharingPort: port, usesTunnel: false)
        let (session, _, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }
        session.connectUnencrypted()
        try await eventually("connects") { session.phase == .live }

        session.screen.lastUse = .now
        session.idleLimit = 4                              // only now, so that a slow connection is not ended first
        try await eventually("warns first") { session.idleSecondsLeft != nil }
        session.keepOn()
        #expect(session.idleSecondsLeft == nil)
        #expect(session.phase == .live)

        session.isViewOnly = true                          // the lock is sent even so
        try await eventually("ends by itself") { session.phase == .idle(minutes: 0) }
        try await eventually("locks the Mac") { desktop.events.contains { $0.hasPrefix("shortcut") && $0.hasSuffix("+q") && $0.contains("control") && $0.contains("command") } }
    }

    @Test func nothingIsTypedBehindTheLockCover() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start())
        defer { mac.stop() }
        let computer = Computer(name: "Test", host: "127.0.0.1", username: "test", screenSharingPort: port, usesTunnel: false)
        let (session, _, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }
        session.connectUnencrypted()
        try await eventually("connects") { session.phase == .live }
        #expect(session.screen.isFirstResponder)

        session.screen.isBlocked = true
        #expect(!session.screen.isFirstResponder)          // a hardware keyboard has nowhere to type
        #expect(!session.screen.becomeFirstResponder())
        session.screen.insertText("secret")
        session.screen.tapKey(0x04, character: "a")
        session.screen.isBlocked = false
        #expect(session.screen.isFirstResponder)
        session.screen.insertText("!")
        try await eventually("only what came after") { desktop.typedText == "!" }
    }

    @Test func aMacsPictureIsKeptUntilItChanges() throws {
        let store = ComputerStore(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        let computer = Computer(name: "Studio", host: "127.0.0.1")
        try store.save(computer)
        #expect(store.lastScreen(computer.id) == nil)
        func image(_ side: CGFloat) -> UIImage { UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { $0.fill(CGRect(x: 0, y: 0, width: side, height: side)) } }
        store.setLastScreen(image(10), computer.id)
        let first = try #require(store.lastScreen(computer.id))
        #expect(store.lastScreen(computer.id) === first)
        store.setLastScreen(image(20), computer.id)
        #expect(try #require(store.lastScreen(computer.id)).size.width > first.size.width)
        try store.remove(computer)
        #expect(store.lastScreen(computer.id) == nil)
    }

    @Test func theHelperIsPreferredAndScreenSharingIsTheFallback() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start()), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) { FakeScreen(desktop: desktop) }
        helper.start(keys: [key])
        defer { mac.stop(); helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let computer = Computer(name: "Test", host: "127.0.0.1", username: "test", screenSharingPort: port, usesTunnel: false, isPaired: true)
        try Secrets.setPairedKey(key, computer.id)
        let (session, _, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }

        session.start()
        try await eventually("connects") { session.phase == .live }
        #expect(session.route == .fast)
        try await eventually("shows video") { session.screen.viewport.content.width == 1600 && session.screen.showsVideo }
        session.screen.insertText("Zoë")
        try await eventually("text arrives") { desktop.typedText == "Zoë" }
        try await Task.sleep(for: .milliseconds(500))
        try await eventually("decodes and draws it") { (session.screen.picture?.videoDraws ?? 0) > 0 }
        #expect(session.screen.picture?.snapshot() != nil)
        desktop.setClipboard("copied on the Mac")
        try await eventually("says it was copied") { session.toast?.text == "Copied to this device" }

        UIPasteboard.general.string = "copied here"
        session.cycle(.command)
        session.screen.insertText("v")
        try await eventually("the text goes first, then the paste") { desktop.clipboardText == "copied here" && desktop.events.contains("key 9 command") }
        let pastes = { desktop.events.filter { $0 == "key 9 command" }.count }
        #expect(pastes() == 1)
        session.pasteToMac()
        try await eventually("the Paste button pastes too") { pastes() == 2 }

        helper.disconnect()
        try await eventually("ends without coming straight back") { session.phase == .ended }
        helper.stop()
        try await Task.sleep(for: .milliseconds(200))
        let (later, _, laterWindow) = try visit(computer, password: "test")
        defer { later.stop(); laterWindow.isHidden = true }
        later.start()
        try await eventually("asks before giving up encryption") { later.phase == .unencrypted }
        later.connectUnencrypted()
        try await eventually("uses Screen Sharing when the helper is gone") { later.phase == .live && later.route == .open }
    }

    @Test func aMacIsFoundAtAnotherOfItsAddresses() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.otherAddresses = ["127.0.0.1", "192.0.2.7"]
            return screen
        }
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        // The saved number leads nowhere, as at a friend's house. 192.0.2.x is set aside for examples.
        var computer = Computer(name: "Test", host: "192.0.2.1", isPaired: true)
        computer.otherHosts = ["127.0.0.1"]
        try Secrets.setPairedKey(key, computer.id)
        let (session, store, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }

        session.start()
        try await eventually("connects") { session.phase == .live && session.route == .fast }
        try await eventually("remembers what the Mac says") { store.computers.first?.otherHosts == ["127.0.0.1", "192.0.2.7"] }
    }

    @Test func aMacThatCannotBeReachedOverQuicIsReachedAsBefore() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) { FakeScreen(desktop: desktop) }
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        var computer = Computer(name: "Test", host: "127.0.0.1", isPaired: true)
        computer.quicPin = Data(repeating: 1, count: 32)                // nothing answers it
        try Secrets.setPairedKey(key, computer.id)
        let (session, _, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }

        session.start()
        try await eventually("goes live the first way") { session.phase == .live && session.route == .fast }
    }

    @Test func screenSharingMovesToTheHelperOnceItStarts() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start()), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) { FakeScreen(desktop: desktop) }
        defer { mac.stop(); helper.stop() }
        let computer = Computer(name: "Test", host: "127.0.0.1", username: "test", screenSharingPort: port, usesTunnel: false, isPaired: true)
        try Secrets.setPairedKey(key, computer.id)
        let (session, _, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }

        session.connectUnencrypted()                                   // at the login window: no helper yet
        try await eventually("connects without it") { session.phase == .live && session.route == .open }
        helper.start(keys: [key])
        try await eventually("moves over", seconds: 30) { session.route == .fast && session.phase == .live }
        try await eventually("shows video") { session.screen.showsVideo }
        #expect(session.toast?.text == "Now using the Fast connection")
    }

    @Test func aCardSaysWhetherItsMacIsHere() {
        let seen = [Discovery.Found(name: "Studio", hasHelper: true, hasScreenSharing: true), Discovery.Found(name: "Living Room", hasHelper: false, hasScreenSharing: true)]
        #expect(Discovery.status(of: Computer(name: "Studio", host: "10.0.0.2"), in: seen) == .helperReady)
        #expect(Discovery.status(of: Computer(name: "Telly", host: "Living-Room.local"), in: seen) == .online)
        #expect(Discovery.status(of: Computer(name: "Away", host: "away.local"), in: seen) == .unseen)
        #expect(Discovery.status(of: Computer(name: "Away", host: "away.local"), in: []) == nil)
    }

    @Test func theViewComesCloserToABoxBeingTypedIn() {
        var view = Viewport()
        view.content = CGSize(width: 2000, height: 1000)
        view.bounds = CGSize(width: 1000, height: 500)
        view.follow(CGRect(x: 0.6, y: 0.4, width: 0.3, height: 0.05))
        #expect(view.zoom == 3)
        let centre = view.point(for: CGPoint(x: 0.75, y: 0.425))
        #expect(abs(centre.x - 500) < 1 && abs(centre.y - 250) < 1)
        view.follow(CGRect(x: 0, y: 0, width: 1, height: 0.5))      // as wide as the screen: stays whole
        #expect(view.zoom == 1)
    }

    @Test func aMonitorTakesThePictureAndGivesItBack() {
        let screen = ScreenView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        screen.showContent(CGSize(width: 1920, height: 1080), isVideo: true)
        let monitor = UIView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        screen.away = monitor
        #expect(screen.picture?.superview === monitor)
        #expect(screen.viewport.bounds == monitor.bounds.size)
        screen.away = nil
        #expect(screen.picture?.superview === screen)
        #expect(screen.viewport.bounds == screen.bounds.size)
        #expect(Set(Shortcut.all.map(\.id)).count == Shortcut.all.count)
        #expect(Shortcut.usual.split(separator: ",").allSatisfy { id in Shortcut.all.contains { $0.id == id } })
    }

    @Test func theMacsOtherScreenCanBeShown() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.screens = Displays(current: 1, all: [.init(id: 1, name: "Built-in"), .init(id: 44, name: "Studio Display")])
            return screen
        }
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let computer = Computer(name: "Test", host: "127.0.0.1", isPaired: true)
        try Secrets.setPairedKey(key, computer.id)
        let (session, _, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }

        session.start()
        try await eventually("hears of both screens") { session.displays?.all.count == 2 }
        #expect(session.displays?.position == 1)
        session.showScreen(try #require(session.displays?.next?.id))
        try await eventually("shows the second") { session.displays?.current == 44 && session.displays?.position == 2 }
        #expect(session.displays?.next?.id == 1)
    }

    @Test func theScreenSizeIsRememberedAndPutBack() async throws {
        let desktop = FakeDesktop(width: 1800, height: 1200), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) { FakeScreen(desktop: desktop) }
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let computer = Computer(name: "Test", host: "127.0.0.1", isPaired: true), small = ScreenSize(width: 1280, height: 800, pixelWidth: 2560)
        try Secrets.setPairedKey(key, computer.id)
        let (session, store, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }
        session.start()
        try await eventually("knows the sizes") { session.sizes != nil }
        #expect(session.bestSize != nil && session.screen.pixelsPerPoint == 2)
        session.choose(small)
        #expect(session.isChangingSize)
        try await eventually("changes") { session.sizes?.now == small && session.screen.viewport.content.width == 2560 && !session.isChangingSize }
        #expect(session.toast == nil)
        session.stop()
        try await eventually("its own size again") { desktop.width == 1800 }

        let saved = try #require(store.computers.first)
        #expect(saved.screenSize == small)
        let again = Session(saved, store: store)
        defer { again.stop() }
        again.start()
        try await eventually("asks for it by itself") { again.sizes?.now == small }
        again.choose(try #require(again.sizes?.own))
        try await eventually("back by choice") { desktop.width == 1800 }
        #expect(store.computers.first?.screenSize == nil)
    }

    @Test func anAppPickedHereGetsItsOwnSize() async throws {
        let desktop = FakeDesktop(width: 1800, height: 1200), key = PairedKey.make()
        let helper = FastServer(port: Session.helperPort, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.apps = RunningApps(current: 1, all: [.init(id: 1, name: "Notes"), .init(id: 2, name: "Terminal")])
            return screen
        }
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        UserDefaults.standard.set(true, forKey: "sizePerApp")
        defer { UserDefaults.standard.removeObject(forKey: "sizePerApp") }
        let computer = Computer(name: "Test", host: "127.0.0.1", isPaired: true), small = ScreenSize(width: 1280, height: 800, pixelWidth: 2560)
        try Secrets.setPairedKey(key, computer.id)
        let (session, store, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }
        session.start()
        try await eventually("knows the sizes and apps") { session.sizes != nil && session.apps != nil }
        session.choose(small)                                        // while Notes is in front
        try await eventually("changes") { session.sizes?.now == small && !session.isChangingSize }
        #expect(store.computers.first?.appSizes == ["Notes": small])
        // A blur set from the Computers screen during the visit survives what the visit saves.
        var blurred = try #require(store.computers.first)
        blurred.blursPicture = true
        try store.save(blurred)
        session.choose(small)
        #expect(store.computers.first?.blursPicture == true)
        #expect(store.computers.first?.screenSize == nil)
        session.showApp(2)
        try await eventually("Terminal has no size of its own") { desktop.width == 1800 && !session.isChangingSize }
        session.showApp(1)
        try await eventually("Notes has") { session.sizes?.now == small }
    }

    @Test func aSizeChangeThatShowsNothingIsReportedAndACoveredScreenIsNamed() async throws {
        let desktop = FakeDesktop(width: 1800, height: 1200), key = PairedKey.make()
        nonisolated(unsafe) var cover: String?      // set between the two visits
        let helper = FastServer(port: Session.helperPort, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.keepsPicture = true
            screen.cover = cover
            return screen
        }
        try await Task.sleep(for: .seconds(2))       // the port is shared with the test before
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))
        let computer = Computer(name: "Test", host: "127.0.0.1", isPaired: true)
        try Secrets.setPairedKey(key, computer.id)
        let (session, store, window) = try visit(computer, password: nil)
        defer { session.stop(); window.isHidden = true }
        session.start()
        try await eventually("knows the sizes") { session.sizes != nil && session.screen.viewport.content.width > 0 }
        session.choose(ScreenSize(width: 1280, height: 800, pixelWidth: 2560))
        try await eventually("says the picture did not change", seconds: 15) { session.toast?.text.contains("has not changed size") == true }
        session.stop()

        cover = "Other App"
        try await Task.sleep(for: .seconds(1))
        let again = Session(try #require(store.computers.first), store: store)
        defer { again.stop() }
        again.start()
        try await eventually("names what covers the screen") { again.coveredBy == "Other App" && again.sizes != nil }
        #expect(again.toast?.text.contains("Other App") == true)
        try await Task.sleep(for: .seconds(1))
        #expect(desktop.width == 1800)                     // the remembered size is left alone
    }

    @Test func aSleepingMacIsWokenByAnotherAndOneThatStaysAsleepIsReported() async throws {
        let desktop = FakeDesktop(width: 1280, height: 800), key = PairedKey.make()
        let asleep = try FakeVNC(desktop: desktop, port: 47_950)
        defer { asleep.stop() }
        let helper = FastServer(port: Session.helperPort, serviceName: nil) { FakeScreen(desktop: desktop) }
        let signals = OSAllocatedUnfairLock(initialState: [[String]]())
        helper.sendWake = { addresses in
            signals.withLock { $0.append(addresses) }
            Task { _ = try? await asleep.start() }                      // it wakes up
        }
        try await Task.sleep(for: .seconds(2))
        helper.start(keys: [key])
        defer { helper.stop() }
        try await Task.sleep(for: .milliseconds(300))

        var other = Computer(name: "Awake", host: "127.0.0.1", isPaired: true)
        other.helperWakes = true
        try Secrets.setPairedKey(key, other.id)
        var computer = Computer(name: "Sleeper", host: "127.0.0.1", username: "test", screenSharingPort: 47_950, usesTunnel: false)
        computer.hardwareAddresses = ["02:00:00:00:00:01"]
        let (session, store, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }
        try store.save(other)
        session.start()
        try await eventually("says it is waking") { session.phase == .connecting("Waking Sleeper") }
        try await eventually("wakes and connects", seconds: 30) { session.phase == .live }
        #expect(signals.withLock { $0.first } == ["02:00:00:00:00:01"])
        session.stop()

        computer.screenSharingPort = 47_951                             // nothing ever answers here
        let (never, _, second) = try visit(computer, password: "test")
        defer { never.stop(); second.isHidden = true }
        never.wakeSeconds = 5
        never.start()
        try await eventually("gives up with a reason", seconds: 30) {
            if case .problem(let text) = never.phase { text.contains("did not wake") } else { false }
        }
    }

    @Test func switchingLetsGoOfTheFirstMacBeforeTheSecond() async throws {
        let desks = [FakeDesktop(width: 1600, height: 1000), FakeDesktop(width: 1280, height: 800)], macs = try desks.map { try FakeVNC(desktop: $0) }
        defer { macs.forEach { $0.stop() } }
        var visits: [(Session, UIWindow)] = []
        defer { visits.forEach { $0.0.stop(); $0.1.isHidden = true } }
        for (i, mac) in macs.enumerated() {
            let (session, _, window) = try visit(Computer(name: "Mac \(i)", host: "127.0.0.1", username: "test", screenSharingPort: Int(try await mac.start()), usesTunnel: false), password: "test")
            visits.append((session, window))
        }
        let (first, second) = (visits[0].0, visits[1].0)
        first.start()
        try await eventually("the first") { first.phase == .live }
        first.screen.remote?.button(.left, down: true, clicks: 1, at: CGPoint(x: 0.5, y: 0.5))
        try await eventually("pressed") { desks[0].events.contains { $0.hasPrefix("left down") } }
        first.stop()
        #expect(first.screen.remote == nil)
        try await eventually("let go") { desks[0].events.contains { $0.hasPrefix("left up") } }
        second.start()
        try await eventually("the second") { second.phase == .live }
        #expect("Living Room Mini".onTwoLines == "Living\nRoom Mini" && "iMac".onTwoLines == "iMac")
    }

    @Test func aSlowLinkTurnsLessDataOnUntilThePersonTurnsItOff() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000, animating: true)
        var options = FakeVNC.Options()
        options.link = (delay: 0.002, speed: 400_000)
        let mac = try FakeVNC(desktop: desktop, options: options)
        let computer = Computer(name: "Test", host: "127.0.0.1", username: "test", screenSharingPort: Int(try await mac.start()), usesTunnel: false)
        defer { mac.stop() }
        let (session, store, window) = try visit(computer, password: "test")
        defer { session.stop(); window.isHidden = true }
        session.start()
        try await eventually("turns it on", seconds: 120) { session.usesReducedColour }
        #expect(session.toast?.text.contains("Less data") == true)
        session.usesReducedColour = false
        #expect(store.computers.first?.keepsFullColour == true)
        try await Task.sleep(for: .seconds(5))
        #expect(!session.usesReducedColour)
    }

    @Test func aMacSavedByTheFirstReleaseStillLoads() throws {
        let old = #"{"id":"7B0C4C1E-0000-0000-0000-000000000001","name":"Old","host":"old.local","username":"a","screenSharingPort":5900,"usesTunnel":true,"sshPort":22,"sshSignIn":"password","isPaired":false,"reducedColour":false}"#
        #expect(try JSONDecoder().decode(Computer.self, from: Data(old.utf8)).name == "Old")
    }

    @Test func aFloodOfEventsKeepsOnlyTheNewest() {
        let waiting = Newest()
        #expect(waiting.add(.pointer(x: 0, y: 0)))
        for i in 1...10_000 { #expect(!waiting.add(.pointer(x: i, y: i))) }
        #expect(!waiting.add(.name("Mac")))
        let events = waiting.take()
        #expect(events.count == 2)
        if case .pointer(let x, _) = events[0] { #expect(x == 10_000) } else { Issue.record("no pointer") }
        #expect(waiting.add(.name("Mac")))
    }

    @Test func anUnreachableMacSaysWhy() async throws {
        let (session, _, window) = try visit(Computer(name: "Nowhere", host: "127.0.0.1", screenSharingPort: 1, usesTunnel: false), password: "x")
        defer { session.stop(); window.isHidden = true }
        session.start()
        try await eventually("gives up at once", seconds: 4) { if case .problem(let why) = session.phase { why.contains("Screen Sharing") } else { false } }
    }
}

/// The answer comes back on a background queue, which once crashed the app on every Add.
@MainActor @Suite struct DiscoveryTests {
    @Test func anAnnouncedMacGivesItsAddress() async throws {
        let name = "Farside test \(UUID().uuidString.prefix(8))"
        let listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: name, type: "_rfb._tcp")
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: .global())
        defer { listener.cancel() }
        let host = await Discovery.hostName(of: .init(name: name, hasHelper: false, hasScreenSharing: true))
        #expect(host?.hasSuffix(".local") == true)
    }

    @Test func aMacThatHasGoneGivesNothing() async {
        #expect(await Discovery.hostName(of: .init(name: "Not here \(UUID().uuidString)", hasHelper: false, hasScreenSharing: true)) == nil)
    }
}

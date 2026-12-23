import FakeMac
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

    private func visit(_ computer: Computer, password: String?) throws -> (Session, ComputerStore, UIWindow) {
        let store = ComputerStore(folder: .temporaryDirectory.appending(path: UUID().uuidString))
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

    @Test func theHelperIsPreferredAndScreenSharingIsTheFallback() async throws {
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let port = Int(try await mac.start()), key = PairedKey.make()
        let helper = FastServer(serviceName: nil) { FakeScreen(desktop: desktop) }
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
        try await eventually("shows video") { session.screen.viewport.content.width == 1600 && !session.screen.video.isHidden }
        session.screen.insertText("Zoë")
        try await eventually("text arrives") { desktop.typedText == "Zoë" }
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.screen.video.sampleBufferRenderer.status != .failed)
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

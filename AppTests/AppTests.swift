import FastLink
import Foundation
import RFB
import Testing
import Tunnel
@testable import Farside

private func near(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat = 0.001) -> Bool { abs(a.x - b.x) < d && abs(a.y - b.y) < d }

@MainActor struct PointerChoiceTests {
    @Test func automaticFollowsTheKeyboardAndAChoiceDoesNot() {
        #expect(PointerChoice.automatic.usesTrackpad(keyboard: true, phone: false))
        #expect(!PointerChoice.automatic.usesTrackpad(keyboard: false, phone: false))
        #expect(PointerChoice.automatic.usesTrackpad(keyboard: false, phone: true))
        #expect(!PointerChoice.touch.usesTrackpad(keyboard: true, phone: true))
        #expect(PointerChoice.trackpad.usesTrackpad(keyboard: false, phone: false))
    }
}

struct BlurTests {
    @Test func aMacFollowsTheDefaultUntilItsButtonSaysOtherwise() {
        var mac = Computer()
        mac.toggleBlur(byDefault: false)
        #expect(mac.blursPicture == true)
        mac.toggleBlur(byDefault: false)
        #expect(mac.blursPicture == nil)
        mac.toggleBlur(byDefault: true)              // shown, although the others are blurred
        #expect(mac.blursPicture == false)
        mac.toggleBlur(byDefault: true)
        #expect(mac.blursPicture == nil)
    }
}

struct ViewportTests {
    private func make() -> Viewport { var v = Viewport(); v.content = CGSize(width: 3000, height: 2000); v.bounds = CGSize(width: 1200, height: 900); return v }

    @Test func fitsAndMapsPointsBothWays() {
        let v = make()
        #expect(v.rect == CGRect(x: 0, y: 50, width: 1200, height: 800))
        #expect(near(v.unit(at: CGPoint(x: 600, y: 450)), CGPoint(x: 0.5, y: 0.5)))
        #expect(v.unit(at: CGPoint(x: -50, y: 0)) == .zero)             // outside counts as the edge
        #expect(near(v.point(for: CGPoint(x: 1, y: 1)), CGPoint(x: 1200, y: 850)))
    }

    @Test func zoomKeepsThePointUnderTheFingers() {
        var v = make()
        let finger = CGPoint(x: 700, y: 500), before = v.unit(at: finger)
        v.zoom(by: 3, around: finger)
        #expect(near(v.unit(at: finger), before))
        v.pan(by: CGPoint(x: 10_000, y: 10_000))                        // cannot be pushed off the edge
        #expect(near(v.rect.origin, .zero))
        v.zoom(by: 0.01, around: finger)
        #expect(v.rect == make().rect)
    }

    @Test func thePointerStaysVisibleAboveTheKeyboard() {
        var v = make()
        v.bottomInset = 400
        let target = CGPoint(x: 0.5, y: 0.95)
        #expect(v.point(for: target).y > 500)
        v.reveal(target)
        #expect(v.point(for: target).y <= 500)
        v.bottomInset = 0
        #expect(v.rect == make().rect)                                  // and everything goes back afterwards
    }
}

@MainActor struct ScreenSharingInputTests {
    private final class Log { var keys: [String] = [], pointer: [String] = [] }
    private func make() -> (ScreenSharingRemote, Log) {
        let log = Log()
        return (ScreenSharingRemote(size: { CGSize(width: 1000, height: 500) }, pointer: { log.pointer.append("\($0),\($1),\($2.rawValue)") },
                                    key: { log.keys.append(String($0, radix: 16) + ($1 ? "+" : "-")) }), log)
    }

    @Test func shortcutsSendThePlainKeyWithModifiersAroundIt() {
        let (r, log) = make()
        r.key(KeyPress(hid: 0x06, characters: "ç", plain: "c", modifiers: .command), down: true, isRepeat: false)
        r.key(KeyPress(hid: 0x06), down: false, isRepeat: false)
        #expect(log.keys == ["ffe9+", "63+", "63-", "ffe9-"])
    }

    @Test func aHeldModifierIsNotSentTwice() {
        let (r, log) = make()
        r.key(KeyPress(hid: 0xE3, modifiers: .command), down: true, isRepeat: false)
        r.key(KeyPress(hid: 0x06, characters: "c", plain: "c", modifiers: .command), down: true, isRepeat: false)
        r.key(KeyPress(hid: 0x06, characters: "C"), down: false, isRepeat: false)
        r.key(KeyPress(hid: 0xE3), down: false, isRepeat: false)
        #expect(log.keys == ["ffe9+", "63+", "63-", "ffe9-"])
    }

    @Test func typingClicksScrollingAndRelease() {
        let (r, log) = make()
        r.type("Aé\n", modifiers: [])
        #expect(log.keys == ["ffe1+", "41+", "41-", "ffe1-", "e9+", "e9-", "ff0d+", "ff0d-"])
        r.button(.right, down: true, clicks: 1, at: CGPoint(x: 1, y: 1))
        #expect(log.pointer == ["999,499,0", "999,499,4"])
        r.releaseAll()
        #expect(log.pointer.last == "999,499,0")
        log.pointer = []
        r.scroll(dx: 0, dy: -40, at: .zero)
        #expect(log.pointer == Array(repeating: ["0,0,16", "0,0,0"], count: 4).flatMap { $0 })
    }
}

struct GlideTests {
    @Test func aFlickSlowsDownAndStops() {
        #expect(Glide(CGPoint(x: 0, y: 60)) == nil)
        for rate in [30.0, 60] {                          // the distance must not depend on the frame rate
            var glide = Glide(CGPoint(x: 0, y: -2000))!, distance = 0.0, time = 0.0, last = CGFloat.infinity
            while let d = glide.step(1 / rate) { #expect(abs(d.y) < last); last = abs(d.y); distance += d.y; time += 1 / rate }
            #expect((-1060 ... -960).contains(distance) && (1.5...3).contains(time), "\(distance) in \(time) s")
        }
    }
}

@MainActor struct ScrollScaleTests {
    @Test func threeFingerSwipesAndTrackpadPinchesBecomeMacShortcuts() {
        let view = ScreenView(frame: CGRect(x: 0, y: 0, width: 1000, height: 625)), spy = Spy()
        view.remote = spy
        view.swiped(.left)
        view.swiped(.up)
        #expect(spy.keys.map(\.hid) == [0x4F, 0x4F, 0x52, 0x52] && spy.keys.allSatisfy { $0.modifiers == .control })
        view.magnify(by: 1.1)
        #expect(spy.typed.isEmpty)
        view.magnify(by: 1.35)          // 1.485 in all: two steps
        view.magnify(by: 0.6)
        #expect(spy.typed == ["=", "=", "-", "-"])
    }

    @Test func aPencilSqueezeIsARightClick() {
        let view = ScreenView(frame: CGRect(x: 0, y: 0, width: 1000, height: 625)), spy = Spy()
        view.remote = spy
        view.squeezed(at: nil)
        #expect(spy.buttons == ["right down", "right up"])
        view.isViewOnly = true
        view.squeezed(at: nil)
        #expect(spy.buttons.count == 2)
    }

    @Test func aGameControllerPressesKeysOnceAndLetsGoOfThem() {
        let view = ScreenView(frame: CGRect(x: 0, y: 0, width: 1000, height: 625)), spy = Spy()
        view.remote = spy
        let pad = PadControl(screen: view)
        let forward = PadControl.State(move: CGVector(dx: 0, dy: 1), buttons: [.a])
        pad.apply(forward, over: 0.016)
        pad.apply(forward, over: 0.016)                                  // still held: nothing new
        pad.apply(PadControl.State(move: CGVector(dx: 0.2, dy: 0.3)), over: 0.016)     // a loose stick presses nothing
        #expect(spy.keys.map(\.hid).sorted() == [0x1A, 0x1A, 0x2C, 0x2C])
    }

    @Test func theListOfMacsGoesToShortcutsAndComesBack() async throws {
        let before = MacEntity.all
        defer { MacEntity.all = before }
        let mac = MacEntity(id: UUID(), name: "Studio")
        MacEntity.all = [mac]
        #expect(try await MacQuery().entities(for: [mac.id]).map(\.name) == ["Studio"])
        _ = try await ConnectMacIntent(mac).perform()
        #expect(Demand.shared.wanted == .connect(mac.id))
        Demand.shared.wanted = nil
    }

    @Test func aRenamedFolderKeepsItsNameToTheSystem() {
        var names = Names()
        let folder = names.id("a"), inside = names.id("a/b"), other = names.id("ab")
        #expect(names.id("a") == folder)
        names.move("a", to: "c")
        #expect(names.path(folder) == "c" && names.path(inside) == "c/b" && names.path(other) == "ab")
        names.forget(folder)
        #expect(names.path(inside) == nil && names.path(other) == "ab")
    }

    @Test func whatFilesNeedsIsKeptWhereTheExtensionCanReadIt() throws {
        let id = UUID().uuidString
        defer { try? FilesMac.write(nil, id) }
        let identity = try JSONDecoder().decode(HostIdentity.self, from: Data(#"{"publicKey":"ssh-ed25519 AAAA"}"#.utf8))
        let mac = FilesMac(host: "studio.local", port: 22, username: "sam", password: "test-only", identity: identity)
        try FilesMac.write(mac, id)
        #expect(try FilesMac.read(id) == mac)
        var computer = Computer()
        computer.showsInFiles = true
        #expect(try FilesShare.details(of: computer) == nil)         // never to a Mac not yet trusted
    }

    @Test func aJumpHostIsReadAsNameAddressAndPort() {
        func read(_ text: String) -> [String]? {
            var mac = Computer(); mac.username = "sam"; mac.jumpHost = text
            return mac.jump.map { [$0.username, $0.host, String($0.port)] }
        }
        #expect(read("gate.example.com") == ["sam", "gate.example.com", "22"])
        #expect(read("pi@10.0.0.2:2222") == ["pi", "10.0.0.2", "2222"])
        #expect(read("[fe80::1]:22") == ["sam", "fe80::1", "22"])
        #expect(read("fe80::1") == ["sam", "fe80::1", "22"])
        #expect(read("gate:no") == nil && read("") == nil)
    }

    private final class Spy: Remote {
        var total = CGPoint.zero
        var keys: [KeyPress] = [], typed: [String] = []
        func move(to p: CGPoint) {}
        var buttons: [String] = []
        func button(_ button: PointerButton, down: Bool, clicks: Int, at p: CGPoint) { buttons.append("\(button) \(down ? "down" : "up")") }
        func scroll(dx: CGFloat, dy: CGFloat, at p: CGPoint) { total.x += dx; total.y += dy }
        func key(_ key: KeyPress, down: Bool, isRepeat: Bool) { keys.append(key) }
        func type(_ text: String, modifiers: KeyModifiers) { typed.append(text) }
        func releaseAll() {}
    }

    @Test func aGlideMovesTheMacsPageAsFarAsTheFingerWould() async throws {
        let view = ScreenView(frame: CGRect(x: 0, y: 0, width: 1000, height: 625)), spy = Spy()
        view.remote = spy
        view.layoutIfNeeded()
        view.showContent(CGSize(width: 3200, height: 2000), isVideo: false)
        view.pixelsPerPoint = 2                           // looks like 1600 points across, on a view of 1000
        view.glide(CGPoint(x: 0, y: 500))
        let end = Date.now + 6
        while view.isGliding { try #require(Date.now < end); try await Task.sleep(for: .milliseconds(20)) }
        #expect((330...440).contains(spy.total.y), "\(spy.total.y)")            // about 242 points of glide, times 1.6
        view.glide(CGPoint(x: 0, y: 5000))
        view.releaseEverything()
        #expect(!view.isGliding)
    }
}

@MainActor struct FastInputTests {
    @Test func smallScrollsAddUpAndNothingStaysHeld() {
        var sent: [InputEvent] = []
        let r = FastRemote { sent.append($0) }
        for _ in 0..<4 { r.scroll(dx: 0, dy: 0.5, at: .zero) }
        #expect(sent == Array(repeating: .scroll(dx: 0, dy: 1, at: ScreenPoint(x: 0, y: 0)), count: 2))
        sent = []
        r.key(KeyPress(hid: 0x04), down: true, isRepeat: false)
        r.releaseAll()
        #expect(sent.last == .key(code: 0, down: false, modifiers: [], isRepeat: false))
    }

    @Test func longTextIsSplitBetweenCharacters() {
        let text = String(repeating: "👩‍👩‍👧é", count: 500)
        let pieces = text.pieces(ofUTF8: 2000)
        #expect(pieces.joined() == text && pieces.allSatisfy { $0.utf8.count <= 2000 })
    }
}

@MainActor struct StoreTests {
    @Test func computersAreKeptAndAnUnreadableListIsNotOverwritten() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ComputerStore(folder: folder)
        var mac = Computer(name: "Studio", host: "studio.local")
        try store.save(mac)
        mac.name = "Desk"
        try store.save(mac)
        #expect(ComputerStore(folder: folder).computers == [mac])

        try Data("nonsense".utf8).write(to: folder.appending(path: "computers.json"))
        #expect(ComputerStore(folder: folder).computers.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix("computers-unreadable") })
    }

    @Test func secretsComeBackAndGo() throws {
        let id = UUID()
        try Secrets.setPassword("test-pä55", id)
        #expect(try Secrets.password(id) == "test-pä55")
        try Secrets.setPassword(nil, id)
        #expect(try Secrets.password(id) == nil)
        #expect(try Secrets.sshKeys().map(\.publicLine) == Secrets.sshKeys().map(\.publicLine))
    }
}

struct PaceTests {
    @Test func onlyALongBusyRunCountsAsSlow() {
        var pace = Pace()
        func seconds(_ n: Int, _ updates: Int, _ busy: Double) -> [Bool] { (0..<n).map { _ in pace.add(updates: updates, busy: busy, seconds: 1) } }
        #expect(!seconds(60, 0, 0).contains(true))              // a still screen
        #expect(!seconds(60, 30, 0.9).contains(true))           // busy, but quick enough
        #expect(seconds(5, 3, 0.95) == [false, false, true, false, false])      // said once
    }
}

@Test func ownShortcutIsKeptAndSendsItsKey() {
    let made = OwnShortcut(title: "Rename", key: "Return", modifiers: 0)
    let back = OwnShortcut.load(OwnShortcut.save([made, OwnShortcut(key: "K")]))
    #expect(back.first == made)
    #expect(back.last?.name == "⌘K")
    #expect(back.last?.shortcut.hid == 0x0E)
    #expect(back.last?.shortcut.character == "k")
    #expect(OwnShortcut.load("nonsense").isEmpty)
}

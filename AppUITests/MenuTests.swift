import FakeMac
import FastLink
import os
import XCTest

/// Drives the app against a pretend Mac that runs inside the test. Nothing outside the device is touched.
@MainActor final class MenuTests: XCTestCase {
    func testMenusStayPutAndTheWindowsGridOpensAnApp() async throws {
        continueAfterFailure = false
        let desktop = FakeDesktop(width: 1600, height: 1000), mac = try FakeVNC(desktop: desktop)
        let vncPort = Int(try await mac.start())
        let key = PairedKey.make(), launched = OSAllocatedUnfairLock<[String]>(initialState: [])
        let helperPort: UInt16 = 47_970
        let helper = FastServer(port: helperPort, serviceName: nil) {
            let screen = FakeScreen(desktop: desktop)
            screen.apps = RunningApps(current: 1, all: [.init(id: 1, name: "Notes"), .init(id: 2, name: "Safari"), .init(id: 3, name: "Terminal")])
            screen.pictures = [1: FakeScreen.samplePicture(red: 0.9, green: 0.8, blue: 0.3)]
            screen.menus = FakeScreen.sampleMenus
            screen.installed = [MacApplication(id: "com.example.Calculator", name: "Calculator")]
            screen.onLaunch = { id in launched.withLock { $0.append(id) } }
            return screen
        }
        helper.start(keys: [key])
        defer { mac.stop(); helper.stop() }

        struct Fake: Encodable { var vncPort: Int, helperPort: UInt16, key: PairedKey }
        let app = XCUIApplication()
        app.launchEnvironment = ["CLACKS_FAKE": String(decoding: try JSONEncoder().encode(Fake(vncPort: vncPort, helperPort: helperPort, key: key)), as: UTF8.self),
                                 "CLACKS_OPEN": "Test Mac"]
        // The person's own choices must not decide what the test sees. These are not saved.
        app.launchArguments = ["-needsUnlock", "NO", "-barTucked", "NO", "-barHidden", "", "-barEdge", "bottom", "-barOrder", "keys,screen,menus,windows"]
        XCUIDevice.shared.orientation = .landscapeLeft              // short enough that the Apps menu scrolls
        app.launch()

        XCTAssert(app.buttons["Apps"].waitForExistence(timeout: 30), "the control bar never appeared")
        XCTAssert(app.buttons["Windows"].waitForExistence(timeout: 30), "the pretend helper did not list its apps")
        XCTAssertLessThan(app.buttons["Keys"].frame.minX, app.buttons["Windows"].frame.minX, "the bar did not follow the saved order")

        // Nothing the bar shows changes while the Mac is left alone, so it must not be built again.
        let builds = app.staticTexts["barBuilds"]
        try await Task.sleep(for: .seconds(4))
        let before = builds.label
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(builds.label, before, "the control bar was rebuilt while idle")

        app.buttons["Apps"].tap()
        let top = app.buttons["Notes"], late = app.buttons["Mission Control"]     // rows out of sight are not listed at all
        XCTAssert(top.waitForExistence(timeout: 5))
        let start = top.frame
        // A quick swipe lets go on a row and chooses it. A slower drag only scrolls.
        // A row near the top: on a shorter screen the lower ones start out of sight.
        let grab = app.buttons["Show only this app's window"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.05, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: -300)), withVelocity: .slow, thenHoldForDuration: 0.3)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(top.exists && top.isHittable && top.frame == start, "the Apps menu did not scroll")
        XCTAssert(late.exists)
        let scrolled = late.frame
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(late.frame, scrolled, "the Apps menu moved by itself")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()

        app.buttons["Screen size"].tap()
        let own = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "The Mac's own size")).firstMatch
        XCTAssert(own.waitForExistence(timeout: 5))
        let ownFrame = own.frame
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(own.frame, ownFrame, "the Screen size menu moved by itself")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()

        app.buttons["Windows"].tap()
        let search = app.textFields["Search apps on the Mac"]
        XCTAssert(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("calc")
        // The list moves up as the keyboard arrives; a tap before it settles misses.
        try await Task.sleep(for: .seconds(1))
        app.buttons["Calculator"].tap()
        for _ in 0..<50 where launched.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(launched.withLock { $0 }, ["com.example.Calculator"])
    }
}

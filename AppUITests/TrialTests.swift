import XCTest

/// The 1.1 trial against a real Mac that the device has already paired. Skipped unless the Mac is named:
///     TEST_RUNNER_TRIAL_MAC="My Mac" xcodebuild ... -only-testing:FarsideUITests/TrialTests test
/// It opens Calculator on that Mac and quits it again, records a few seconds, and changes nothing else.
@MainActor final class TrialTests: XCTestCase {
    private var mac = ""

    override func setUp() async throws {
        guard let name = ProcessInfo.processInfo.environment["TRIAL_MAC"], !name.isEmpty else { throw XCTSkip("no Mac named for the trial") }
        mac = name
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = [], connect: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        if connect { app.launchEnvironment = ["CLACKS_OPEN": mac] }
        app.launchArguments = ["-needsUnlock", "NO", "-barTucked", "NO", "-barHidden", ""] + arguments
        app.launch()
        if connect {
            XCTAssert(app.descendants(matching: .any)["Connected through the Mac helper, encrypted"].waitForExistence(timeout: 30), "not connected through the helper")
        }
        return app
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func dismiss(_ app: XCUIApplication) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap() }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    func testAppsMenuStaysWhereScrolled() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        app.buttons["Apps"].tap()
        let grab = app.buttons["Spotlight"]
        if !grab.waitForExistence(timeout: 3) { app.swipeUp(velocity: .slow) }
        XCTAssert(grab.waitForExistence(timeout: 5))
        let from = grab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .slow, thenHoldForDuration: 0.3)
        try await pause(1)
        let row = app.buttons["Mission Control"]
        XCTAssert(row.exists)
        let before = row.frame
        keep("apps menu scrolled")
        try await pause(8)
        XCTAssertEqual(row.frame, before, "the Apps menu moved by itself")
        keep("apps menu 8 seconds later")
    }

    func testOpenAnAppBySearchAndQuitItFromTheMacMenus() async throws {
        let app = launch()
        XCTAssert(app.buttons["Windows"].waitForExistence(timeout: 20))
        app.buttons["Windows"].tap()
        let search = app.textFields["Search apps on the Mac"]
        XCTAssert(search.waitForExistence(timeout: 10), "no search field")
        try await pause(3)
        keep("window pictures")
        search.tap()
        search.typeText("calculator")
        app.buttons["Calculator"].firstMatch.tap()
        try await pause(5)
        keep("calculator opened")
        let menus = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "menus")).firstMatch
        XCTAssert(menus.waitForExistence(timeout: 10), "no Menus button")
        menus.tap()
        let own = app.buttons["Calculator"].firstMatch
        XCTAssert(own.waitForExistence(timeout: 10), "Calculator's menus are not listed")
        keep("mac menus")
        own.tap()
        let quit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Quit Calculator")).firstMatch
        XCTAssert(quit.waitForExistence(timeout: 10), "the Calculator menu did not arrive")
        keep("calculator menu")
        quit.tap()
        try await pause(4)
        keep("after quit")
    }

    func testRecordingIsSaved() async throws {
        let app = launch()
        let record = app.buttons["Record"]
        XCTAssert(record.waitForExistence(timeout: 20))
        record.tap()
        let stop = app.buttons["Stop recording"]
        XCTAssert(stop.waitForExistence(timeout: 5))
        try await pause(5)
        stop.tap()
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Recording saved")).firstMatch.waitForExistence(timeout: 15), "no saved message")
        keep("recording saved")
    }

    func testConnectionFiguresArrive() async throws {
        let app = launch()
        let hide = app.buttons["Hide connection stats"], wasShown = hide.waitForExistence(timeout: 3)
        if !wasShown {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", mac)).firstMatch.tap()
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Connection stats")).firstMatch.tap()
        }
        XCTAssert(hide.waitForExistence(timeout: 5))
        try await pause(8)
        keep("connection figures")
        for name in ["Reply time", "Delay from capture"] {
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssert(row.exists, "no \(name)")
            XCTAssertFalse(row.label.contains("Not known"), "\(name) is not known")
        }
        if !wasShown { hide.tap() }
    }

    func testPointerFollowsTheSetting() {
        var app = launch(["-usesTrackpad", "<true/>"])
        XCTAssert(app.buttons["Trackpad"].waitForExistence(timeout: 10))
        app.terminate()
        app = launch(["-usesTrackpad", "<false/>"])
        XCTAssert(app.buttons["Touch"].waitForExistence(timeout: 10))
    }

    func testBlurHidesThePicture() {
        let app = launch(connect: false)
        let blur = app.buttons["Blur the picture of \(mac)"], show = app.buttons["Show the picture of \(mac)"]
        XCTAssert(blur.waitForExistence(timeout: 10) || show.exists, "no eye on the Mac's picture")
        let wasBlurred = show.exists
        (wasBlurred ? show : blur).tap()
        XCTAssert((wasBlurred ? blur : show).waitForExistence(timeout: 5))
        keep(wasBlurred ? "picture shown" : "picture blurred")
        (wasBlurred ? blur : show).tap()
        XCTAssert((wasBlurred ? show : blur).waitForExistence(timeout: 5))
    }
}

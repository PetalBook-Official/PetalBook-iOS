import XCTest

/// One set of navigation at every width: the system's bar in a narrow window, the web's sidebar in a wide one.
@MainActor final class ShellUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()
    }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    private func shot(_ name: String) {
        // Of the screen: a picture of the app alone leaves out what is around a small window.
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func entry(_ name: String) -> XCUIElement { app.tabBars.buttons[name] }
    private var hasBar: Bool { entry("Home").exists && entry("Home").isHittable }
    private var body: XCUIElement { app.webViews.textViews["Body"] }

    private func waitForBar(_ shown: Bool, _ why: String) {
        for _ in 0..<20 where hasBar != shown { usleep(250_000) }
        XCTAssertEqual(hasBar, shown, why)
    }

    private func onlyInANarrowWindow() throws {
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 768)
    }

    /// The body's first line: its middle can be far under the screen.
    private func write() {
        body.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 150, dy: 14)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "no keyboard")
    }

    private func closeWhatIsOver() {
        let close = app.webViews.buttons.matching(NSPredicate(format: "label IN {'Close', 'Cancel', 'Back'}")).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "no way out")
        close.tap()
    }

    func testEveryEntryAndTheWayBackToThePage() throws {
        try onlyInANarrowWindow()
        let page = app.signIn()
        waitForBar(true, "no bar at home")
        shot("home")
        page.tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        XCTAssertTrue(hasBar)
        XCTAssertTrue(entry("Home").isSelected)
        shot("page")

        entry("Notifications").tap()
        XCTAssertTrue(app.webViews.staticTexts["Notifications"].waitForExistence(timeout: 30))
        XCTAssertTrue(entry("Notifications").isSelected)
        shot("notifications")

        entry("Me").tap()
        let settings = app.webViews.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        XCTAssertTrue(entry("Me").isSelected, "the bar went back while the page opened")
        shot("me")
        settings.tap()
        waitForBar(false, "the bar is over the settings")
        shot("settings")
        app.webViews.buttons["Close settings"].tap()
        waitForBar(true, "no bar after the settings")
        XCTAssertTrue(entry("Me").isSelected, "the bar and the page do not agree")
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "closing the settings left Me")

        entry("Home").tap()
        XCTAssertTrue(body.waitForExistence(timeout: 30), "Home lost its page")
        entry("Home").tap()
        XCTAssertTrue(page.waitForExistence(timeout: 30), "a second press does not go to the first page")

        // What opens over the page takes the bar's room, and is no place to be at.
        for name in ["Search", "New"] {
            entry(name).tap()
            waitForBar(false, "the bar is over \(name)")
            shot(name.lowercased())
            closeWhatIsOver()
            waitForBar(true, "no bar after \(name)")
            XCTAssertTrue(entry("Home").isSelected)
        }
    }

    func testTheBarGivesWayToTheKeyboard() throws {
        try onlyInANarrowWindow()
        app.signIn().tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        waitForBar(true, "no bar on a page")
        // Above the bar, which covers the first line on a phone.
        app.swipeUp(velocity: .slow)
        write()
        waitForBar(false, "the bar is over the keyboard")
        shot("keyboard")
        app.webViews.buttons["Hide keyboard"].tap()
        waitForBar(true, "no bar after the keyboard")
    }

    /// The window turned, then made narrow by its corner, while a page is open.
    func testAWindowOfAnotherWidthKeepsThePage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.signIn().tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        let tag = "w\(Int.random(in: 10000...99999))"
        write()
        app.typeText("\n\(tag)")
        let typed = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", tag)).firstMatch
        XCTAssertTrue(typed.waitForExistence(timeout: 10))
        XCTAssertFalse(hasBar)
        shot("ipad-landscape-keyboard")
        app.webViews.buttons["Hide keyboard"].tap()
        sleep(2)
        XCTAssertFalse(hasBar, "two sets of navigation in a wide window")
        shot("ipad-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot("ipad-portrait")
        XCTAssertTrue(typed.exists, "turning lost the text")
        XCTAssertEqual(hasBar, app.windows.firstMatch.frame.width < 768)

        let window = app.windows.firstMatch
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -6, dy: -6))
        corner.press(forDuration: 0.3, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8)))
        sleep(3)
        shot("ipad-narrow")
        try XCTSkipIf(window.frame.width >= 768, "the window did not become narrow: is Windowed Apps on?")
        waitForBar(true, "no bar in a narrow window")
        XCTAssertTrue(typed.exists, "a narrow window lost the text")
    }

    /// Pictures of the look in Chinese; the appearance and the text size are the device's.
    func testLookInChinese() throws {
        try onlyInANarrowWindow()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let page = app.signIn()
        XCTAssertTrue(entry("首页").waitForExistence(timeout: 10))
        shot("zh-home")
        page.tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        sleep(2)
        shot("zh-page")
        for name in ["通知", "我的"] {
            entry(name).tap()
            sleep(3)
            shot("zh-\(name)")
        }
    }
}

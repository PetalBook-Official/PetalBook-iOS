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

    private func entry(_ name: String) -> XCUIElement { app.systemBar.buttons[name] }
    private var hasBar: Bool { entry("Home").exists && entry("Home").isHittable }
    /// As on a closed iPhone Duo. There the bar stays beside a document and the settings; at the bottom it makes room for them.
    private var isBarAtSide: Bool { entry("Home").frame.midX == entry("Me").frame.midX }
    private var body: XCUIElement { app.webViews.textViews["Body"] }

    private func waitForBar(_ shown: Bool, _ why: String) {
        for _ in 0..<20 where hasBar != shown { usleep(250_000) }
        XCTAssertEqual(hasBar, shown, why)
    }

    private func onlyInANarrowWindow() throws {
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 768)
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
        let side = isBarAtSide
        shot("home")
        page.tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        waitForBar(side, "the bar of a document")
        shot("page")
        app.webViews.buttons["Back"].firstMatch.tap()
        waitForBar(true, "no bar after the document")
        XCTAssertTrue(entry("Home").isSelected)

        entry("Activity").tap()
        XCTAssertTrue(app.webViews.staticTexts["Activity"].waitForExistence(timeout: 30))
        XCTAssertTrue(entry("Activity").isSelected)
        shot("notifications")

        entry("Me").tap()
        let settings = app.webViews.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        XCTAssertTrue(entry("Me").isSelected, "the bar went back while the page opened")
        shot("me")
        settings.tap()
        waitForBar(side, "the bar beside or over the settings")
        shot("settings")
        app.webViews.buttons.matching(NSPredicate(format: "label IN {'Close settings', 'Back'}")).firstMatch.tap()
        waitForBar(true, "no bar after the settings")
        XCTAssertTrue(entry("Me").isSelected, "the bar and the page do not agree")
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "closing the settings left Me")

        entry("Home").tap()
        XCTAssertTrue(page.waitForExistence(timeout: 30), "Home does not go home")

        // What opens over the page takes the bar's room, and is no place to be at.
        entry("Search").tap()
        waitForBar(false, "the bar is over the search")
        shot("search")
        closeWhatIsOver()
        waitForBar(true, "no bar after the search")
        XCTAssertTrue(entry("Home").isSelected)
    }

    /// In an app that has just started: nothing in the page was pressed for the note, and its keyboard comes all the same.
    func testNewOffersItsChoicesInTheSystemsMenu() throws {
        try onlyInANarrowWindow()
        _ = app.signIn()
        waitForBar(true, "no bar at home")
        let note = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quick note'")).firstMatch
        // Asked first: the bar at the side is hidden from the test while the menu is open.
        let frames = ["Home", "Search", "New", "Activity", "Me"].map { entry($0).frame }
        entry("New").tap()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "no menu")
        for frame in frames { XCTAssertFalse(frame.intersects(note.frame), "the menu is over the bar: \(frame)") }
        shot("new")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(note.waitForNonExistence(timeout: 5))
        XCTAssertTrue(entry("Home").isSelected, "New is no place to be at")

        entry("New").tap()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "no menu the second time")
        note.tap()
        app.waitForKeyboard(5, "the note has no keyboard")
        shot("note")
        closeWhatIsOver()
        waitForBar(true, "no bar after the note")
        XCTAssertTrue(entry("Home").isSelected)
    }

    /// A closed iPhone Duo, the only phone whose window is this wide for its height.
    func testTheBarOfAClosedDuo() throws {
        let window = app.windows.firstMatch.frame
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone && window.width < 768 && window.width / window.height > 0.6)
        app.signIn().tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        waitForBar(true, "no entries on a page")
        let frames = ["Home", "Search", "New", "Activity", "Me"].map { entry($0).frame }
        for frame in frames {
            XCTAssertTrue(frame.width >= 44 && frame.height >= 44, "too small to press: \(frame)")
            XCTAssertTrue(frame.minX >= body.frame.maxX, "over the text: \(frame)")
            XCTAssertTrue(frame.maxX <= window.maxX && frame.maxY <= window.maxY, "off the strip: \(frame)")
        }
        // What the camera and the clock take of the strip.
        XCTAssertTrue(frames[0].minY >= 174, "under the camera or the clock: \(frames[0])")
        XCTAssertEqual(frames.map(\.minY), frames.map(\.minY).sorted())
        XCTAssertEqual(Set(frames.map { $0.minX.rounded() }).count, 1, "not one above the other")
        shot("duo-bar")
        entry("Activity").tap()
        XCTAssertTrue(app.webViews.staticTexts["Activity"].waitForExistence(timeout: 30))
        XCTAssertTrue(entry("Activity").isSelected)
    }

    func testTheBarGivesWayToTheKeyboard() throws {
        try onlyInANarrowWindow()
        _ = app.signIn()
        waitForBar(true, "no bar at home")
        app.webViews.textViews["Quick note text"].tap()
        app.waitForKeyboard()
        waitForBar(false, "the bar is over the keyboard")
        shot("keyboard")
        app.webViews.staticTexts["Continue writing"].tap()
        waitForBar(true, "no bar after the keyboard")
    }

    /// A sheet goes above the keyboard, and what is behind it stays where it is: at the top of Home, and with Home scrolled.
    func testThePageBehindASheetStaysAsTheKeyboardComes() throws {
        try onlyInANarrowWindow()
        _ = app.signIn()
        waitForBar(true, "no bar at home")
        let web = app.webViews
        // By its name alone: a button that opens a menu is no button to XCTest.
        let capsule = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Switch '")).firstMatch
        let field = web.textFields["Space name"]
        for place in ["top", "scrolled"] {
            if place == "scrolled" { app.swipeUp(velocity: .slow) }
            sleep(1)
            XCTAssertTrue(capsule.waitForExistence(timeout: 5), "no capsule")
            capsule.tap()
            let new = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'New space'")).firstMatch
            XCTAssertTrue(new.waitForExistence(timeout: 5), "no menu")
            // The menu still opens: a tap now goes to the space that is there by then.
            sleep(1)
            new.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5), "no sheet")
            sleep(1)
            shot("sheet-\(place)")
            // A page behind a dialog is hidden from the test: the pictures are compared, above the sheet.
            let before = strip()
            field.tap()
            app.waitForKeyboard()
            sleep(1)
            shot("sheet-\(place)-keyboard")
            XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY, "the field is under the keyboard")
            XCTAssertEqual(strip(), before, "\(place): the page behind moved")
            web.buttons["Cancel"].firstMatch.tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
            sleep(1)
        }
    }

    /// The pixels of the page's first row, below the clock.
    private func strip() -> Data? {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return nil }
        let row = CGRect(x: 0, y: image.height * 8 / 100, width: image.width, height: image.height * 6 / 100)
        return image.cropping(to: row).flatMap { UIImage(cgImage: $0).pngData() }
    }

    /// The window turned, then made narrow by its corner, while a page is open.
    func testAWindowOfAnotherWidthKeepsThePage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.signIn().tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        let tag = "w\(Int.random(in: 10000...99999))"
        app.tapFirstLine()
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

    /// The color behind the clock is the app's to draw: it follows the page when the look changes under a running app.
    func testTheStripFollowsTheLook() throws {
        let device = XCUIDevice.shared
        // Not `defer`: a failed assertion ends the test without it.
        let own: XCUIDevice.Appearance = UITraitCollection.current.userInterfaceStyle == .dark ? .dark : .light
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = own }
        device.appearance = .light
        app.launch()
        _ = app.signIn()
        let window = app.windows.firstMatch.frame
        try XCTSkipIf(window.minY > 0 || window.width < app.frame.width, "the app does not fill the screen")
        for (look, isDark) in [(XCUIDevice.Appearance.dark, true), (.light, false)] {
            device.appearance = look
            sleep(3)
            shot(isDark ? "strip-dark" : "strip-light")
            XCTAssertEqual(brightness(x: window.midX, y: 3) < 0.5, isDark, "the strip kept the look before")
            XCTAssertEqual(brightness(x: window.midX, y: app.webViews.firstMatch.frame.minY + 8) < 0.5, isDark, "the page did not change")
        }
    }

    /// 0 for black to 1 for white, at a point of the screen.
    private func brightness(x: CGFloat, y: CGFloat) -> CGFloat {
        let image = XCUIScreen.main.screenshot().image
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        UIGraphicsPushContext(context)
        context.translateBy(x: 0, y: 1)
        context.scaleBy(x: 1, y: -1)
        image.draw(at: CGPoint(x: -x, y: -y))
        UIGraphicsPopContext()
        return CGFloat(context.data!.load(as: UInt8.self)) / 255
    }

    /// Pictures of the look in Chinese; the appearance and the text size are the device's.
    func testLookInChinese() throws {
        try onlyInANarrowWindow()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-language", "zh-CN"]
        app.launch()
        let page = app.signIn()
        // Asked anew each time: until the bar is there, it is not known which of the two kinds it is.
        for _ in 0..<40 where !entry("首页").exists { usleep(250_000) }
        XCTAssertTrue(entry("首页").exists)
        shot("zh-home")
        page.tap()
        app.useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 60))
        sleep(2)
        shot("zh-page")
        // The page is in the account's language; the bar's is fixed by the launch argument here.
        app.webViews.buttons.matching(NSPredicate(format: "label IN {'Back', '返回'}")).firstMatch.tap()
        for _ in 0..<40 where !entry("通知").exists { usleep(250_000) }
        for name in ["通知", "我的"] {
            entry(name).tap()
            sleep(3)
            shot("zh-\(name)")
        }
    }
}

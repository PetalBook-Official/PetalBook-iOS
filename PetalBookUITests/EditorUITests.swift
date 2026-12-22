import XCTest

/// Drives the web editor in the app, on a simulator or a real device. Needs Core's sample data (`npm run dev:mock:accounts`).
@MainActor final class EditorUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Marks what this run writes: the sample page keeps the text of earlier runs.
    private let tag = "t\(Int.random(in: 10_000...99_999))"

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()
        // The first launch on a device asks for the local network.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN {'Allow', '允许', '好'}")).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap() }
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Another device wrote on the sample page since: the web's question covers the editor.
    private func useTheServersDraft() {
        let other = app.webViews.buttons["Use the draft on the server"]
        if other.waitForExistence(timeout: 3) { other.tap() }
    }

    /// Signs in and leaves the tour if they are in the way, then opens the sample page.
    private func openPage() {
        let web = app.webViews
        let name = web.textFields["Email or username"]
        let page = web.links.containing(NSPredicate(format: "label CONTAINS '搬家准备'")).firstMatch
        let skip = web.buttons["Skip"]
        let deadline = Date.now.addingTimeInterval(45)
        while Date.now < deadline {
            if skip.exists {
                skip.tap()
            } else if name.exists {
                name.tap()
                name.typeText("admin\n")
                let password = web.secureTextFields.firstMatch
                XCTAssertTrue(password.waitForExistence(timeout: 10))
                password.tap()
                password.typeText("petalbook-admin\n")
                _ = password.waitForNonExistence(timeout: 10)
            } else if page.exists {
                // The tour may still be about to open over the page.
                if !skip.waitForExistence(timeout: 2) { return page.tap() }
            } else {
                sleep(1)
            }
        }
        XCTFail("the sample page did not appear")
    }

    private var body: XCUIElement { app.webViews.textViews["Body"] }
    private var keyboard: XCUIElement { app.keyboards.firstMatch }
    private var bar: XCUIElement { app.webViews.buttons["Insert"] }

    /// The runs of text in the body. A text is there more than once in the tree, at the same place; it is taken once.
    private var bodyRuns: [(text: String, frame: CGRect)] {
        var runs: [(text: String, frame: CGRect)] = []
        func walk(_ element: any XCUIElementSnapshot) {
            if element.elementType == .staticText, !runs.contains(where: { $0.text == element.label && $0.frame == element.frame }) {
                runs.append((element.label, element.frame))
            }
            element.children.forEach(walk)
        }
        do { walk(try body.snapshot()) } catch { XCTFail("no body: \(error)") }
        return runs
    }

    private var bodyText: String { bodyRuns.map(\.text).joined(separator: "\n") }

    private func count(_ part: String) -> Int { bodyText.components(separatedBy: part).count - 1 }

    /// Waits for what was typed. The simulator sometimes loses keys, also in a plain text field: a run there then says nothing.
    private func waitFor(_ text: String) throws {
        for _ in 0..<20 where count(text) == 0 { usleep(250_000) }
        #if targetEnvironment(simulator)
        try XCTSkipIf(count(text) == 0, "the simulator lost keys: \(text)")
        #endif
        XCTAssertEqual(count(text), 1, "typed, but not in the body: \(text)")
    }

    /// Puts the cursor on a new line after the body's first.
    private func startWriting() {
        openPage()
        useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        sleep(2)
        body.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 300, dy: 14)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the keyboard did not open")
        body.typeText("\n")
    }

    private func assertBarIsOnTheKeyboard(_ when: String) {
        // `typeText` takes the keyboard off the screen while it types; it comes back by itself.
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "no keyboard \(when)")
        // The bar moves from the top of the page to the keyboard when the keyboard has opened.
        for _ in 0..<10 where !bar.exists || bar.frame.maxY < app.frame.midY { usleep(300_000) }
        guard bar.exists else { return XCTFail("no bar \(when)") }
        let gap = keyboard.frame.minY - bar.frame.maxY
        print("NOTE: \(when): bar \(bar.frame), keyboard \(keyboard.frame), gap \(gap)")
        // The keyboard's frame leaves out its row of suggestions: 44 to 50 pt high, on an iPad 60.
        XCTAssertTrue((-1...8).contains(gap) || (40...61).contains(gap), "the bar is \(gap) pt above the keyboard \(when)")
    }

    private func assertVisible(_ text: String, _ when: String) {
        // The page still moves while the keyboard comes back after `typeText`.
        var line = bodyRuns.first { $0.text.contains(text) }
        for _ in 0..<10 {
            usleep(300_000)
            let next = bodyRuns.first { $0.text.contains(text) }
            if next?.frame == line?.frame { break }
            line = next
        }
        guard let line else { return XCTFail("\(text) is missing \(when)") }
        print("NOTE: \(when): line \(line.frame)")
        XCTAssertLessThanOrEqual(line.frame.maxY, bar.exists ? bar.frame.minY : keyboard.frame.minY, "covered \(when)")
        XCTAssertGreaterThanOrEqual(line.frame.minY, app.webViews.firstMatch.frame.minY, "above the screen \(when)")
    }

    func testLongPage() throws {
        startWriting()
        body.typeText("first \(tag)")
        sleep(1)
        assertBarIsOnTheKeyboard("after typing")
        assertVisible("first \(tag)", "after typing")
        shot("s-typing")

        body.typeText((1...30).map { "\nrow \($0) \(tag)" }.joined())
        sleep(1)
        assertVisible("row 30 \(tag)", "after 30 lines")
        assertBarIsOnTheKeyboard("after 30 lines")
        XCTAssertEqual(bodyRuns.map(\.text).filter { $0.hasPrefix("row ") && $0.hasSuffix(tag) },
                       (1...30).map { "row \($0) \(tag)" }, "rows lost, repeated or out of order")
        shot("s-long")

        // While the keyboard is up the web scrolls inside the page, where iOS's own scroll to the top does not reach.
        app.webViews.buttons["Hide keyboard"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        sleep(1)
        app.webViews.firstMatch.swipeUp()
        sleep(1)
        let title = app.webViews.textViews["Untitled"]
        XCTAssertLessThan(title.frame.minY, 0, "the page did not scroll down")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.025)).tap()
        sleep(2)
        XCTAssertGreaterThan(title.frame.minY, 0, "a tap on the status bar did not scroll to the top")

        // A tap on a line the keyboard is about to cover.
        app.webViews.firstMatch.swipeUp()
        sleep(1)
        let low = app.frame.height * 0.8
        let line = try XCTUnwrap(bodyRuns.first { $0.text.hasSuffix(tag) && $0.frame.minY > low }, "no line low on the screen")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: line.frame.maxX - 4, dy: line.frame.midY)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        assertBarIsOnTheKeyboard("after a tap low on the screen")
        sleep(1)
        assertVisible(line.text, "after a tap low on the screen")
        shot("s-low")
    }

    /// iOS's own menu on a link shows the page again in a small window, and the server's address.
    func testLongPressOnALinkOpensNoPreview() throws {
        openPage()
        useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        sleep(1)
        app.webViews.buttons["Show or hide the sidebar"].tap()
        let link = app.webViews.links["Recent"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        sleep(1)
        link.press(forDuration: 1.5)
        shot("s-long-press")
        let menu = app.buttons.matching(NSPredicate(format: "label IN {'Copy Link', 'Copy', 'Open Link', 'Open', 'Share…'}")).firstMatch
        XCTAssertFalse(menu.waitForExistence(timeout: 3), "iOS's link menu opened")
    }

    func testRotation() throws {
        startWriting()
        body.typeText("before \(tag)")
        // typeText can return before the page has worked through the keys: turn only when the text is there.
        try waitFor("before \(tag)")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("s-landscape")
        XCTAssertTrue(keyboard.exists, "the keyboard closed")
        let sidebar = app.webViews.buttons["Show or hide the sidebar"].frame
        print("NOTE: landscape: top bar from \(sidebar.minX), bar \(bar.frame)")
        // Both rows end in small paddings; only the safe area can put them far apart.
        XCTAssertLessThan(sidebar.minX - bar.frame.minX, 16, "the bar is in the side safe area")
        assertVisible("before \(tag)", "in landscape")
        body.typeText(" across")
        try waitFor("before \(tag) across")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        body.typeText(" after")
        try waitFor("before \(tag) across after")
        assertBarIsOnTheKeyboard("after rotation")
        assertVisible("before \(tag) across after", "after rotation")
        shot("s-rotated")
    }

    /// Needs the Simplified Chinese Pinyin keyboard (26 keys) among the device's keyboards.
    func testPinyin() throws { try writePinyin() }

    func testPinyinInLandscape() throws {
        try writePinyin(landscape: true)
    }

    /// A line that stays in view has no reason to move when the keyboard comes or goes.
    func testTheKeyboardDoesNotMoveThePage() throws {
        openPage()
        useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        // The body's start into the upper half, where the keyboard does not reach.
        let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6))
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 300 - body.frame.minY)), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(1)
        let first = body.frame.minY
        XCTAssertTrue((120...400).contains(first), "the body starts at \(first)")
        var moves: [CGFloat] = []
        for _ in 1...3 {
            body.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 300, dy: 14)).tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            sleep(2)
            moves.append(body.frame.minY - first)
            app.webViews.buttons["Hide keyboard"].tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
            sleep(2)
            moves.append(body.frame.minY - first)
        }
        print("NOTE: the body started at \(first) and moved by \(moves), each time as the keyboard came and went")
        for move in moves { XCTAssertEqual(move, 0, accuracy: 2, "the page moved with the keyboard") }
    }

    private func writePinyin(landscape: Bool = false) throws {
        startWriting()
        // Turned with the keyboard open: the first line is far under a screen on its side.
        if landscape {
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
        }
        let space = app.keyboards.keys["空格"]
        for _ in 0..<5 where !space.exists {
            let next = app.buttons["Next keyboard"].firstMatch
            guard next.exists else { break }
            next.tap()
            sleep(1)
        }
        try XCTSkipUnless(space.exists, "no Pinyin keyboard")
        func press(_ letters: String) {
            for letter in letters { app.keyboards.keys[String(letter)].tap() }
            sleep(1)
        }
        body.typeText(tag)
        press("nihao")
        shot("s-pinyin-composing")
        assertBarIsOnTheKeyboard("while composing")
        // The candidates are not among the elements a test can see; the first is at the left, above the keys.
        keyboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 30, dy: -20)).tap()
        sleep(1)
        shot("s-pinyin-chosen")
        XCTAssertEqual(count("\(tag)你好"), 1, "a chosen word is written once: \(bodyText)")
        XCTAssertEqual(count("\(tag)你好你好"), 0)

        press("women")
        app.keyboards.keys["删除"].tap()
        app.keyboards.keys["删除"].tap()
        sleep(1)
        shot("s-pinyin-deleted")
        app.keyboards.buttons["Return"].tap()
        sleep(1)
        shot("s-pinyin-return")
        XCTAssertTrue(bodyRuns.contains { $0.text == "\(tag)你好wom" }, "Return writes the letters that are left: \(bodyText)")
    }

    func testSelectReplaceUndo() throws {
        startWriting()
        body.typeText("alpha \(tag)")
        try waitFor("alpha \(tag)")
        let line = try XCTUnwrap(bodyRuns.first { $0.text == "alpha \(tag)" })
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: line.frame.maxX - 10, dy: line.frame.midY)).doubleTap()
        sleep(1)
        shot("s-selected")
        XCTAssertTrue(app.menuItems["Copy"].firstMatch.waitForExistence(timeout: 3))
        app.menuItems["Copy"].firstMatch.tap()
        body.typeText("charlie")
        sleep(1)
        XCTAssertEqual(count(tag), 0, "the selection was not replaced")
        app.webViews.buttons["Undo"].firstMatch.tap()
        sleep(1)
        shot("s-undo")
        XCTAssertEqual(count("alpha \(tag)"), 1, "undo did not bring the text back")
    }

    func testTextSurvivesTheBackgroundAndARestart() throws {
        startWriting()
        body.typeText("kept \(tag)")
        try waitFor("kept \(tag)")
        XCUIDevice.shared.press(.home)
        sleep(5)
        app.activate()
        sleep(2)
        XCTAssertEqual(count("kept \(tag)"), 1, "lost in the background")
        body.typeText(" and ended")
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.terminate()
        app.launch()
        openPage()
        useTheServersDraft()
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        sleep(3)
        XCTAssertEqual(count("kept \(tag) and ended"), 1, "lost by a restart")
        shot("s-restart")
    }
}

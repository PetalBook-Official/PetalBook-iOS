import XCTest

/// The checks of `docs/packaged-web.md` that need a finger. They write their results to the test server's list
/// (`tools/packaged-web/server.mjs`); a test fails only when the check could not be made or its answer is no.
@MainActor final class PackagedWebUITests: XCTestCase {
    private var app: XCUIApplication!
    private var web: XCUIElementQuery { app.webViews }
    private let tag = "p\(Int.random(in: 10_000...99_999))"

    override func setUp() async throws { continueAfterFailure = false }

    private func launch(_ path: String, _ more: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBPath", path] + more
        app.launch()
        allowIfAsked()
    }

    /// iOS asks for the local network, and before a page reads what another app copied.
    private func allowIfAsked() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons
            .matching(NSPredicate(format: "label IN {'Allow', 'Allow Paste', '允许', '允许粘贴', '好'}")).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap() }
    }

    private func press(_ name: String, until state: String) {
        web.buttons[name].tap()
        let paste = app.buttons.matching(NSPredicate(format: "label IN {'Paste', '粘贴'}")).element(boundBy: 1)
        if name == "Paste", paste.waitForExistence(timeout: 2) { paste.tap() }
        XCTAssertTrue(web.staticTexts[state].waitForExistence(timeout: 8), "\(name): not \(state)")
    }

    func testClipboard() {
        launch("/probe/")
        XCTAssertTrue(web.buttons["Copy text"].waitForExistence(timeout: 20))
        press("Copy text", until: "copied text")
        press("Paste", until: "pasted")
        press("Copy image", until: "copied image")
    }

    func testDownloads() {
        launch("/probe/")
        for name in ["Download file", "Download blob"] {
            XCTAssertTrue(web.links[name].waitForExistence(timeout: 20))
            web.links[name].tap()
            // The system's window to keep the file.
            let cancel = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', '取消', '关闭'}")).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10), "\(name): no window to keep it")
            cancel.tap()
            sleep(1)
        }
    }

    /// The one that comes second waits for the first to be answered, with whatever answer.
    func testTwoDownloadsAtOnce() {
        launch("/probe/")
        let both = web.buttons["Download both"]
        XCTAssertTrue(both.waitForExistence(timeout: 20))
        let button = { (names: String) in self.app.buttons.matching(NSPredicate(format: "label IN \(names)")).firstMatch }
        let cancel = button("{'Cancel', 'Close', '取消', '关闭'}"), save = button("{'Save', 'Move', '存储', '移动'}")
        // On an iPad the finger of a test does not get hold of the window.
        for answer in UIDevice.current.userInterfaceIdiom == .pad ? ["cancel", "save"] : ["cancel", "pull down", "save"] {
            both.tap()
            var offered: [String] = []
            for file in 1...2 {
                XCTAssertTrue(cancel.waitForExistence(timeout: 10), "\(answer): no window for file \(file)")
                sleep(1)
                if let name = app.textFields.firstMatch.value as? String { offered.append(name) }
                switch answer {
                case "cancel": cancel.tap()
                case "save": save.tap()
                default:
                    let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: cancel.frame.midY))
                    top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)), withVelocity: .fast, thenHoldForDuration: 0)
                }
                if answer == "save" {
                    // Of a run before.
                    let replace = button("{'Replace', 'Keep Both', '替换', '保留两者'}")
                    if replace.waitForExistence(timeout: 2) { replace.tap() }
                }
                sleep(2)
            }
            XCTAssertFalse(cancel.exists, "\(answer): a third window")
            XCTAssertEqual(Set(offered), ["blob", "probe"], answer)
        }
    }

    /// A web address: iOS has no menu of its own for the app's own addresses.
    func testLongPressOnALinkOpensNoPreview() {
        launch("/probe/")
        let link = web.links["Web address"]
        XCTAssertTrue(link.waitForExistence(timeout: 20))
        sleep(1)
        link.press(forDuration: 1.5)
        let menu = app.buttons.matching(NSPredicate(format: "label IN {'Copy Link', 'Open Link', 'Share…', 'Hide preview', 'Add to Reading List'}")).firstMatch
        XCTAssertFalse(menu.waitForExistence(timeout: 3), "iOS's link menu opened")
    }

    /// What the server answers is never shown as a page: it becomes a file.
    func testAnswerIsNotShownAsAPage() {
        launch("/probe/")
        XCTAssertTrue(web.links["Open answer"].waitForExistence(timeout: 20))
        web.links["Open answer"].tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', '取消', '关闭'}")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(web.links["Open answer"].waitForExistence(timeout: 5))
        XCTAssertFalse(web.staticTexts["served as a page"].exists)
    }

    func testEventsAfterTheBackground() {
        launch("/probe/")
        XCTAssertTrue(web.buttons["Events"].waitForExistence(timeout: 20))
        web.buttons["Events"].tap()
        XCTAssertTrue(web.staticTexts["event 2"].waitForExistence(timeout: 10))
        // Pressed again and again, or the device locks itself.
        for _ in 0..<8 {
            XCUIDevice.shared.press(.home)
            sleep(5)
        }
        app.activate()
        func count() -> Int { Int(web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'event '")).firstMatch.label.dropFirst(6)) ?? 0 }
        sleep(4)
        let back = count()
        sleep(4)
        XCTAssertGreaterThan(count(), back, "no events after the background")
    }

    func testSignInEditSaveAndTheWebProcessEnds() {
        launch("/")
        let name = web.textFields["Email or username"]
        let page = web.links.containing(NSPredicate(format: "label CONTAINS '搬家准备'")).firstMatch
        let skip = web.buttons["Skip"]
        let deadline = Date.now.addingTimeInterval(40)
        var open = false
        while !open && Date.now < deadline {
            if skip.exists { skip.tap() } else if name.exists {
                name.tap(); name.typeText("admin\n")
                let password = web.secureTextFields.firstMatch
                XCTAssertTrue(password.waitForExistence(timeout: 10))
                password.tap(); password.typeText("petalbook-admin\n")
                _ = password.waitForNonExistence(timeout: 10)
            } else if page.exists { if !skip.waitForExistence(timeout: 2) { page.tap(); open = true } } else { sleep(1) }
        }
        let body = web.textViews["Body"]
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        sleep(2)
        app.tapFirstLine()
        body.typeText("\n\(tag)")
        let written = web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", tag)).firstMatch
        XCTAssertTrue(written.waitForExistence(timeout: 5), "typed, but not there")
        sleep(3)
        // The same page again after a new start: it comes from the server, or from the text kept on the device.
        app.terminate()
        launch("/", ["-PBEndWebAfter", "20", "-PBTimeStart", "YES"])
        XCTAssertTrue(page.waitForExistence(timeout: 12))
        page.tap()
        XCTAssertTrue(written.waitForExistence(timeout: 12), "lost by a restart")
        // The web process ends 20 s after the start. The same page is to come back without a tap.
        sleep(22)
        XCTAssertTrue(written.waitForExistence(timeout: 10), "not the same page after the web process ended")
    }
}

import XCTest

/// A link to a place in the app is a control: held or dragged it shows no address. The interface's own words are not
/// selected, the text of a page is. Core does this (`lib/ownLinks.ts`, `index.css`).
@MainActor final class LinkUITests: XCTestCase {
    private var app: XCUIApplication!
    private var web: XCUIElementQuery { app.webViews }

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBPath", "/"]
        app.launch()
    }

    private func inWindow(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private var copy: XCUIElement { app.menuItems["Copy"].firstMatch }

    /// What the system lifts is in no list of elements. But a finger that lifts a link does not scroll the page.
    func testAHeldLinkIsNotLifted() throws {
        try XCTSkipIf(app.windows.firstMatch.frame.width >= 768, "a wide window has the inbox in the sidebar, which does not scroll")
        let row = app.signIn()
        for link in [row, web.links["Inbox"].firstMatch] {
            sleep(1)
            let before = link.frame
            // Beside the words: from them the text could be lifted instead.
            let finger = inWindow(before.midX, before.midY)
            finger.press(forDuration: 1, thenDragTo: finger.withOffset(CGVector(dx: 20, dy: -100)), withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(link.exists, "the drag opened the link")
            XCTAssertLessThan(link.frame.minY, before.minY - 40, "the link was lifted out of the page")
            app.swipeDown()
        }
    }

    func testWordsOfTheInterfaceAreNotSelected() {
        _ = app.signIn()
        for words in ["Continue writing", "Quick note"] {
            let words = web.staticTexts[words].firstMatch.frame
            XCTAssertGreaterThan(words.width, 0)
            inWindow(words.minX + 30, words.midY).press(forDuration: 1)
            XCTAssertFalse(copy.waitForExistence(timeout: 2), "selected")
        }
    }

    func testTheTextOfAPageIsSelected() {
        app.signIn().tap()
        app.useTheServersDraft()
        let body = web.textViews["Body"]
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        sleep(1)
        let from = inWindow(app.frame.width - 30, app.frame.height * 0.7)
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 300 - body.frame.minY)), withVelocity: .slow, thenHoldForDuration: 0.5)
        // Once to write there, then held: a menu for the words under the finger.
        let words = inWindow(body.frame.minX + 30, body.frame.minY + 14)
        words.tap()
        sleep(2)
        words.press(forDuration: 1)
        XCTAssertTrue(app.menuItems.firstMatch.waitForExistence(timeout: 5), "no menu for the text")
        words.doubleTap()
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the text is not selected")
    }
}

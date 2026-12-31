import XCTest

/// The swipe back over what is open over a page (`nav.layers`, `nav.back`). Needs an interface that says both in
/// `vendor-web`. How the swipe looks is for the eye: record the screen while these run.
/// Skipped unless `TEST_RUNNER_PB_EDGE_TOUCH=1` is given: see `DebugEdgeTouch`. All of them, as some would pass without
/// a swipe that ever began.
@MainActor final class BackUITests: XCTestCase {
    private var app: XCUIApplication!
    private var midSwipe: XCUIScreenshot?
    private var web: XCUIElementQuery { app.webViews }

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PB_EDGE_TOUCH"] == "1",
                          "XCTest's finger has no mark of the screen's edge: set TEST_RUNNER_PB_EDGE_TOUCH=1 for a Debug build that adds it")
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBEdgeTouch", "1"]
    }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    // MARK: What is where

    private func entry(_ name: String) -> XCUIElement { app.systemBar.buttons[name] }
    /// By its name alone: a button that opens a menu is no button to XCTest.
    private func element(_ label: String) -> XCUIElement {
        web.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private var body: XCUIElement { web.textViews["Body"] }
    /// Only on Me.
    private var me: XCUIElement { web.buttons["Settings"] }
    /// Of the pages that have the bar, only those gone into have it. From the places of the bar a swipe goes nowhere.
    private var inner: XCUIElement { web.buttons["Back"] }
    private var search: XCUIElement { web.textFields["Search pages"] }
    private var folders: XCUIElement { element("Filter folders…") }
    private var menu: XCUIElement { element("Delete page") }
    /// Only on Home. A document has no bar on an iPhone, so what needs the bar starts here.
    private var home: XCUIElement { web.links.containing(NSPredicate(format: "label CONTAINS '搬家准备'")).firstMatch }

    private func shown(_ element: XCUIElement, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 30), why, file: file, line: line)
    }

    private func gone(_ element: XCUIElement, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 5), why, file: file, line: line)
    }

    /// Still there a while later: nothing else came of the swipe.
    private func stays(_ element: XCUIElement, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
        sleep(2)
        XCTAssertTrue(element.exists, why, file: file, line: line)
    }

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Whether there is more than one flat color where the page before comes into view, under a finger at 0.7.
    private func pictured(_ shot: XCUIScreenshot) throws -> Bool {
        let image = try XCTUnwrap(shot.image.cgImage)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let part = try XCTUnwrap(image.cropping(to: CGRect(x: width * 0.05, y: height * 0.15, width: width * 0.55, height: height * 0.7)))
        var gray = [UInt8](repeating: 0, count: 100 * 200)
        gray.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 100,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .draw(part, in: CGRect(x: 0, y: 0, width: 100, height: 200))
        }
        return Int(gray.max()!) - Int(gray.min()!) > 30
    }

    // MARK: The finger

    /// From a point inside an edge, to `end` of the window's width counted from that edge. Fast: WebKit gives its own
    /// swipe up when the finger is slow as it leaves, however far it went.
    private func swipe(to end: CGFloat = 0.8, velocity: XCUIGestureVelocity = 2000, press: TimeInterval = 0,
                       hold: TimeInterval = 0, y: CGFloat = 0.5, fromRight: Bool = false) {
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: fromRight ? 1 : 0, dy: y))
            .withOffset(CGVector(dx: fromRight ? -1 : 1, dy: 0))
        let stop = window.coordinate(withNormalizedOffset: CGVector(dx: fromRight ? 1 - end : end, dy: y))
        edge.press(forDuration: press, thenDragTo: stop, withVelocity: velocity, thenHoldForDuration: hold)
    }

    // MARK: Getting there

    private func openPage() {
        app.launch()
        app.signIn().tap()
        app.useTheServersDraft()
        shown(body, "no page")
    }

    private func openHome() {
        app.launch()
        _ = app.signIn()
        shown(home, "no Home")
    }

    private func openInner() {
        web.links.matching(NSPredicate(format: "label BEGINSWITH 'To-dos'")).firstMatch.tap()
        shown(inner, "no page with a way back")
    }

    private func openSearch() {
        entry("Search").tap()
        shown(search, "no search")
    }

    private func openFolders() {
        let folder = element("Folder")
        shown(folder, "no Folder chip")
        // On an iPad its frame begins far to the left of it, outside of Search; the right end is right.
        folder.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        shown(folders, "no folder filter")
    }

    private func openMenu() {
        let more = element("More actions")
        shown(more, "no More actions")
        more.tap()
        shown(menu, "no menu")
    }

    // MARK: The checks

    /// The way back ends at the places of the bar, though Home was before them.
    func testThePlacesOfTheBarHaveNoSwipeBack() {
        openHome()
        openInner()
        swipe()
        shown(home, "no swipe at all")
        entry("Me").tap()
        shown(me, "no Me")
        swipe()
        stays(me, "a swipe left Me")
        entry("Activity").tap()
        gone(me, "no Activity")
        swipe()
        sleep(2)
        XCTAssertFalse(home.exists || me.exists, "a swipe left Activity")
    }

    /// A page that no entry of the bar leads to has a button for the way back, not the swipe alone.
    func testTheTagsHaveAButtonBack() {
        openHome()
        element("Tags").tap()
        shown(inner, "no Back")
        shot("tags")
        inner.tap()
        shown(home, "Back did not lead to Home")
    }

    /// The page before was come to by a swipe and not touched: nothing opened from the bar there had a touch of the
    /// page's, and a swipe did nothing.
    func testSearchOverAPageThatWasNotTouched() {
        openHome()
        for round in 1...10 {
            openInner()
            swipe()
            shown(home, "round \(round): not back on the page")
            openInner()
            openSearch()
            sleep(10)
            swipe()
            gone(search, "round \(round): the swipe did not close Search")
            stays(inner, "round \(round): the swipe left the page")
            swipe()
            shown(home, "round \(round): not back on Home")
        }
    }

    func testTheFilterAndThenSearch() {
        openHome()
        openInner()
        for round in 1...11 {
            openSearch()
            openFolders()
            swipe()
            gone(folders, "round \(round): the filter stayed")
            stays(search, "round \(round): one swipe closed two")
            swipe()
            gone(search, "round \(round): Search stayed")
            stays(inner, "round \(round): the swipe left the page")
        }
        swipe()
        shown(home, "a third swipe does not leave the page")
    }

    /// The touch at the edge closes the menu by itself, at whatever time; the swipe it starts must not take one more.
    func testAMenuUnderARestingFinger() {
        openHome()
        // On a phone the page's menu is a sheet, which no touch at the edge closes.
        if app.windows.firstMatch.frame.width >= 768 {
            home.tap()
            app.useTheServersDraft()
            shown(body, "no page")
            for round in 1...10 {
                openMenu()
                swipe(press: 1.5)
                gone(menu, "round \(round): the menu stayed")
                stays(body, "round \(round): the swipe also left the page")
            }
            return
        }
        for round in 1...10 {
            openSearch()
            openFolders()
            swipe(press: 1.5)
            gone(folders, "round \(round): the filter stayed")
            stays(search, "round \(round): one swipe closed two")
            swipe()
            gone(search, "Search stayed")
        }
    }

    /// The other half of giving up, a finger that turns back, is in the unit tests: there is no such path here.
    func testAShortSlowDragIsGivenUp() {
        openHome()
        openSearch()
        let width = app.windows.firstMatch.frame.width
        swipe(to: 60 / width, velocity: XCUIGestureVelocity(60), hold: 1)
        stays(search, "a short drag closed Search")
        swipe()
        gone(search, "no swipe after a given up one")
        stays(home, "it also left the page")
    }

    func testWithNothingOpenTheSwipeIsWebKits() {
        openHome()
        openInner()
        swipe()
        shown(home, "no swipe back")
        openInner()
        openSearch()
        web.buttons["Close"].firstMatch.tap()
        gone(search, "Search stayed")
        swipe()
        shown(home, "no swipe back after a layer")
    }

    /// The page left from Search: what is under the swipe back must not be blank.
    func testBackFromAResultOfSearch() throws {
        openHome()
        entry("Me").tap()
        shown(me, "no Me")
        openSearch()
        web.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '搬家准备'")).firstMatch.tap()
        shown(body, "no result")
        app.useTheServersDraft()
        // Looked at while the finger is held still on its way: the timer runs while the gesture is waited for.
        nonisolated(unsafe) let test = self
        let look = Timer(timeInterval: 2.5, repeats: false) { _ in MainActor.assumeIsolated { test.midSwipe = XCUIScreen.main.screenshot() } }
        midSwipe = nil
        RunLoop.main.add(look, forMode: .common)
        swipe(to: 0.7, velocity: .slow, hold: 3)
        look.invalidate()
        let picture = try XCTUnwrap(midSwipe, "no picture during the swipe")
        let kept = XCTAttachment(screenshot: picture)
        kept.name = "back-from-result"
        kept.lifetime = .keepAlways
        add(kept)
        XCTAssertTrue(try pictured(picture), "blank under the swipe")
        // A finger that stood still as it left may have given WebKit's swipe up.
        if !body.waitForNonExistence(timeout: 3) { swipe() }
        shown(me, "not back on Me")
    }

    func testOverTheKeyboard() {
        openHome()
        openInner()
        openSearch()
        search.tap()
        app.waitForKeyboard()
        swipe(y: 0.3)
        gone(search, "Search stayed under the keyboard")
        stays(inner, "the swipe left the page")

        swipe()
        shown(home, "not back on the page")
        home.tap()
        shown(body, "no page")
        app.useTheServersDraft()
        app.tapFirstLine()
        let block = element("Actions for this block")
        shown(block, "no editing tools")
        block.tap()
        let sheet = element("Back to editing tools")
        shown(sheet, "no block sheet")
        // Over the sheet itself: the page there takes its touches, and may hold ours back.
        swipe(y: (sheet.frame.midY + 60) / app.windows.firstMatch.frame.height)
        gone(sheet, "the block sheet stayed")
        stays(body, "the swipe left the page")
    }

    func testTheOtherEdgeDoesNothing() {
        openHome()
        openInner()
        swipe()
        shown(home, "not back on the page")
        // There is a page ahead now.
        openSearch()
        swipe(fromRight: true)
        stays(search, "a forward swipe closed Search")
    }

    func testAfterTheProcessEnded() {
        app.launchArguments += ["-PBEndWebAfter", "60"]
        openHome()
        openInner()
        openSearch()
        XCTAssertTrue(search.waitForNonExistence(timeout: 90), "the process did not end")
        shown(inner, "the page did not come back")
        swipe()
        shown(home, "the swipe stayed off")
    }

    /// A closed iPhone Duo, with its bar on either side.
    func testBesideTheStrip() throws {
        let window = app.windows.firstMatch
        app.launch()
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone && window.frame.width < 768 && window.frame.width / window.frame.height > 0.6)
        app.signIn().tap()
        app.useTheServersDraft()
        shown(body, "no page")
        for turn in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = turn
            sleep(3)
            guard window.frame.width < 768 else { continue }
            openSearch()
            openFolders()
            // Beside the popup: it closes by this touch.
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
            gone(folders, "the filter stayed")
            shot("strip-\(turn.rawValue)")
            swipe()
            gone(search, "turn \(turn.rawValue): Search stayed")
            stays(body, "turn \(turn.rawValue): the swipe left the page")
        }
    }

    /// An iPad and an open Duo, where the web's sidebar stands in place of the bar.
    func testOnAWideScreen() throws {
        openPage()
        try XCTSkipUnless(app.windows.firstMatch.frame.width >= 768)
        // An upright iPad has the sidebar put away, and Search with it.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        for round in 1...5 {
            openMenu()
            swipe()
            gone(menu, "round \(round): the menu stayed")
            stays(body, "round \(round): the swipe also left the page")

            element("Search").tap()
            shown(search, "no search")
            openFolders()
            swipe()
            gone(folders, "round \(round): the filter stayed")
            stays(search, "round \(round): one swipe closed two")
            swipe()
            gone(search, "round \(round): Search stayed")
            stays(body, "round \(round): the swipe left the page")

            web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quick note'")).firstMatch.tap()
            let question = web.buttons["Cancel"].firstMatch
            shown(question, "no dialog")
            // Above the keyboard, which covers half of an iPad on its side.
            swipe(y: 0.3)
            gone(question, "round \(round): the dialog stayed")
            stays(body, "round \(round): the swipe left the page")
        }
    }

    /// A layer opened upright is still closed by the swipe after a turn to a wide window.
    func testALayerThatBecameWide() throws {
        openHome()
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone && app.windows.firstMatch.frame.width < 768)
        openSearch()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        swipe()
        gone(search, "Search stayed")
        stays(home, "the swipe left the page")
    }

    func testADragAtTheEdgeStillScrolls() {
        openHome()
        entry("Me").tap()
        shown(me, "no Me")
        me.tap()
        // The list of the settings has the only one here.
        let back = web.buttons["Back"]
        shown(back, "no settings")
        sleep(1)
        let before = web.firstMatch.screenshot().pngRepresentation
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.8)).withOffset(CGVector(dx: 5, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -300)))
        sleep(2)
        XCTAssertNotEqual(web.firstMatch.screenshot().pngRepresentation, before, "did not scroll")
        XCTAssertTrue(back.exists, "a drag upwards closed the settings")
    }
}

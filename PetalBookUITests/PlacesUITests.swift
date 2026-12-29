import XCTest

/// The pages of the device without an account, with nobody signed in: from the first step of the sign-in into them, back to
/// the sign-in, and again after a start. It needs an app that was deleted before, and an interface with the entry. No server
/// has to answer. The pictures are of both places and of what is seen between them.
@MainActor final class PlacesUITests: XCTestCase {
    private let app = XCUIApplication()
    private var web: XCUIElementQuery { app.webViews }

    override func setUp() async throws { continueAfterFailure = false }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func named(_ label: String) -> XCUIElement {
        web.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func keepWhileItChanges(_ name: String) {
        for step in 1...6 { keep("\(name) \(step)") }
    }

    /// Pressed until it is gone: the mark of a start takes the presses while it stands, and cannot be seen from here.
    private func skipIntroduction() {
        let skip = web.buttons["Skip"].firstMatch
        for _ in 0..<10 where skip.exists {
            skip.tap()
            if skip.waitForNonExistence(timeout: 3) { return }
        }
        XCTAssertFalse(skip.exists, "the introduction does not go")
    }

    func testIntoThePagesOfTheDeviceAndBack() {
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()
        let entry = named("Use on this device without an account")
        XCTAssertTrue(entry.waitForExistence(timeout: 40), "the first step has no entry")
        keep("entry")
        entry.tap()
        // Asked before anything is made, the first time only.
        let go = web.buttons["Continue"].firstMatch
        if go.waitForExistence(timeout: 5) {
            keep("before the first time")
            go.tap()
        }
        keepWhileItChanges("into the device")
        // It has no bar under it.
        XCTAssertTrue(web.buttons["Skip"].firstMatch.waitForExistence(timeout: 40), "the first time has no introduction")
        keep("introduction")
        skipIntroduction()
        let me = app.buttons["Me"].firstMatch
        XCTAssertTrue(me.waitForExistence(timeout: 40), "the pages of the device are not shown")
        keep("on the device")

        app.terminate()
        app.launch()
        XCTAssertTrue(me.waitForExistence(timeout: 40), "the next start is not in the same place")
        skipIntroduction()
        let signIn = named("Sign In")
        // Again where the mark took it.
        for _ in 0..<5 where !signIn.exists {
            me.tap()
            if signIn.waitForExistence(timeout: 4) { break }
        }
        XCTAssertTrue(signIn.exists, "nothing leads to the sign-in")
        keep("me on the device")
        signIn.tap()
        keepWhileItChanges("to the sign-in")
        // Once the pages of the device were used, the sign-in names its way into them otherwise.
        XCTAssertTrue(named("Open Pages on This Device").waitForExistence(timeout: 40), "the sign-in is not shown")
        keep("back at the sign-in")
    }
}

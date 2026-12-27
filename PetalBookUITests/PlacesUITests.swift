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
        let me = app.buttons["Me"].firstMatch
        XCTAssertTrue(me.waitForExistence(timeout: 40), "the pages of the device are not shown")
        keep("on the device")

        app.terminate()
        app.launch()
        XCTAssertTrue(me.waitForExistence(timeout: 40), "the next start is not in the same place")
        me.tap()
        let signIn = named("Sign In")
        XCTAssertTrue(signIn.waitForExistence(timeout: 20), "nothing leads to the sign-in")
        keep("me on the device")
        signIn.tap()
        keepWhileItChanges("to the sign-in")
        XCTAssertTrue(entry.waitForExistence(timeout: 40), "the sign-in is not shown")
        keep("back at the sign-in")
    }
}

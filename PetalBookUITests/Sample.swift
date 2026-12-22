import XCTest

extension XCUIApplication {
    /// Signs in and leaves the tour if they are in the way. Answers the link to the sample page.
    func signIn() -> XCUIElement {
        let web = webViews
        let name = web.textFields.matching(NSPredicate(format: "label IN {'Email or username', '邮箱或用户名'}")).firstMatch
        let page = web.links.containing(NSPredicate(format: "label CONTAINS '搬家准备'")).firstMatch
        let skip = web.buttons.matching(NSPredicate(format: "label IN {'Skip', '跳过'}")).firstMatch
        let deadline = Date.now.addingTimeInterval(120)
        while Date.now < deadline {
            if skip.exists {
                skip.tap()
            } else if name.exists {
                name.tap()
                name.typeText("admin\n")
                let password = web.secureTextFields.firstMatch
                XCTAssertTrue(password.waitForExistence(timeout: 30))
                password.tap()
                password.typeText("petalbook-admin\n")
                _ = password.waitForNonExistence(timeout: 10)
            } else if page.exists {
                // The tour may still be about to open over the page.
                if !skip.waitForExistence(timeout: 2) { return page }
            } else {
                sleep(1)
            }
        }
        XCTFail("the sample page did not appear")
        return page
    }

    /// Another device wrote on the sample page since: the web's question covers the editor.
    func useTheServersDraft() {
        let other = webViews.buttons["Use the draft on the server"]
        if other.waitForExistence(timeout: 3) { other.tap() }
    }
}

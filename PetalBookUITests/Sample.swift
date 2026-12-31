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
                name.typeText(name.value as? String == "admin" ? "\n" : "admin\n")
                let password = web.secureTextFields.firstMatch
                // The picture of a slow start may still lie over the page: the tap went to it.
                guard password.waitForExistence(timeout: 15) else { continue }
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

    /// The system's bar, which is a toolbar in the strip of a closed iPhone Duo: the one with the five entries, in any
    /// language. The page has toolbars of its own, and the keyboard can have one.
    var systemBar: XCUIElement {
        if tabBars.firstMatch.exists { return tabBars.firstMatch }
        var before = 0
        func buttons(_ element: XCUIElementSnapshot) -> Int {
            element.children.reduce(element.elementType == .button ? 1 : 0) { $0 + buttons($1) }
        }
        func isFound(_ element: XCUIElementSnapshot, inPage: Bool) -> Bool {
            let inPage = inPage || element.elementType == .webView
            if element.elementType == .toolbar {
                if !inPage, buttons(element) == 5 { return true }
                before += 1
            }
            return element.children.contains { isFound($0, inPage: inPage) }
        }
        guard let tree = try? snapshot(), isFound(tree, inPage: false) else { return tabBars.firstMatch }
        return toolbars.element(boundBy: before)
    }

    /// Another device wrote on the sample page since: the web's question covers the editor.
    func useTheServersDraft() {
        let other = webViews.buttons["Use the draft on the server"]
        if other.waitForExistence(timeout: 3) { other.tap() }
    }

    /// Puts the cursor at the end of the body's first line: its middle can be far under the screen.
    func tapFirstLine(file: StaticString = #filePath, line: UInt = #line) {
        // On a phone that line is under the bar at the bottom, or under the low screen of a closed iPhone Duo.
        if systemBar.exists { swipeUp(velocity: .slow) }
        webViews.textViews["Body"].coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 300, dy: 14)).tap()
        waitForKeyboard(file: file, line: line)
    }

    /// Waits for the software keyboard on the screen. With a hardware keyboard it is there too, but below the screen.
    func waitForKeyboard(_ seconds: Double = 10, _ why: String = "no keyboard on the screen: is a hardware keyboard connected?",
                         file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date.now.addingTimeInterval(seconds)
        var shown: Bool { keyboards.firstMatch.exists && keyboards.firstMatch.frame.minY < frame.maxY - 100 }
        while !shown {
            if Date.now > deadline { return XCTFail(why, file: file, line: line) }
            usleep(200_000)
        }
    }
}

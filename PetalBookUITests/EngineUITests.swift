import XCTest

/// Signing out with something that was not sent, by hand: the page's question and the system's window for the files.
/// Needs the server of `tools/engine/server.mjs` and a Debug build with `DEV_ORIGIN=http://127.0.0.1:8097`; skipped unless
/// `TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097` is given.
@MainActor final class EngineUITests: XCTestCase {
    private var app: XCUIApplication!
    private var server = URL(string: "http://127.0.0.1:8097")!
    private var web: XCUIElementQuery { app.webViews }

    override func setUp() async throws {
        let text = try XCTUnwrap(ProcessInfo.processInfo.environment["ENGINE_SERVER"] ?? "")
        try XCTSkipIf(text.isEmpty, "no server given")
        server = try XCTUnwrap(URL(string: text))
        continueAfterFailure = false
        _ = try await ask("network?on=1")
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBDriver", server.appending(path: "test/driver").absoluteString]
        app.launch()
    }

    override func tearDown() async throws { _ = try? await ask("network?on=1") }

    private func ask(_ path: String, _ body: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: path.isEmpty ? "test" : "test/\(path)", relativeTo: server)!, timeoutInterval: 90)
        request.httpMethod = body == nil && path != "network?on=1" && path != "network?on=0" ? "GET" : "POST"
        request.httpBody = body.map { Data($0.utf8) }
        let (data, _) = try await URLSession.shared.data(for: request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Runs a script in the page and gives what it returns, as JSON.
    @discardableResult private func page(_ script: String) async throws -> String {
        let said = try await ask("driver/run", script)
        XCTAssertNil(said["error"] as? String)
        return (said["value"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    private func until(_ what: String, _ isSo: () async throws -> Bool) async throws {
        let stop = Date.now.addingTimeInterval(60)
        while try await !isSo() {
            if Date.now > stop { return XCTFail("not in time: \(what)") }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func unsent() async throws -> String {
        try await page("return (await (await fetch('/device/api/copies')).json()).copies.map((c) => c.state + ' ' + c.unsent).join()")
    }

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// By way of Me, which has it on a phone and under the account's menu elsewhere.
    private func askToSignOut() {
        // What a new sign-in is shown first.
        for name in ["Skip", "Continue"] {
            let button = web.buttons[name]
            if button.waitForExistence(timeout: 3) { button.tap() }
        }
        let signOut = web.descendants(matching: .any).matching(NSPredicate(format: "label == 'Sign out'")).firstMatch
        if !signOut.waitForExistence(timeout: 3) {
            // A button that opens a menu is no button to XCTest.
            let me = app.systemBar.buttons["Me"], side = web.buttons["Show or hide the sidebar"]
            let menu = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Account menu'")).firstMatch
            if me.waitForExistence(timeout: 5) {
                me.tap()
            } else {
                // In a sidebar that may be closed: there, but not to be pressed.
                if !(menu.exists && menu.isHittable), side.exists { side.tap() }
                XCTAssertTrue(menu.waitForExistence(timeout: 5), "no menu of the account")
                for _ in 0..<50 where !menu.isHittable { usleep(100_000) }
                menu.tap()
            }
        }
        if !signOut.waitForExistence(timeout: 15) { shot("no-sign-out") }
        XCTAssertTrue(signOut.exists, "no way to sign out")
        // The row may lie under the bar at the bottom, where a tap is the bar's.
        let bar = app.systemBar
        for _ in 0..<4 where bar.exists && signOut.frame.maxY > bar.frame.minY - 8 {
            web.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: web.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
            sleep(1)
        }
        signOut.tap()
        XCTAssertTrue(web.buttons["Save as files"].waitForExistence(timeout: 15), "no question about what was not sent")
    }

    func testAnExportThatIsGivenUpDeletesNothing() async throws {
        let sample = try await ask(""), space = try XCTUnwrap(sample["space"] as? String)
        if try await !page("return (await (await fetch('/api/session')).json()).user ? 1 : 0").contains("1") {
            throw XCTSkip("sign in first: node tools/engine/accept.mjs <simulator> read")
        }
        try await until("the copy") { try await self.unsent().hasSuffix(" 0") }
        // The sign-in was a script's: until the page has once heard who it is, it opens nothing without a network.
        try await until("the person") { try await self.page("return Object.keys(localStorage).some((k) => k.startsWith('pb.known.')) ? 1 : 0").contains("1") }
        _ = try await ask("network?on=0")
        let title = "By hand \(Int.random(in: 1000...9999))"
        try await page("""
            return (await fetch('/device/api/spaces/\(space)/pages', { method: 'POST', headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ meta: { title: '\(title)' }, body: 'only here' }) })).status
            """)
        try await until("unsent") { try await !self.unsent().hasSuffix(" 0") }
        let before = try await unsent()

        askToSignOut()
        shot("question")
        web.buttons["Save as files"].tap()
        // Those of the system's window: the page's question behind it has a Cancel too.
        // (In a bar of its own, at the side on an iPad.)
        let cancel = app.navigationBars.buttons["Cancel"].firstMatch, save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 20), "the system's window did not come")
        shot("window")
        cancel.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        sleep(2)
        shot("canceled")
        let left = try await unsent()
        let still = try await page("return (await fetch('/device/api/spaces/\(space)/pages')).text()")
        XCTAssertTrue(still.contains(title), "the page is gone")
        XCTAssertEqual(left.split(separator: " ").last, before.split(separator: " ").last, "after giving up: \(before), then \(left)")

        // The question may still be there.
        if !web.buttons["Save as files"].exists { askToSignOut() }
        web.buttons["Save as files"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 20))
        save.tap()
        let replace = app.buttons["Replace"].firstMatch
        if replace.waitForExistence(timeout: 3) { replace.tap() }
        XCTAssertTrue(save.waitForNonExistence(timeout: 20), "the window stayed")
        _ = try await ask("network?on=1")
        print("EXPORTED", title)
        try await until("signed out") { try await !self.page("return (await (await fetch('/api/session')).json()).user ? 1 : 0").contains("1") }
        shot("signed-out")
    }
}

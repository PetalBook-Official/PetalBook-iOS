import XCTest

/// `docs/interface-updates.md` in the whole app, against `tools/interface-updates/server.mjs`. The app is built with
/// that server as its `DEV_ORIGIN`. Left out when the server does not run.
@MainActor final class InterfaceUpdateUITests: XCTestCase {
    private let server = URL(string: "http://localhost:8431")!
    private let app = XCUIApplication()
    /// Every test is newer than the one before, as the app remembers what it had, and than what is in the package.
    private lazy var run = Int(Date.now.timeIntervalSince1970) - 1_700_000_000

    override func setUp() async throws { continueAfterFailure = false }

    private func ask(_ path: String) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: URL(string: path, relativeTo: server)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self)
    }

    private func launch(_ key: String) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBInterfaceKey", key]
        app.launch()
    }

    private func waitUntilFetched(_ version: String) async throws {
        // The interface in the package does not call `app.ready` yet: then the app asks after 25 seconds in front.
        for _ in 0..<180 {
            if try await ask("/test/asked").contains("/\(version).zip") { return try await Task.sleep(for: .seconds(2)) }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("\(version) was not fetched")
    }

    private func shows(_ version: String, within seconds: TimeInterval = 10) -> Bool {
        app.webViews.staticTexts["Interface \(version)"].waitForExistence(timeout: seconds)
    }

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Offers one, and starts twice: the first start fetches it, the second uses it.
    private func use(_ version: String, _ kind: String, _ key: String) async throws {
        _ = try await ask("/test/offer?version=\(version)&kind=\(kind)")
        launch(key)
        try await waitUntilFetched(version)
        XCTAssertFalse(app.webViews.staticTexts["Interface \(version)"].exists, "changed under an open page")
        launch(key)
    }

    private func key() async throws -> String {
        guard let key = try? await ask("/test/key") else { throw XCTSkip("tools/interface-updates/server.mjs does not run") }
        return key
    }

    func testAnUpdateIsUsedAtTheNextStartAndOneThatDoesNotStartIsLeft() async throws {
        let key = try await key(), good = "900.0.\(run)", silent = "900.0.\(run + 1)"
        try await use(good, "good", key)
        XCTAssertTrue(shows(good))
        shot("new")
        try await use(silent, "silent", key)
        XCTAssertTrue(shows(silent))
        shot("silent")
        XCTAssertFalse(shows(good, within: 10), "went back too early")
        XCTAssertTrue(shows(good, within: 20))
        shot("back")

        // Not tried again.
        _ = try await ask("/test/offer?version=\(silent)&kind=silent")
        launch(key)
        XCTAssertTrue(shows(good))
        try await Task.sleep(for: .seconds(4))
        let asked = try await ask("/test/asked")
        XCTAssertTrue(asked.contains("ios.json.sig") && !asked.contains(".zip"), asked)
        launch(key)
        XCTAssertTrue(shows(good))

        // Without a key the app does without updates, also those it has.
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertFalse(shows(good, within: 4))
    }

    /// Its script never ends, so its web process answers nothing any more, not even a new load.
    func testOneThatHangsIsLeftToo() async throws {
        let key = try await key(), good = "900.0.\(run)", hanging = "900.0.\(run + 1)"
        try await use(good, "good", key)
        XCTAssertTrue(shows(good))
        try await use(hanging, "hang", key)
        // Nothing is asked of the page meanwhile: the question itself would wait for it. The server hears that it ran.
        try await Task.sleep(for: .seconds(25))
        let asked = try await ask("/test/asked")
        XCTAssertTrue(asked.contains("/api/hangs"), "the one that hangs was not shown")
        XCTAssertTrue(shows(good, within: 15))
        shot("back from one that hangs")
        launch(key)
        XCTAssertTrue(shows(good))
    }
}

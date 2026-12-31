import CryptoKit
import XCTest

/// `docs/interface-updates.md` in the whole app, against `tools/interface-updates/server.mjs`. The app is built with
/// that server as its `DEV_ORIGIN`. Left out when the server does not run.
@MainActor final class InterfaceUpdateUITests: XCTestCase {
    private let server = URL(string: "http://localhost:8431")!
    private let app = XCUIApplication()
    /// Every test is newer than the one before, as the app remembers what it had, and than what is in the package,
    /// whose version is a date.
    private lazy var run = Int(Date.now.timeIntervalSince1970) - 1_700_000_000

    override func setUp() async throws { continueAfterFailure = false }

    private func ask(_ path: String) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: URL(string: path, relativeTo: server)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: data, as: UTF8.self)
    }

    private typealias Keys = (first: String, reserve: String)

    private func launch(_ keys: Keys) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBInterfaceKey", keys.first, "-PBInterfaceReserveKey", keys.reserve]
        app.launch()
    }

    private func waitUntilAsked(_ what: String) async throws -> Bool {
        // The app asks at `app.ready`, or after 25 seconds in front without it.
        for _ in 0..<180 {
            if try await ask("/test/asked").contains(what) { return true }
            try await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    private func waitUntilFetched(_ version: String) async throws {
        guard try await waitUntilAsked("/\(version).zip") else { return XCTFail("\(version) was not fetched") }
        try await Task.sleep(for: .seconds(2))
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
    private func use(_ version: String, _ kind: String, _ keys: Keys) async throws {
        _ = try await ask("/test/offer?version=\(version)&kind=\(kind)")
        launch(keys)
        try await waitUntilFetched(version)
        XCTAssertFalse(app.webViews.staticTexts["Interface \(version)"].exists, "changed under an open page")
        launch(keys)
    }

    /// The test server's keys, for an app that remembers nothing of them: also after a run that ended with the
    /// reserve's. A start with two other keys begins anew.
    private func keys() async throws -> Keys {
        guard let first = try? await ask("/test/key") else { throw XCTSkip("tools/interface-updates/server.mjs does not run") }
        func other() -> String { Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined() }
        launch((other(), other()))
        try await Task.sleep(for: .seconds(2))
        return (first, try await ask("/test/reserve"))
    }

    func testAnUpdateIsUsedAtTheNextStartAndOneThatDoesNotStartIsLeft() async throws {
        let keys = try await keys(), good = "99999999.\(run)", silent = "99999999.\(run + 1)"
        try await use(good, "good", keys)
        XCTAssertTrue(shows(good))
        shot("new")
        try await use(silent, "silent", keys)
        XCTAssertTrue(shows(silent))
        shot("silent")
        XCTAssertFalse(shows(good, within: 10), "went back too early")
        XCTAssertTrue(shows(good, within: 20))
        shot("back")

        // Tried again at the next two starts, and then not any more.
        for _ in 2...3 {
            launch(keys)
            XCTAssertTrue(shows(silent))
            XCTAssertTrue(shows(good, within: 30))
        }
        _ = try await ask("/test/offer?version=\(silent)&kind=silent")
        launch(keys)
        XCTAssertTrue(shows(good))
        try await Task.sleep(for: .seconds(4))
        let asked = try await ask("/test/asked")
        XCTAssertTrue(asked.contains("ios.list") && !asked.contains(".zip"), asked)
        launch(keys)
        XCTAssertTrue(shows(good))

        // Without a key the app does without updates, also those it has.
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBInterfaceKey", "", "-PBInterfaceReserveKey", ""]
        app.launch()
        XCTAssertFalse(shows(good, within: 4))
    }

    /// Its script never ends, so its web process answers nothing any more, not even a new load.
    func testOneThatHangsIsLeftToo() async throws {
        let keys = try await keys(), good = "99999999.\(run)", hanging = "99999999.\(run + 1)"
        try await use(good, "good", keys)
        XCTAssertTrue(shows(good))
        try await use(hanging, "hang", keys)
        // Nothing is asked of the page meanwhile: the question itself would wait for it. The server hears that it ran.
        try await Task.sleep(for: .seconds(25))
        let asked = try await ask("/test/asked")
        XCTAssertTrue(asked.contains("/api/hangs"), "the one that hangs was not shown")
        XCTAssertTrue(shows(good, within: 15))
        shot("back from one that hangs")
    }

    func testAnUpdateOfTheReserveKeyComesAfterTheAppsOwnInterface() async throws {
        let keys = try await keys(), before = "99999999.\(run)", new = "99999999.\(run + 1)", late = "99999999.\(run + 2)"
        try await use(before, "good", keys)
        XCTAssertTrue(shows(before))

        _ = try await ask("/test/offer?version=\(new)&kind=good&key=reserve")
        launch(keys)
        let isAsked = try await waitUntilAsked("/app/ui/ios.list")
        XCTAssertTrue(isAsked)
        XCTAssertFalse(shows(new, within: 6), "changed under an open page")
        XCTAssertTrue(shows(before))
        var asked = try await ask("/test/asked")
        XCTAssertFalse(asked.contains(".zip"), asked)
        shot("the reserve's list is there")

        // The app's own, which fetches the update.
        launch(keys)
        XCTAssertFalse(shows(before, within: 6))
        XCTAssertFalse(shows(new, within: 1))
        shot("the app's own")
        try await waitUntilFetched(new)
        launch(keys)
        XCTAssertTrue(shows(new))
        shot("the reserve's")

        // Nothing of the first key any more.
        _ = try await ask("/test/offer?version=\(late)&kind=good")
        launch(keys)
        let isAskedAgain = try await waitUntilAsked("/app/ui/ios.list")
        XCTAssertTrue(isAskedAgain)
        try await Task.sleep(for: .seconds(4))
        asked = try await ask("/test/asked")
        XCTAssertFalse(asked.contains(".zip"), asked)
        launch(keys)
        XCTAssertTrue(shows(new))
    }
}

import XCTest

/// The uploads of `docs/plan.md` §8 (`PetalBook/UploadCheck.swift`), against `tools/uploads/server.mjs` in front of a
/// PetalBook server with a test account. Skipped unless `TEST_RUNNER_PB_UPLOAD_PASSWORD` is given to xcodebuild.
///
/// Leaving the app during an upload is not tested here: an app under a UI test is not paused in the background, so the
/// upload goes on as it would not for a person. `docs/packaged-web.md` says how to check that.
@MainActor final class UploadUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testPicture() throws { try upload("photo.jpg", as: "picture.jpg") }
    func testVideo() throws { try upload("clip.mp4", as: "video.mp4") }
    func testLargeFile() throws { try upload("large.bin", as: "large.bin") }

    private func upload(_ source: String, as name: String) throws {
        let environment = ProcessInfo.processInfo.environment
        let password = environment["PB_UPLOAD_PASSWORD"] ?? ""
        try XCTSkipIf(password.isEmpty, "no test account")
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-PBUpload", source, "-PBUploadAs", name,
                               "-PBUploadUser", environment["PB_UPLOAD_USER"] ?? "upload-test", "-PBUploadPassword", password]
        // A new install asks for the local network. The person whose device it is answers that.
        app.launch()
        let label = app.staticTexts["pb.upload"]
        var words = ""
        let deadline = Date.now.addingTimeInterval(960)
        while Date.now < deadline {
            words = label.exists ? String(label.label.dropFirst("upload ".count)) : ""
            if ["done", "failed", "hung", "page reloaded"].contains(words) || words.hasPrefix("not made") { break }
            usleep(500_000)
        }
        print("NOTE: \(name): \(words)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(words, "done", name)
    }
}

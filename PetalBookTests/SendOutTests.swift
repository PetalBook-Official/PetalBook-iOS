import Testing
import UIKit
import WebKit
@testable import PetalBook

/// `share.open`: what the page may send, and where the shell may fetch a file from.
@MainActor struct SendOutRulesTests {
    private static let at: [String: Any] = ["x": 10, "y": 20.5, "width": 44, "height": 40]

    @Test func whatIsSentIsRead() throws {
        let words = try #require(SendOut.read(["title": "Trip", "text": "Hello", "url": "https://notes.example/p/1", "at": Self.at]))
        #expect(words.title == "Trip")
        #expect(words.content == .words(text: "Hello", url: URL(string: "https://notes.example/p/1")!))
        #expect(words.at == CGRect(x: 10, y: 20.5, width: 44, height: 40))
        #expect(SendOut.read(["text": "a", "at": Self.at])?.content == .words(text: "a", url: nil))
        #expect(SendOut.read(["url": "http://a.example", "at": Self.at])?.content == .words(text: nil, url: URL(string: "http://a.example")!))
        let files = try #require(SendOut.read(["files": [["path": "/api/spaces/a/files/b%20c.png", "name": "b c.png"]], "at": Self.at]))
        #expect(files.content == .files([.init(url: URL(string: "petalbook://app/api/spaces/a/files/b%20c.png")!, name: "b c.png")]))
    }

    @Test func theLimitsAreKept() {
        let file: [String: Any] = ["path": "/api/spaces/a/files/b", "name": "b"]
        func reads(_ more: [String: Any]) -> Bool { SendOut.read(more.merging(["at": Self.at]) { own, _ in own }) != nil }
        #expect(reads(["text": String(repeating: "花", count: 50_000)]))
        #expect(reads(["title": String(repeating: "t", count: 300), "text": "a"]))
        #expect(reads(["url": "https://a.example/" + String(repeating: "a", count: 4096 - 18)]))
        #expect(reads(["files": Array(repeating: file, count: 20)]))
        #expect(!reads(["text": String(repeating: "a", count: 50_001)]))
        #expect(!reads(["title": String(repeating: "t", count: 301), "text": "a"]))
        #expect(!reads(["url": "https://a.example/" + String(repeating: "a", count: 4096 - 17)]))
        #expect(!reads(["files": Array(repeating: file, count: 21)]))
    }

    @Test func whatMakesNoSenseIsNotRead() {
        let file: [String: Any] = ["path": "/api/spaces/a/files/b", "name": "b"]
        let wrong: [[String: Any]] = [
            [:], ["title": "only"], ["text": ""], ["text": 1], ["title": 1, "text": "a"],
            ["url": "ftp://a.example"], ["url": "javascript:alert(1)"], ["url": "file:///etc/hosts"], ["url": "petalbook://app/"],
            ["url": "https://"], ["url": ""], ["url": "not an address"],
            ["files": []], ["files": [file], "text": "a"], ["files": [file], "url": "https://a.example"],
            ["files": [["path": "/api/spaces/a/files/b"]]], ["files": [["name": "b"]]], ["files": [["path": "/api/spaces/a/files/b", "name": ""]]],
            ["files": [["path": "https://elsewhere.example/a", "name": "a"]]], ["files": "a"],
            // Only a shell that lists `share.open.pdf` takes it.
            ["pdf": ["name": "a.pdf"]], ["pdf": ["name": "a.pdf"], "text": "a"],
        ]
        for payload in wrong {
            #expect(SendOut.read(payload.merging(["at": Self.at]) { own, _ in own }) == nil, "\(payload)")
        }
        for at: Any in [NSNull(), "here", ["x": 1, "y": 1, "width": 1], ["x": true, "y": 1, "width": 1, "height": 1],
                        ["x": Double.nan, "y": 1, "width": 1, "height": 1], ["x": 1, "y": 1, "width": -1, "height": 1]] {
            #expect(SendOut.read(["text": "a", "at": at]) == nil, "\(at)")
        }
        #expect(SendOut.read(["text": "a"]) == nil)
    }

    @Test(arguments: [
        "/api/spaces/s1/files/a.png",
        "/api/spaces/s1/files/assets/p/%E8%8A%B1.pdf",
        "/api/shared/s1/p1/files/assets/a.png",
        "/device/api/spaces/s1/files/a%20b.png",
        "/api/spaces/s1/export?page=p1&format=md",
        "/api/spaces/s1/export?page=p1&format=html",
        "/device/api/spaces/s1/export?page=a%20b%26c&format=md",
    ])
    func anAddressOfThisPlace(_ path: String) {
        #expect(SendOut.address(path)?.absoluteString == "petalbook://app" + path)
    }

    @Test(arguments: [
        "", "api/spaces/s/files/a", "https://elsewhere.example/api/spaces/s/files/a", "//elsewhere.example/api/spaces/s/files/a",
        "petalbook://app/api/spaces/s/files/a",
        "/", "/index.html", "/api/me", "/api/spaces/s", "/api/spaces/s/files", "/api/spaces/s/files/", "/api/spaces/s/pages/p",
        "/api/shared/s/p/files", "/api/shared/s/files/a", "/device/api/shared/s/p/files/a", "/device/local/api/spaces/s/files/a",
        "/api/app/session", "/oauth/token", "/api//spaces/s/files/a", "/api/spaces//files/a",
        "/api/spaces/s/files/../../me", "/api/spaces/s/files/%2e%2e/a", "/api/spaces/s/files/./a", "/api/spaces/s/files/a%2F..%2Fb",
        "/api/spaces/%2e%2e/files/a", "/api/spaces/s/files/a%00", "/api/spaces/s/files/a\\b", "/%61pi/spaces/s/files/a",
        "/api/spaces/s/files/a?x=1", "/api/spaces/s/files/a?", "/api/spaces/s/files/a#b", "/api/spaces/s/files/a b",
        "/api/spaces/s/export", "/api/spaces/s/export?page=p", "/api/spaces/s/export?page=&format=md",
        "/api/spaces/s/export?page=p&format=site", "/api/spaces/s/export?format=md&page=p", "/api/spaces/s/export?folder=&format=md",
        "/api/spaces/s/export?page=p&format=md&top=0", "/api/spaces/s/export?page=p&page=q&format=md", "/api/shared/s/p/export?page=p&format=md",
    ])
    func noOtherAddressIsFetched(_ path: String) {
        #expect(SendOut.address(path) == nil)
    }

    /// What a server or the engine answers in place of a file, and what an engine throws, in the contract's words.
    @Test func whyThereIsNoFile() {
        #expect(SendOut.refusal(status: 200) == nil)
        #expect(SendOut.refusal(status: 404) == .gone)
        #expect(SendOut.refusal(status: 413) == .tooLarge)
        #expect(SendOut.refusal(status: 507) == .diskFull)
        // Of the engine: a file it does not have on the device and cannot get now.
        #expect(SendOut.refusal(status: 503, body: Data(#"{"error":"not_cached"}"#.utf8)) == .offline)
        #expect(SendOut.refusal(status: 503, body: Data(#"{"error":"busy"}"#.utf8)) == .failed)
        #expect(SendOut.refusal(status: 401) == .failed)
        #expect(SendOut.refusal(Engine.Failure(.offline)) == .offline)
        #expect(SendOut.refusal(Engine.Failure(.diskFull)) == .diskFull)
        #expect(SendOut.refusal(Engine.Failure(.closed)) == .failed)
    }

    @Test(arguments: [("a.txt", "a.txt"), ("x/a.txt", "a.txt"), ("..", "file"), ("/", "file"), ("a\u{0}b\n.txt", "ab.txt"),
                      ("..\u{202E}txt.exe", "..txt.exe"),
                      ("a.exe\u{2028}b\u{2029}.txt", "a.exeb.txt")])
    func aNameStaysAFileName(_ name: String, _ kept: String) {
        #expect(SendOut.fileName(name) == kept)
    }

    /// The system refuses a name of more than 255 bytes, and the web counts characters.
    @Test func aLongNameIsCutAndKeepsItsEnding() {
        let name = SendOut.fileName(String(repeating: "花", count: 200) + ".pdf")
        #expect(name.utf8.count <= 255 && name.hasSuffix("花.pdf"))
    }

    @Test func whereTheSheetPoints() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let at = CGRect(x: 100, y: 200, width: 40, height: 20)
        #expect(SendOut.anchor(at, offset: .zero, scale: 1, in: bounds) == at)
        // The part in view is lower in the page, as with the keyboard up, or enlarged.
        #expect(SendOut.anchor(at, offset: CGPoint(x: 0, y: 150), scale: 1, in: bounds) == CGRect(x: 100, y: 50, width: 40, height: 20))
        #expect(SendOut.anchor(at, offset: CGPoint(x: 50, y: 0), scale: 2, in: bounds) == CGRect(x: 100, y: 400, width: 80, height: 40))
        // What is no longer on the screen: the nearest point of the window.
        let off = SendOut.anchor(CGRect(x: 900, y: -50, width: 10, height: 10), offset: .zero, scale: 1, in: bounds)
        #expect(bounds.contains(off) && off.width >= 1 && off.height >= 1)
    }
}

/// The folders the sheet's files lie in: kept after the sheet, for the other app may still read.
@MainActor @Suite struct SendFolderTests {
    private let temporary = URL.temporaryDirectory.appending(path: "send-tests-\(UUID().uuidString)")

    private func names() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []) }

    @Test func emptiedAtTheNextStartAndAfterADay() throws {
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let one = try SendFolder.make(in: temporary), other = temporary.appending(path: "other")
        try Data("a".utf8).write(to: one.appending(path: "a"))
        try Data("b".utf8).write(to: other)
        SendFolder.sweep(temporary, now: .now.addingTimeInterval(SendFolder.kept - 60))
        #expect(names() == [one.lastPathComponent, "other"])
        SendFolder.sweep(temporary, now: .now.addingTimeInterval(SendFolder.kept + 60))
        #expect(names() == ["other"])
        _ = try SendFolder.make(in: temporary)
        SendFolder.sweep(temporary, now: nil)
        #expect(names() == ["other"])
        #expect(SendFolder.kept == 86_400)
    }
}

/// The files are fetched by the app itself, with the page's session.
@MainActor @Suite(.serialized) final class SendFetchTests {
    private let folder = URL.temporaryDirectory.appending(path: "fetch-tests-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    isolated deinit { try? FileManager.default.removeItem(at: folder) }

    private let path = "/api/spaces/s/files/a.txt"
    private func address(_ path: String) -> URL { URL(string: "petalbook://app" + path)! }

    private func fetch(_ scheme: AppScheme, _ path: String, limit: Int = 1000) async -> (Result<Int, ShellBridge.Refusal>, Data?) {
        let file = folder.appending(path: UUID().uuidString)
        do {
            let size = try await scheme.fetch(address(path), to: file, limit: limit)
            return (.success(size), try? Data(contentsOf: file))
        } catch {
            return (.failure(error as? ShellBridge.Refusal ?? .unsupported), nil)
        }
    }

    @Test func theFileIsFetchedWithThePagesSession() async throws {
        let server = try await TestServer(cookie: "session=one; Path=/")
        server.set(path, .data(Data("content".utf8)))
        let scheme = AppScheme(server: server.url, files: folder)
        // The first answer gives the cookie, the second request has it.
        _ = await fetch(scheme, path)
        let (size, data) = await fetch(scheme, path)
        #expect(size == .success(7))
        #expect(data == Data("content".utf8))
        #expect(server.heads.last?.contains("Cookie: session=one") == true)
    }

    @Test func whyItWasNotFetched() async throws {
        let server = try await TestServer()
        let scheme = AppScheme(server: server.url, files: folder)
        #expect(await fetch(scheme, path).0 == .failure(.gone))
        server.set(path, .made { _ in (500, "", "no") })
        #expect(await fetch(scheme, path).0 == .failure(.failed))
        server.set("/api/spaces/s/files/b", .data(Data("b".utf8)))
        server.set(path, .redirect("/api/spaces/s/files/b"))
        #expect(await fetch(scheme, path).0 == .failure(.failed))
        #expect(!server.asked.contains("/api/spaces/s/files/b"))
        server.set(path, .dropped)
        #expect(await fetch(scheme, path).0 == .failure(.offline))
        server.set(path, .cut(Data("ha".utf8), of: 4))
        #expect(await fetch(scheme, path).0 == .failure(.offline))
        #expect(await fetch(AppScheme(server: URL(string: "http://127.0.0.1:9")!, files: folder), path).0 == .failure(.offline))
    }

    @Test func nothingBeyondTheLimit() async throws {
        let server = try await TestServer()
        server.set(path, .data(Data(repeating: 1, count: 100)))
        let scheme = AppScheme(server: server.url, files: folder)
        #expect(await fetch(scheme, path, limit: 100).0 == .success(100))
        #expect(await fetch(scheme, path, limit: 99).0 == .failure(.tooLarge))
    }

    @Test func thePlaceWithoutAnAccountAsksNoServer() async {
        let scheme = AppScheme(server: AppScheme.start, files: folder, place: .local)
        #expect(await fetch(scheme, path).0 == .failure(.denied))
    }
}

/// The call as the page makes it, up to the system's sheet.
@MainActor @Suite(.serialized) final class SendOutSheetTests {
    private let server: TestServer
    private let shell: ShellController
    private let window: UIWindow
    private var items: [Any] = []
    private let at: [String: Any] = ["x": 20, "y": 120, "width": 44, "height": 40]

    init() async throws {
        server = try await TestServer()
        var scene: UIWindowScene?
        try await eventually("a scene is in front") {
            scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            return scene != nil
        }
        window = UIWindow(windowScene: try #require(scene))
        shell = Shell.make(server: server.url)
        shell.page.webView.loadHTMLString("<meta name=viewport content='width=device-width, initial-scale=1'><title>sent</title>", baseURL: shell.page.addressToRetry)
        window.rootViewController = shell
        window.isHidden = false
        window.layoutIfNeeded()
        let web = shell.page.webView
        try await pageLoaded(web) { web.title == "sent" }
        // The new document's word ends what was asked before it. It has arrived once a later one is answered.
        _ = try await web.callAsyncJavaScript("try { await window.petalbookShell?.call('shell.info') } catch {}; return true", contentWorld: .page)
        shell.sheetLimit = .seconds(180)
        shell.makeSheet = { [unowned self] in
            items = $0
            return UIActivityViewController(activityItems: $0, applicationActivities: nil)
        }
    }

    isolated deinit {
        shell.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        SendFolder.sweep(.temporaryDirectory, now: nil)
    }

    private func share(_ payload: [String: Any]) async -> String {
        do {
            try await shell.bridge.share(payload.merging(["at": at]) { own, _ in own })
            return "open"
        } catch {
            return (error as? ShellBridge.Refusal)?.rawValue ?? "\(error)"
        }
    }

    private var sheet: UIActivityViewController? { shell.presentedViewController as? UIActivityViewController }
    private func folders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: URL.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix(SendFolder.prefix) }
    }

    private func close() async {
        await withCheckedContinuation { done in shell.dismiss(animated: false) { done.resume() } }
    }

    @Test func aTextAndALinkOpenTheSheet() async throws {
        let said = await share(["title": "Trip", "text": "Hello", "url": "https://notes.example/p/1"])
        #expect(said == "open", "\(said)")
        let sheet = try #require(sheet)
        #expect(items.count == 2)
        let first = try #require(items.first as? UIActivityItemSource)
        #expect(first.activityViewController(sheet, itemForActivityType: nil) as? String == "Hello")
        #expect(first.activityViewController?(sheet, subjectForActivityType: nil) == "Trip")
        #expect(items.last as? URL == URL(string: "https://notes.example/p/1"))
        // On a window with room the sheet is at what was pressed. On a narrow one the system places it itself.
        if window.traitCollection.horizontalSizeClass == .regular {
            let popover = try #require(sheet.popoverPresentationController)
            #expect(popover.sourceView === shell.page.webView)
            #expect(popover.sourceRect == CGRect(x: 20, y: 120, width: 44, height: 40))
        }
        await close()
    }

    @Test func theFilesAreFetchedAndStayAfterTheSheet() async throws {
        SendFolder.sweep(.temporaryDirectory, now: nil)
        server.set("/api/spaces/s/files/a.txt", .data(Data("a".utf8)))
        server.set("/api/spaces/s/export?page=p&format=md", .data(Data("# p".utf8)))
        let files = [["path": "/api/spaces/s/files/a.txt", "name": "same.txt"], ["path": "/api/spaces/s/export?page=p&format=md", "name": "same.txt"]]
        #expect(await share(["files": files]) == "open")
        #expect(sheet != nil)
        // Without a title the system is given the things themselves.
        let urls = items.compactMap { $0 as? URL }
        #expect(urls.map(\.lastPathComponent) == ["same.txt", "same.txt"])
        #expect(try urls.map { try String(contentsOf: $0, encoding: .utf8) } == ["a", "# p"])
        // The person closes it: nothing is said, and the files stay for the other app.
        await close()
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(folders().count == 1)
    }

    @Test func allFilesTogetherStayUnderTheLimit() async throws {
        SendFolder.sweep(.temporaryDirectory, now: nil)
        #expect(SendOut.mostBytes == 100 * 1024 * 1024)
        shell.bridge.shareLimit = 10
        server.set("/api/spaces/s/files/a", .data(Data(repeating: 1, count: 6)))
        let file = ["path": "/api/spaces/s/files/a", "name": "a"]
        #expect(await share(["files": [file, file]]) == "too_large")
        #expect(sheet == nil && folders().isEmpty)
    }

    @Test func aFileThatIsNotThereFailsTheWhole() async {
        SendFolder.sweep(.temporaryDirectory, now: nil)
        server.set("/api/spaces/s/files/a", .data(Data("a".utf8)))
        let files = [["path": "/api/spaces/s/files/a", "name": "a"], ["path": "/api/spaces/s/files/b", "name": "b"]]
        #expect(await share(["files": files]) == "gone")
        #expect(sheet == nil && folders().isEmpty)
    }

    @Test func aWindowThatIsNotInFrontShowsNothing() async {
        window.rootViewController = nil
        #expect(await share(["text": "a"]) == "denied")
        #expect(await share(["files": [["path": "/api/spaces/s/files/a", "name": "a"]]]) == "denied")
        #expect(server.asked.isEmpty)
    }

    @Test func whileSomethingElseIsOpenItFails() async throws {
        shell.present(UIViewController(), animated: false)
        #expect(await share(["text": "a"]) == "failed")
        await close()
    }

    /// The page that asked is gone: its sheet must not come over the next one.
    @Test func aNewDocumentEndsWhatIsBeingFetched() async throws {
        server.set("/api/spaces/s/files/a", .never)
        let asked = Task { await share(["files": [["path": "/api/spaces/s/files/a", "name": "a"]]]) }
        try await eventually("the server is asked") { !server.asked.isEmpty }
        shell.bridge.documentEnds()
        #expect(await asked.value == "failed")
        #expect(sheet == nil)
    }

    /// What is asked while something else is still going: the sheet waits for it, and this can happen meanwhile.
    private func sharedBehindADialog(_ payload: [String: Any], then happens: () async -> Void) async throws -> String {
        shell.present(UIViewController(), animated: false)
        let asked = Task { await share(payload) }
        if payload["files"] != nil {
            try await eventually("the server is asked") { !server.asked.isEmpty }
        }
        // Time to come to the wait for the dialog. The app gives that wait up by itself, with the same answer.
        try await Task.sleep(for: .milliseconds(300))
        await happens()
        await close()
        return await asked.value
    }

    private static let sent: [[String: Any]] = [["text": "a"], ["files": [["path": "/api/spaces/s/files/a", "name": "a"]]]]

    /// The window goes to the other place: the sheet of this one's page must not come over it.
    @Test(arguments: [0, 1]) func switchingThePlaceEndsWhatIsBeingSent(_ which: Int) async throws {
        SendFolder.sweep(.temporaryDirectory, now: nil)
        server.set("/api/spaces/s/files/a", .data(Data("a".utf8)))
        #expect(try await sharedBehindADialog(Self.sent[which]) { await shell.cover() } == "failed")
        #expect(sheet == nil && folders().isEmpty)
    }

    /// Whoever asked has signed out: nothing of theirs is shown.
    @Test(arguments: [0, 1]) func signingOutEndsWhatIsBeingSent(_ which: Int) async throws {
        SendFolder.sweep(.temporaryDirectory, now: nil)
        server.set("/api/spaces/s/files/a", .data(Data("a".utf8)))
        #expect(try await sharedBehindADialog(Self.sent[which]) { shell.page.scheme?.person += 1 } == "failed")
        #expect(sheet == nil && folders().isEmpty)
    }

    /// The old page goes on running while the other place comes: what it asks for then is refused.
    @Test func nothingIsSentOnceTheOtherPlaceComes() async {
        await shell.cover()
        #expect(await share(["text": "a"]) == "denied")
        #expect(await share(["files": [["path": "/api/spaces/s/files/a", "name": "a"]]]) == "denied")
        #expect(sheet == nil && server.asked.isEmpty)
    }

    /// Signing out does not wait for a download: it is given up there and then.
    @Test func signingOutEndsWhatIsBeingFetched() async throws {
        server.set("/api/spaces/s/files/a", .never)
        let asked = Task { await share(["files": [["path": "/api/spaces/s/files/a", "name": "a"]]]) }
        try await eventually("the server is asked") { !server.asked.isEmpty }
        shell.page.scheme?.person += 1
        #expect(await asked.value == "failed")
        #expect(sheet == nil)
    }

    @Test func theWebIsToldWhatCanBeSent() {
        for place in [PlaceKind.account, .local] {
            let calls = ShellBridge.listed(in: place, hasPlaces: true)
            #expect(calls.contains("share.open") && !calls.contains("share.open.pdf"))
        }
    }
}

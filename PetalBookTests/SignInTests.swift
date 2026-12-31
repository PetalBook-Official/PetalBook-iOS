import CryptoKit
import Foundation
import Testing
import UIKit
import WebKit
@testable import PetalBook

@MainActor private final class FakeSheet: SignInSheet {
    var shown: [URL] = []
    /// What the provider's way ends with, from the address that was opened.
    var answer: ((URL) -> SheetEnd)?
    private var waiting: CheckedContinuation<SheetEnd, Never>?
    var isOpen: Bool { waiting != nil }

    func show(_ url: URL, callback: URL, for limit: Duration) async -> SheetEnd {
        shown.append(url)
        if let answer { return answer(url) }
        return await withCheckedContinuation { waiting = $0 }
    }
    func close() { waiting?.resume(returning: .closed); waiting = nil }
}

@MainActor private final class FakeApple: AppleSheet {
    var nonces: [String] = []
    /// None: this device has no Apple Account.
    var answer: AppleEnd? = .notOpened
    var revoked: Set<String> = []
    private var waiting: CheckedContinuation<AppleEnd, Never>?
    var isOpen: Bool { waiting != nil }

    func show(nonce: String, for limit: Duration) async -> AppleEnd {
        nonces.append(nonce)
        if let answer { return answer }
        return await withCheckedContinuation { waiting = $0 }
    }
    func close() { waiting?.resume(returning: .closed); waiting = nil }
    func isRevoked(_ user: String) async -> Bool { revoked.contains(user) }
}

/// What a server does for the sign-in of an app, as far as it matters here.
private final class SignInServer: @unchecked Sendable {
    let http: TestServer
    private let lock = NSLock()
    private var count = 0
    private var given: [String: (Int, String)] = [:]
    private var user = "u1", device = "d1"

    init() async throws {
        http = try await TestServer(cookie: "seen=1; Path=/")
        for path in ["/api/app/signin", "/api/app/signin/code", "/api/app/signin/apple", "/api/app/signin/finish", "/api/app/session", "/api/session", "/api/account/links", "/oauth/token", "/oauth/revoke", "/api/logout", "/api/login"] {
            http.set(path, .made { [weak self] in self?.answer(path, $0) ?? (500, "", "") })
        }
    }

    func set(_ path: String, _ status: Int, _ body: String = "{}") { lock.withLock { given[path] = (status, body) } }
    func reset(_ path: String) { lock.withLock { given[path] = nil } }
    func person(_ user: String, _ device: String) { lock.withLock { (self.user, self.device) = (user, device) } }
    func heads(_ path: String) -> [String] { http.heads.filter { $0.hasPrefix("POST \(path) ") || $0.hasPrefix("GET \(path) ") } }

    private func answer(_ path: String, _ request: String) -> (Int, String, String) {
        lock.withLock {
            if let (status, body) = given[path] { return (status, "", body) }
            count += 1
            let cookie = "Set-Cookie: petalbook_session=\(path == "/api/app/session" ? "app" : "signin")\(count); Path=/; Max-Age=86400; HttpOnly\r\n"
            return switch path {
            case "/api/app/signin": (200, "", #"{"secret":"pbs_\#(count)","attempt":"at\#(count)","expires":"2026-12-25T00:00:00Z"}"#)
            case "/api/app/signin/finish":
                (200, "", #"{"device":{"id":"\#(device)","name":"iPhone"},"access_token":"a\#(count)","token_type":"Bearer","expires_in":600,"refresh_token":"r\#(count)"}"#)
            case "/oauth/token": (200, "", #"{"access_token":"a\#(count)","expires_in":600,"refresh_token":"r\#(count)"}"#)
            case "/api/account/links": (200, "", #"{"links":[{"id":"l1","slug":"apple","signin":true}],"providers":[]}"#)
            case "/api/session": (200, "", #"{"mode":"accounts","user":{"id":"\#(user)"}}"#)
            case "/api/app/session", "/api/app/signin/code", "/api/app/signin/apple", "/api/login": (path == "/api/login" ? 200 : 204, cookie, path == "/api/login" ? "{}" : "")
            default: (200, "", "{}")
            }
        }
    }
}

@MainActor struct SignInTests {
    /// An app with its page.
    @MainActor private final class App {
        let secrets: FakeSecrets
        let folder: URL
        let store: WKWebsiteDataStore
        let sheet = FakeSheet(), apple = FakeApple(), scheme: AppScheme, account: Account, signIn: SignIn, clearing: Clearing, web: WKWebView
        /// As in the app: the system puts the process of a page that is in no window to sleep, and then it answers nothing.
        private let window: UIWindow
        var told: [String?] = []
        var kept: Credentials { Credentials(secrets: secrets, name: "one", marker: folder.appending(path: "marker")) }

        /// `after`: the next start of that one.
        init(_ server: SignInServer, after: App? = nil, written: Duration = .seconds(60)) async throws {
            secrets = after?.secrets ?? FakeSecrets()
            folder = after?.folder ?? URL.temporaryDirectory.appending(path: UUID().uuidString)
            store = after?.store ?? .nonPersistent()
            try FileManager.default.createDirectory(at: folder.appending(path: "files"), withIntermediateDirectories: true)
            try Data("<!doctype html><title>x</title>".utf8).write(to: folder.appending(path: "files/index.html"))
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = store
            scheme = AppScheme(server: server.http.url, files: folder.appending(path: "files"), store: store)
            configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
            let app = AppServer(server.http.url, timeout: 60)
            account = Account(server: app, kept: Credentials(secrets: secrets, name: "one", marker: folder.appending(path: "marker")))
            clearing = Clearing(mark: folder.appending(path: "out"), store: store, temporary: folder.appending(path: "tmp"))
            clearing.written = written
            signIn = SignIn(server: app, account: account, scheme: scheme, sheet: sheet, apple: apple, clearing: clearing)
            // No sign-in is to fail because a request is slow.
            signIn.openLimit = .seconds(60)
            signIn.goOn(configuration.userContentController)
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100), configuration: configuration)
            window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(web)
            window.isHidden = false
            clearing.page = { [weak web] in web }
            signIn.changed = { [weak self] in self?.told.append($0) }
            web.load(URLRequest(url: AppScheme.start))
            try await pageLoaded(web)
        }

        isolated deinit { window.isHidden = true }

        func run(_ script: String) async throws -> String? { try await web.callAsyncJavaScript(script, contentWorld: .page) as? String }

        /// Returns once another page stands in place of this one, after all that runs with it.
        func reload() async throws {
            _ = try await run("window.old = true; return ''")
            web.reload()
            try await eventually("the page is loaded anew") { (try? await run("return String(!window.old && document.readyState === 'complete')")) == "true" }
        }

        /// The page signs in with a password.
        func enter() async throws {
            #expect(await signIn.begin()["result"] == "ok")
            _ = try await run("return String((await fetch('/api/login', { method: 'POST', body: '{}' })).status)")
        }
        func enterAndFinish() async throws {
            try await enter()
            #expect(await signIn.finish()["result"] == "done")
        }
    }

    private func result(_ reply: SignIn.Reply) -> String { [reply["result"], reply["code"]].compactMap { $0 }.joined(separator: " ") }

    /// The app starts with the pages of the device without an account.
    @Test func aSignOutThatWasCutOffGoesOnWithoutAPageAndEndsWithOne() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        #expect(app.account.isSignedIn)
        try app.clearing.begin(.butUnsent)
        app.clearing.page = { nil }
        var ended = 0
        app.signIn.signedOut = { ended += 1 }
        app.signIn.goOn(nil)
        #expect(ended == 1)
        try await eventually("the sign-out has taken the cookies") { app.clearing.isSignedOut }
        #expect(!app.account.isSignedIn)
        // What the page stored only a page clears.
        #expect(app.clearing.isUnderWay)
        let next = try await App(server, after: app, written: .milliseconds(10))
        try await eventually("the sign-out has ended") { !next.clearing.isUnderWay }
    }

    // MARK: Beginning and finishing

    @Test func aSignInFromBeginToEnd() async throws {
        let server = try await SignInServer(), app = try await App(server)
        #expect(await app.signIn.renew() == .ended)
        #expect(result(await app.signIn.begin()) == "ok")
        #expect(result(await app.signIn.begin()) == "ok")
        #expect(server.heads("/api/app/signin").count == 1)
        #expect(result(await app.signIn.finish()) == "failed signin_expired")
        try await app.enterAndFinish()
        let secret = try #require(server.heads("/api/login").first?.components(separatedBy: "\r\n").first { $0.hasPrefix("PetalBook-Signin: ") })
        let finish = try #require(server.heads("/api/app/signin/finish").first)
        #expect(finish.contains(secret) && finish.contains("Cookie: petalbook_session=signin"))
        #expect(try app.kept.device()?.user == "u1")
        #expect(app.scheme.cookies.session?.value.hasPrefix("app") == true)
        #expect(app.scheme.attempt == nil)
        try await eventually("the page is told who signed in") { !app.told.isEmpty }
        // Not twice.
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.told == ["u1"])
    }

    @Test func anotherIsBegunOnlyWhenThePageSaysSo() async throws {
        let server = try await SignInServer(), app = try await App(server)
        _ = await app.signIn.begin()
        let first = app.scheme.attempt
        #expect(result(await app.signIn.begin(again: true)) == "ok")
        #expect(app.scheme.attempt != nil && app.scheme.attempt != first)
        // The server forgot it, as the page's requests found.
        app.scheme.attempt = nil
        #expect(result(await app.signIn.begin()) == "ok")
        #expect(server.heads("/api/app/signin").count == 3)
    }

    @Test(arguments: [(500, "{}", "offline"), (429, #"{"error":"rate_limited"}"#, "offline"), (403, "<html>", "offline"),
                      (403, #"{"error":"app_refused"}"#, "refused app_refused"), (404, #"{"error":"not_found"}"#, "ended")])
    func noBegin(_ status: Int, _ body: String, _ answer: String) async throws {
        let server = try await SignInServer(), app = try await App(server)
        server.set("/api/app/signin", status, body)
        #expect(result(await app.signIn.begin()) == answer)
        #expect(result(await app.signIn.begin(again: true)) == answer)
        #expect(app.scheme.attempt == nil)
        // It is asked anew each time.
        server.reset("/api/app/signin")
        #expect(result(await app.signIn.begin()) == "ok")
    }

    /// A server that has no sign-in for apps: the page's own session is all there is.
    @Test func aServerWithoutASignInForApps() async throws {
        let server = try await SignInServer(), app = try await App(server)
        server.set("/api/app/signin", 404, #"{"error":"not_found"}"#)
        #expect(result(await app.signIn.begin()) == "ended")
        _ = try await app.run("return String((await fetch('/api/login', { method: 'POST', body: '{}' })).status)")
        #expect(result(await app.signIn.finish()) == "done")
        #expect(app.scheme.cookies.session?.value.hasPrefix("signin") == true)
    }

    @Test func whatIsStillNeeded() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enter()
        server.set("/api/app/signin/finish", 409, #"{"error":"signin_unfinished","message":"m","needs":"terms","layer":"site","termsUrl":"t","privacyUrl":"p","version":"3","secret":"no"}"#)
        #expect(await app.signIn.finish() == ["needs": "terms", "layer": "site", "termsUrl": "t", "privacyUrl": "p", "version": "3"])
        server.reset("/api/app/signin/finish")
        #expect(result(await app.signIn.finish()) == "done")
    }

    @Test(arguments: [(409, #"{"error":"device_limit"}"#, "failed device_limit"), (409, #"{"error":"signin_expired"}"#, "failed signin_expired"),
                      (403, #"{"error":"app_refused"}"#, "failed app_refused"), (403, #"{"error":"forbidden"}"#, "failed different_account"),
                      (500, "", "failed"), (200, "<html>", "failed")])
    func noFinish(_ status: Int, _ body: String, _ said: String) async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enter()
        server.set("/api/app/signin/finish", status, body)
        #expect(result(await app.signIn.finish()) == said)
        #expect(try app.kept.device() == nil)
        #expect(app.scheme.cookies.session?.value.hasPrefix("signin") == true)
    }

    /// The device has its credential, and only the page's session is missing: it is not finished a second time.
    @Test func aFinishThatIsCutOffGoesOn() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enter()
        server.set("/api/app/session", 500)
        #expect(result(await app.signIn.finish()) == "failed")
        server.reset("/api/app/session")
        #expect(result(await app.signIn.finish()) == "done")
        #expect(server.heads("/api/app/signin/finish").count == 1)
    }

    // MARK: Renewing

    @Test func renewing() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        let before = app.scheme.cookies.session?.value
        async let one = app.signIn.renew(), two = app.signIn.renew()
        #expect(await [one, two] == [.ok, .ok])
        #expect(app.scheme.cookies.session?.value != before)
        #expect(server.heads("/api/app/session").count == 2)
        server.set("/api/app/session", 503)
        #expect(await app.signIn.renew() == .offline)
        #expect(app.scheme.cookies.session != nil)
    }

    @Test func anotherStartIsStillSignedIn() async throws {
        let server = try await SignInServer(), first = try await App(server)
        try await first.enterAndFinish()
        let next = try await App(server, after: first)
        #expect(await next.signIn.renew() == .ok)
        #expect(server.heads("/oauth/token").count == 1)
        server.set("/oauth/token", 400, #"{"error":"invalid_grant","petalbook_reason":"device_signed_out"}"#)
        let last = try await App(server, after: next)
        #expect(await last.signIn.renew() == .ended)
        #expect(try last.kept.device()?.id == "d1")
    }

    // MARK: Signing out

    private static let fill = """
        localStorage.setItem('pb.space', 'x')
        localStorage.setItem('pb.capture.u1', 'typed')
        localStorage.setItem('pb.keep-asked.u1', '1')
        localStorage.setItem('pb.source.a', 'typed')
        localStorage.setItem('pb.note-sent.u1', '{}')
        localStorage.setItem('pb.todo-out.u1', '[{}]')
        localStorage.setItem('pb.shared.a', 'typed')
        localStorage.setItem('pb.draft2.a', JSON.stringify({ text: 'typed' }))
        localStorage.setItem('pb.draft2.b', JSON.stringify({ text: 'sent', confirmed: 'v1' }))
        sessionStorage.setItem('t', '1')
        """
    private static let left = "return Object.keys(localStorage).sort().join() + '|' + sessionStorage.length"
    private static let all = "pb.capture.u1,pb.draft2.a,pb.draft2.b,pb.keep-asked.u1,pb.note-sent.u1,pb.shared.a,pb.source.a,pb.space,pb.todo-out.u1|1"
    private static let unsent = "pb.capture.u1,pb.draft2.a,pb.keep-asked.u1,pb.note-sent.u1,pb.shared.a,pb.source.a,pb.todo-out.u1|0"

    @Test func signingOut() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        let file = app.folder.appending(path: "tmp/x/report.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        app.clearing.written = .milliseconds(10)
        try await app.signIn.signOut()
        // The sign-out itself does not wait long for the server.
        try await eventually("the server is asked to revoke") { !server.heads("/oauth/revoke").isEmpty }
        #expect(server.heads("/oauth/revoke").count == 1)
        #expect(app.scheme.cookies.storage.cookies == [])
        #expect(await app.store.httpCookieStore.allCookies().isEmpty)
        #expect(try await app.run(Self.left) == Self.unsent)
        #expect(!FileManager.default.fileExists(atPath: file.path()))
        #expect(try app.kept.device()?.refresh == nil)
        #expect(await app.signIn.renew() == .ended)
        try await eventually("the sign-out has ended and the page is told") { !app.clearing.isUnderWay && app.told.count >= 2 }
        // Neither is said twice.
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.heads("/oauth/revoke").count == 1)
        #expect(app.told == ["u1", nil])
    }

    /// The page has asked: with text that stays its storage is left as it is, without it nothing is.
    @Test(arguments: [true, false]) func whatThePageSaysStays(_ keep: Bool) async throws {
        let server = try await SignInServer(), app = try await App(server), bridge = ShellBridge()
        bridge.signIn = app.signIn
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        let file = app.folder.appending(path: "tmp/x/report.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        _ = try await bridge.answerOfAccount("account.signOut", ["keep": keep])
        #expect(try await app.run(Self.left) == (keep ? Self.all : "pb.keep-asked.u1|0"))
        #expect(await app.store.httpCookieStore.allCookies().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path()))
        #expect(await app.signIn.renew() == .ended)
        guard keep else { return }
        // The next start has nothing to do, and whoever comes next gets the text alone.
        app.clearing.giveUp()
        let next = try await App(server, after: app)
        #expect(try await next.run(Self.left)?.contains("pb.space") == true)
        server.person("u2", "d2")
        try await next.enterAndFinish()
        #expect(try await next.run(Self.left)?.contains("pb.space") == false)
        #expect(try await next.run(Self.left)?.contains("pb.capture.u1") == true)
    }

    @Test(arguments: [true, false], [true, false]) func aSignOutThatWasCutOffKeepsWhatWasSaid(_ keep: Bool, _ isSignedOut: Bool) async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        try app.clearing.begin(keep ? .nothing : .everything)
        if isSignedOut { app.clearing.signedOut() }
        let next = try await App(server, after: app)
        let left = try await next.run(Self.left) ?? ""
        #expect(left.contains("pb.space") == keep && left.contains("pb.draft2.b") == keep)
        // Somebody signed in since, and it may be theirs.
        #expect(left.contains("pb.capture.u1") == (keep || isSignedOut))
        #expect(await next.signIn.renew() == (isSignedOut ? .ok : .ended))
    }

    @Test(arguments: [true, false]) func anUnfinishedSignInTakesNothingStored(_ keep: Bool) async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        try await app.enter()
        _ = try await app.run(Self.fill)
        try await app.signIn.signOut(keep: keep)
        #expect(try await app.run(Self.left) == Self.all)
        #expect(await app.signIn.renew() == .ok)
    }

    @Test func signingOutWithoutAConnection() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        server.set("/oauth/revoke", 503)
        try await app.signIn.signOut()
        #expect(app.scheme.cookies.session == nil)
        #expect(try app.kept.toRevoke().count == 1)
        // Somebody signs in before the server was told: the two do not touch each other.
        try await app.enterAndFinish()
        server.reset("/oauth/revoke")
        // The first may still be the one that began with the sign-in, and was refused.
        for _ in 0..<2 { await app.account.revokeWaiting() }
        #expect(try app.kept.toRevoke().isEmpty)
        #expect(await app.signIn.renew() == .ok)
    }

    @Test func aKeychainThatRefusesKeepsThePersonSignedIn() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.secrets.refusesWrites = true
        await #expect(throws: (any Error).self) { try await app.signIn.signOut() }
        #expect(!app.clearing.isUnderWay)
        #expect(app.scheme.cookies.session != nil)
    }

    /// The app was ended right after the person had asked for it.
    @Test func aSignOutThatWasCutOffIsFinishedAtTheNextStart() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        try app.clearing.begin()
        let next = try await App(server, after: app)
        #expect(try await next.run("return String((await fetch('/api/session')).status)") == "200")
        #expect(server.heads("/api/session").last?.contains("petalbook_session") == false)
        #expect(try await next.run(Self.left)?.contains("pb.space") == false)
        #expect(await next.signIn.renew() == .ended)
        #expect(try next.kept.toRevoke().count == 1)
        #expect(await next.store.httpCookieStore.allCookies().allSatisfy { !Account.isSession($0) })
    }

    /// The keychain does not answer as the app goes on: the person stays signed in, and writes. That is not taken with the rest.
    @Test func whatIsTypedWhileASignOutCannotGoOnStays() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        try app.clearing.begin(.everything)
        app.secrets.refusesWrites = true
        let next = try await App(server, after: app)
        _ = try await next.run(Self.fill)
        app.secrets.refusesWrites = false
        let third = try await App(server, after: next)
        let left = try await third.run(Self.left) ?? ""
        #expect(left.contains("pb.capture.u1") && left.contains("pb.draft2.a") && !left.contains("pb.space"), "\(left)")
        #expect(await third.signIn.renew() == .ended)
    }

    /// Only the clearing was left. Whether somebody signed in since cannot be said, or their sign-in is over by now: what is
    /// typed stays.
    @Test(arguments: [true, false]) func textThatMayBeSomebodyElsesStays(_ isLocked: Bool) async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        try app.clearing.begin(.everything)
        app.clearing.signedOut()
        if isLocked { app.secrets.isLocked = true } else {
            var device = try #require(try app.kept.device())
            (device.refresh, device.ended) = (nil, .init(code: "signed_out"))
            try app.kept.save(device)
        }
        let next = try await App(server, after: app)
        let left = try await next.run(Self.left) ?? ""
        #expect(left.contains("pb.capture.u1") && !left.contains("pb.space"), "\(left)")
    }

    /// Only the clearing was left, and somebody had signed in again.
    @Test func whoSignedInSinceStaysSignedIn() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        try app.clearing.begin()
        app.clearing.signedOut()
        let next = try await App(server, after: app)
        #expect(await next.signIn.renew() == .ok)
    }

    @Test func anUnfinishedSignInIsLeftAlone() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        try await app.enter()
        #expect(await app.signIn.renew() == .ended)
        try await app.signIn.signOut()
        try await eventually("the server is asked to end the session") { !server.heads("/api/logout").isEmpty }
        // Not twice.
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.heads("/api/logout").count == 1)
        #expect(server.heads("/oauth/revoke").isEmpty)
        #expect(app.scheme.attempt == nil)
        #expect(await app.signIn.renew() == .ok)
    }

    @Test func somebodyElseTakesThePlaceOnlyAtTheEnd() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        let first = try app.kept.device()?.refresh
        server.person("u2", "d2")
        try await app.enter()
        #expect(try app.kept.device()?.refresh == first)
        #expect(result(await app.signIn.finish()) == "done")
        try await eventually("the server is asked to revoke") { !server.heads("/oauth/revoke").isEmpty }
        #expect(server.heads("/oauth/revoke").first?.contains("token=\(first!)&") == true)
        #expect(try app.kept.device()?.user == "u2")
        #expect(try await app.run(Self.left) == "pb.capture.u1,pb.draft2.a,pb.keep-asked.u1,pb.note-sent.u1,pb.shared.a,pb.source.a,pb.todo-out.u1|1")
        #expect(app.scheme.cookies.session?.value.hasPrefix("app") == true)
    }

    // MARK: A provider

    private static func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
    private static func back(_ url: URL, _ change: (inout [String: String]) -> Void = { _ in }) -> SheetEnd {
        let asked = query(url)
        var all = ["code": "c1", "state": asked["state"]!, "iss": asked["redirect_uri"]!.replacingOccurrences(of: "/app/callback/ios", with: "")]
        change(&all)
        return .back(URL(string: asked["redirect_uri"]! + "?" + AppServer.form(all.map { ($0, $1) }))!)
    }

    @Test func aProvider() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.sheet.answer = { Self.back($0) }
        #expect(result(await app.signIn.go(.init(provider: "acme", address: "a+b@example.com", invite: "i&1"))) == "signedIn")
        let asked = Self.query(try #require(app.sheet.shown.first)), origin = server.http.url.absoluteString
        #expect(app.sheet.shown[0].absoluteString.contains("login_hint=a%2Bb%40example.com&invite=i%261"))
        #expect(asked["client_id"] == "\(origin)/oauth/clients/ios" && asked["resource"] == "\(origin)/api/app" && asked["provider"] == "acme")
        #expect(asked["attempt"]?.hasPrefix("at") == true && asked["state"]?.count == 43)
        #expect(!app.sheet.shown[0].absoluteString.contains("pbs_"))
        let sent = try #require(server.heads("/api/app/signin/code").first)
        let body = try #require(try JSONSerialization.jsonObject(with: Data(sent.components(separatedBy: "\r\n\r\n")[1].utf8)) as? [String: String])
        let challenge = Data(SHA256.hash(data: Data(body["verifier"]!.utf8))).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        #expect(body["code"] == "c1" && challenge == asked["code_challenge"])
        #expect(result(await app.signIn.finish()) == "done")
    }

    @Test func answersThatAreNotTaken() async throws {
        let server = try await SignInServer(), app = try await App(server)
        let answers: [((URL) -> SheetEnd, String)] = [
            ({ Self.back($0) { $0["state"] = "another" } }, "failed"), ({ Self.back($0) { $0["state"] = nil } }, "failed"),
            ({ Self.back($0) { $0["iss"] = "https://elsewhere.example" } }, "failed"), ({ Self.back($0) { $0["iss"] = nil } }, "failed"),
            ({ Self.back($0) { $0["code"] = nil } }, "failed"),
            ({ _ in .back(URL(string: "https://elsewhere.example/app/callback/ios?code=1")!) }, "failed"),
            ({ Self.back($0) { $0["code"] = nil; $0["error"] = "not_allowed" } }, "failed not_allowed"),
            ({ Self.back($0) { $0["code"] = nil; $0["state"] = nil; $0["error"] = "expired" } }, "failed expired"),
            ({ _ in .closed }, "canceled"), ({ _ in .late }, "failed expired"), ({ _ in .notOpened }, "failed"),
        ]
        for (answer, said) in answers {
            app.sheet.answer = answer
            #expect(result(await app.signIn.go(.init(provider: "acme"))) == said)
        }
        #expect(server.heads("/api/app/signin/code").isEmpty)
        app.sheet.answer = { Self.back($0) }
        server.set("/api/app/signin/code", 409, #"{"error":"signin_failed","code":"join_waiting"}"#)
        #expect(result(await app.signIn.go(.init(provider: "acme"))) == "failed join_waiting")
        #expect(app.scheme.cookies.session == nil)
    }

    @Test func aNewOneEndsTheOneBefore() async throws {
        let server = try await SignInServer(), app = try await App(server)
        async let first = app.signIn.go(.init(provider: "acme"))
        try await eventually("the sheet is open") { app.sheet.isOpen }
        app.sheet.answer = { Self.back($0) }
        #expect(result(await app.signIn.go(.init(provider: "other"))) == "signedIn")
        #expect(result(await first) == "canceled")
    }

    @Test func aSheetThatDoesNotOpenInTime() async throws {
        let server = try await SignInServer(), app = try await App(server)
        server.http.set("/api/app/signin", .never)
        // The limit is what is tested, and the server says nothing.
        app.signIn.openLimit = .milliseconds(100)
        #expect(result(await app.signIn.go(.init(provider: "acme"))) == "failed")
        #expect(app.sheet.shown.isEmpty)
    }

    @Test func provingAnOrganizationLeavesTheSessionAsItIs() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        let before = app.scheme.cookies.session?.value
        app.sheet.answer = { Self.back($0) }
        for way in [SignIn.Way(provider: "acme", tenant: "org", isAgain: true), .init(provider: "acme", link: "ticket")] {
            #expect(result(await app.signIn.go(way)) == "signedIn")
        }
        let asked = server.heads("/api/app/signin").suffix(2)
        #expect(asked.allSatisfy { $0.contains("Authorization: Bearer a") })
        #expect(asked.first?.contains(#""tenant":"org""#) == true && asked.last?.contains(#""link":"ticket""#) == true)
        #expect(app.scheme.cookies.session?.value == before && app.scheme.attempt == nil)
    }

    @Test func theSamePersonAgain() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        let before = app.scheme.cookies.session?.value, refresh = try app.kept.device()?.refresh
        app.sheet.answer = { Self.back($0) }
        #expect(result(await app.signIn.go(.init(provider: "acme", isAgain: true))) == "signedIn")
        #expect(app.scheme.cookies.session?.value != before && app.scheme.cookies.session?.value.hasPrefix("app") == true)
        #expect(try app.kept.device()?.refresh != refresh)
        #expect(try app.kept.toRevoke().isEmpty)
        server.set("/api/app/signin/finish", 403, #"{"error":"forbidden"}"#)
        #expect(result(await app.signIn.go(.init(provider: "acme", isAgain: true))) == "failed different_account")
        #expect(app.scheme.cookies.session?.value.hasPrefix("app") == true)
    }

    // MARK: Apple's own sheet

    private static let person = AppleAnswer(user: "001.a", token: "t.o.k", code: "c9", name: "Ann Lee")
    private static let native = SignIn.Way(provider: "apple", invite: "i1", isNative: true)

    private func sent(_ server: SignInServer) throws -> [String: String] {
        let head = try #require(server.heads("/api/app/signin/apple").last)
        return try #require(try JSONSerialization.jsonObject(with: Data(head.components(separatedBy: "\r\n\r\n")[1].utf8)) as? [String: String])
    }

    /// The server makes the same one: Core's `docs/api.md`.
    @Test func theNonceIsMadeFromTheSecret() {
        #expect(AppleAnswer.nonce("pbs_test") == "4d26073c13d5dc118a3f60c6b11d0f41cf1bca69dd7379253ccc1f98595c6bd6")
    }

    @Test func aNameIsOnlySentWhenThereIsOne() {
        #expect(AppleAnswer.text(nil) == nil && AppleAnswer.text(PersonNameComponents()) == nil)
        #expect(AppleAnswer.text(PersonNameComponents(givenName: "Ann", familyName: "Lee"))?.contains("Ann") == true)
    }

    @Test func applesOwnSheet() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.apple.answer = .back(Self.person)
        #expect(result(await app.signIn.go(Self.native)) == "signedIn")
        #expect(app.sheet.shown.isEmpty && server.heads("/api/app/signin/code").isEmpty)
        #expect(try sent(server) == ["provider": "apple", "identityToken": "t.o.k", "code": "c9", "name": "Ann Lee", "invite": "i1"])
        let line = try #require(server.heads("/api/app/signin/apple").first?.components(separatedBy: "\r\n").first { $0.hasPrefix("PetalBook-Signin: ") })
        #expect(app.apple.nonces == [AppleAnswer.nonce(String(line.dropFirst("PetalBook-Signin: ".count)))])
        #expect(result(await app.signIn.finish()) == "done")
        #expect(app.account.apple?.provider == "apple" && app.account.apple?.user == "001.a")
        try await eventually("the link to Apple is noted") { app.account.apple?.link == "l1" }
    }

    /// Apple gives the name once, and the server may not have taken it then.
    @Test func aNameThatDidNotArriveIsSentTheNextTime() async throws {
        let server = try await SignInServer(), first = try await App(server)
        first.apple.answer = .back(Self.person)
        server.set("/api/app/signin/apple", 409, #"{"error":"signin_failed","code":"provider_unavailable"}"#)
        #expect(result(await first.signIn.go(Self.native)) == "failed provider_unavailable")
        server.reset("/api/app/signin/apple")
        let app = try await App(server, after: first)
        for (user, name) in [("002.b", nil), ("001.a", "Ann Lee"), ("001.a", nil)] as [(String, String?)] {
            app.apple.answer = .back(AppleAnswer(user: user, token: "t.o.k", code: "c9"))
            #expect(result(await app.signIn.go(Self.native)) == "signedIn")
            #expect(try sent(server)["name"] == name)
        }
    }

    @Test func aSignOutForgetsTheName() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.apple.answer = .back(Self.person)
        server.set("/api/app/signin/apple", 503)
        #expect(result(await app.signIn.go(Self.native)) == "failed")
        #expect(try app.kept.appleName(of: "001.a") == "Ann Lee")
        try await app.signIn.signOut()
        #expect(try app.kept.appleName(of: "001.a") == nil)
    }

    /// No Apple Account on the device, or a build that may not ask: Apple's page in the other sheet, in the same sign-in.
    @Test func withoutApplesSheetTheOtherOneOpens() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.sheet.answer = { Self.back($0) }
        #expect(result(await app.signIn.go(Self.native)) == "signedIn")
        #expect(app.sheet.shown.count == 1 && server.heads("/api/app/signin").count == 1 && server.heads("/api/app/signin/apple").isEmpty)
        #expect(result(await app.signIn.finish()) == "done")
        #expect(app.account.apple == nil)
    }

    @Test func whatApplesSheetEndsWithIsSaidAndNotTriedAgain() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.sheet.answer = { Self.back($0) }
        for (end, said) in [(AppleEnd.closed, "canceled"), (.late, "failed expired")] {
            app.apple.answer = end
            #expect(result(await app.signIn.go(Self.native)) == said)
        }
        #expect(server.heads("/api/app/signin/apple").isEmpty)
        app.apple.answer = .back(Self.person)
        for (status, body, said) in [(409, #"{"error":"signin_failed","code":"join_waiting"}"#, "failed join_waiting"),
                                     (409, #"{"error":"signin_expired"}"#, "failed expired"), (500, "", "failed")] {
            server.set("/api/app/signin/apple", status, body)
            #expect(result(await app.signIn.go(Self.native)) == said)
        }
        #expect(app.sheet.shown.isEmpty && app.scheme.cookies.session == nil)
    }

    @Test func aNewOneAndASignOutEndApplesSheet() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.apple.answer = nil
        async let first = app.signIn.go(Self.native)
        try await eventually("Apple's sheet is open") { app.apple.isOpen }
        app.sheet.answer = { Self.back($0) }
        #expect(result(await app.signIn.go(.init(provider: "acme"))) == "signedIn")
        #expect(result(await first) == "canceled")
        async let second = app.signIn.go(Self.native)
        try await eventually("Apple's sheet is open again") { app.apple.isOpen }
        try await app.signIn.signOut()
        #expect(result(await second) == "canceled")
        #expect(server.heads("/api/app/signin/apple").isEmpty)
    }

    @Test func provingAndLinkingInApplesSheet() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.apple.answer = .back(Self.person)
        #expect(result(await app.signIn.go(.init(provider: "apple", link: "ticket", isNative: true))) == "signedIn")
        // Only linked: the device did not sign in with it.
        #expect(app.account.apple == nil)
        #expect(result(await app.signIn.go(.init(provider: "apple", isAgain: true, isNative: true))) == "signedIn")
        #expect(app.account.apple?.user == "001.a")
        // An organization's is never Apple's.
        app.sheet.answer = { Self.back($0) }
        #expect(result(await app.signIn.go(.init(provider: "acme", tenant: "org", isAgain: true, isNative: true))) == "signedIn")
        #expect(app.sheet.shown.count == 1 && app.apple.nonces.count == 2)
        // Another way in takes its place.
        try await app.enterAndFinish()
        #expect(app.account.apple == nil)
    }

    /// Somebody who came in with Apple, went back, and signed in with a password in the same sign-in.
    @Test func anotherWayInTheSameSignInIsNotApples() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.apple.answer = .back(Self.person)
        #expect(result(await app.signIn.go(Self.native)) == "signedIn")
        try await app.enterAndFinish()
        #expect(app.account.apple == nil)
    }

    private func signedInWithApple(_ server: SignInServer) async throws -> App {
        let app = try await App(server)
        app.apple.answer = .back(Self.person)
        #expect(result(await app.signIn.go(Self.native)) == "signedIn")
        #expect(result(await app.signIn.finish()) == "done")
        try await eventually("the link to Apple is noted") { app.account.apple?.link == "l1" }
        _ = try await app.run(Self.fill)
        return app
    }

    /// The person ended it at Apple. The server may know (`isEnded`), or not yet.
    @Test(arguments: [true, false]) func whatApplesSettingsEnd(_ isEnded: Bool) async throws {
        let server = try await SignInServer(), app = try await signedInWithApple(server)
        await app.signIn.askApple()
        #expect(app.account.isSignedIn && server.heads("/api/account/links").count == 1)
        app.apple.revoked = ["001.a"]
        if isEnded {
            server.set("/api/app/session", 401, #"{"error":"token_revoked"}"#)
            server.set("/oauth/token", 400, #"{"error":"invalid_grant","petalbook_reason":"device_signed_out"}"#)
        }
        await app.signIn.askApple()
        #expect(!app.account.isSignedIn && app.account.apple == nil && app.scheme.cookies.session == nil)
        // Text that no server has stays.
        #expect(try await app.run(Self.left) == Self.unsent)
        try await eventually("the page is told that nobody is signed in") { app.told.last == .some(nil) }
        let told = app.told.count
        await app.signIn.askApple()
        #expect(app.told.count == told)
    }

    /// The server tells Apple when the person removes Apple in PetalBook. They stay signed in, as with every other provider.
    @Test(arguments: [#"{"links":[{"id":"l1","slug":"apple","signin":false},{"id":"l3","slug":"google","signin":true}]}"#,
                      // Another Apple Account in its place.
                      #"{"links":[{"id":"l2","slug":"apple","signin":true}]}"#])
    func removingAppleInPetalBookSignsNobodyOut(_ links: String) async throws {
        let server = try await SignInServer(), app = try await signedInWithApple(server)
        app.apple.revoked = ["001.a"]
        server.set("/api/account/links", 200, links)
        await app.signIn.askApple()
        #expect(app.account.isSignedIn && app.account.apple == nil)
        #expect(await app.signIn.renew() == .ok)
    }

    @Test(arguments: ["/api/app/session", "/api/account/links"]) func withoutTheServersAnswerNobodyIsSignedOut(_ path: String) async throws {
        let server = try await SignInServer(), app = try await signedInWithApple(server)
        app.apple.revoked = ["001.a"]
        server.set(path, 503)
        await app.signIn.askApple()
        #expect(app.account.isSignedIn && app.account.apple != nil)
        server.reset(path)
        await app.signIn.askApple()
        #expect(!app.account.isSignedIn)
    }

    /// Whoever is about to sign in, as while the code is in their mail, is not taken out of it.
    @Test func applesNoticeWaitsForASignInThatIsOpen() async throws {
        let server = try await SignInServer(), app = try await signedInWithApple(server)
        app.apple.revoked = ["001.a"]
        #expect(result(await app.signIn.begin()) == "ok")
        await app.signIn.askApple()
        #expect(app.scheme.attempt != nil && app.account.isSignedIn && server.heads("/api/account/links").count == 1)
    }

    // MARK: Two things at once, and answers that do not come

    /// Lets the server answer the end of a sign-in only after `work`.
    private func whileFinishing(_ server: SignInServer, _ ask: @escaping @MainActor () async -> SignIn.Reply, _ work: () async throws -> Void) async throws -> SignIn.Reply {
        let gate = DispatchSemaphore(value: 0), before = server.heads("/api/app/signin/finish").count
        server.http.set("/api/app/signin/finish", .late(gate, #"{"device":{"id":"d1","name":"iPhone"},"access_token":"late","expires_in":600,"refresh_token":"late"}"#))
        let reply = Task { await ask() }
        try await eventually("the server is asked to finish") { server.heads("/api/app/signin/finish").count > before }
        try await work()
        gate.signal()
        return await reply.value
    }

    @Test func aSignOutIsNotUndoneByASignInThatEndsLater() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.sheet.answer = { Self.back($0) }
        let reply = try await whileFinishing(server, { await app.signIn.go(.init(provider: "acme", isAgain: true)) }) { try await app.signIn.signOut() }
        #expect(reply["result"] != "signedIn")
        try await eventually("the late token is revoked") { server.heads("/oauth/revoke").contains { $0.contains("token=late&") } }
        #expect(try app.kept.device()?.refresh == nil)
        #expect(await app.signIn.renew() == .ended)
    }

    @Test func aSignInThatWasLeftDoesNotTakeThePlace() async throws {
        let server = try await SignInServer(), app = try await App(server)
        server.person("u0", "d0")
        try await app.enterAndFinish()
        let refresh = try app.kept.device()?.refresh
        try await app.enter()
        let reply = try await whileFinishing(server, { await app.signIn.finish() }) { try await app.signIn.signOut() }
        #expect(result(reply) == "failed signin_expired")
        #expect(try app.kept.device()?.refresh == refresh)
        try await eventually("the late token is revoked") { server.heads("/oauth/revoke").contains { $0.contains("token=late&") } }
        #expect(await app.signIn.renew() == .ok)
    }

    @Test func aRenewalWaitsForTheSignInThatIsEnding() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.sheet.answer = { Self.back($0) }
        var renewed: Task<SignIn.Answer, Never>?
        let sessions = server.heads("/api/app/session").count
        let reply = try await whileFinishing(server, { await app.signIn.go(.init(provider: "acme", isAgain: true)) }) {
            renewed = Task { await app.signIn.renew() }
            // So that the renewal is asked for before the sign-in ends.
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(result(reply) == "signedIn")
        #expect(await renewed?.value == .ok)
        #expect(server.heads("/api/app/session").dropFirst(sessions).allSatisfy { $0.contains("Bearer late") })
    }

    /// The server may have ended the credential before it, so that is not tried until the answer is there.
    @Test func anAnswerThatWasLostIsAskedForAgain() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.sheet.answer = { Self.back($0) }
        server.http.set("/api/app/signin/finish", .dropped)
        #expect(result(await app.signIn.go(.init(provider: "acme", isAgain: true))) == "failed")
        let refresh = try app.kept.device()?.refresh, sessions = server.heads("/api/app/session").count
        #expect(await app.signIn.renew() == .offline)
        #expect(server.heads("/api/app/session").count == sessions && server.heads("/oauth/token").isEmpty)
        server.http.set("/api/app/signin/finish", .made { _ in (200, "", #"{"device":{"id":"d1","name":"iPhone"},"access_token":"late","expires_in":600,"refresh_token":"late"}"#) })
        #expect(await app.signIn.renew() == .ok)
        #expect(try app.kept.device()?.refresh == "late" && refresh != "late")
    }

    @Test(arguments: [(302, ""), (403, "<html>"), (429, #"{"error":"rate_limited"}"#), (200, "<html>")])
    func whatIsNotTheServersWordIsAskedForAgain(_ status: Int, _ body: String) async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.sheet.answer = { Self.back($0) }
        server.set("/api/app/signin/finish", status, body)
        #expect(result(await app.signIn.go(.init(provider: "acme", isAgain: true))) == "failed")
        #expect(await app.signIn.renew() == .offline)
        #expect(server.heads("/oauth/token").isEmpty)
        server.reset("/api/app/signin/finish")
        #expect(await app.signIn.renew() == .ok)
    }

    /// The one before is stored while the next one begins, and that must not look like a sign-out.
    @Test func provingAgainAfterALostAnswer() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        app.sheet.answer = { Self.back($0) }
        server.http.set("/api/app/signin/finish", .dropped)
        #expect(result(await app.signIn.go(.init(provider: "acme", isAgain: true))) == "failed")
        let gate = DispatchSemaphore(value: 1)
        server.http.set("/api/app/signin/finish", .late(gate, #"{"device":{"id":"d1","name":"iPhone"},"access_token":"late","expires_in":600,"refresh_token":"late"}"#))
        #expect(result(await app.signIn.go(.init(provider: "acme", isAgain: true))) == "signedIn")
        #expect(server.heads("/api/app/signin").last?.contains("Bearer late") == true)
        #expect(try app.kept.device()?.refresh == "late" && app.kept.toRevoke().isEmpty)
        #expect(server.heads("/oauth/revoke").isEmpty)
        #expect(await app.signIn.renew() == .ok)
    }

    /// The server still has the device of the sign-in before, as it was not told of its end.
    @Test func aSignInThatWasLeftSignsNobodyIn() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        server.set("/oauth/revoke", 503)
        try await app.signIn.signOut()
        try await app.enter()
        _ = try await whileFinishing(server, { await app.signIn.finish() }) { try await app.signIn.signOut() }
        #expect(try app.kept.device()?.refresh == nil && app.kept.toRevoke().contains("late"))
        #expect(await app.signIn.renew() == .ended)
    }

    @Test func aProviderAfterTheServerForgotTheSignIn() async throws {
        let server = try await SignInServer(), app = try await App(server)
        let ends: [(URL) -> SheetEnd] = [{ _ in .closed }, { Self.back($0) { $0["code"] = nil; $0["state"] = nil; $0["error"] = "expired" } }]
        for (count, end) in ends.enumerated() {
            app.sheet.answer = end
            _ = await app.signIn.go(.init(provider: "acme"))
            #expect(server.heads("/api/app/signin").count == count + 1)
        }
        app.sheet.answer = { Self.back($0) }
        server.set("/api/app/signin/code", 409, #"{"error":"signin_expired"}"#)
        #expect(result(await app.signIn.go(.init(provider: "acme"))) == "failed expired")
        server.reset("/api/app/signin/code")
        #expect(result(await app.signIn.go(.init(provider: "acme"))) == "signedIn")
        #expect(server.heads("/api/app/signin").count == 4)
        // Somebody is in it now: closing another sheet does not take them out.
        app.sheet.answer = { _ in .closed }
        _ = await app.signIn.go(.init(provider: "acme"))
        #expect(result(await app.signIn.finish()) == "done")
    }

    @Test func theCredentialIsStoredBeforeItIsUsed() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enter()
        let gate = DispatchSemaphore(value: 0)
        server.http.set("/api/session", .never)
        server.http.set("/api/app/session", .late(gate, "", 500))
        let reply = Task { await app.signIn.finish() }
        try await eventually("the session is asked for") { !server.heads("/api/app/session").isEmpty }
        #expect(try app.kept.device()?.refresh != nil)
        gate.signal()
        #expect(result(await reply.value) == "failed")
    }

    /// The device is signed in: a renewal gives the page what the end of the sign-in could not.
    @Test func aRenewalAfterAnEndWithoutASession() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enter()
        server.set("/api/app/session", 503)
        #expect(result(await app.signIn.finish()) == "failed")
        #expect(await app.signIn.renew() == .offline)
        server.reset("/api/app/session")
        #expect(await app.signIn.renew() == .ok)
        #expect(result(await app.signIn.finish()) == "done")
    }

    /// Without a sign-out between the two.
    @Test func whatIsFetchedForThePersonBeforeIsNotOfferedToTheNext() async throws {
        let server = try await SignInServer(), app = try await App(server), gate = DispatchSemaphore(value: 0)
        try await app.enterAndFinish()
        let file = app.folder.appending(path: "tmp/x/report.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        server.http.set("/api/big", .late(gate, "x"))
        let fetched = Task { try await app.scheme.download(URL(string: "/api/big", relativeTo: AppScheme.start)!.absoluteURL) }
        try await eventually("the file is asked for") { !server.heads("/api/big").isEmpty }
        server.person("u2", "d2")
        try await app.enterAndFinish()
        gate.signal()
        await #expect(throws: CancellationError.self) { try await fetched.value }
        #expect(!FileManager.default.fileExists(atPath: file.path()))
    }

    /// The page could not clear what it stored: that is not taken for done.
    @Test func aClearingThatFailedIsDoneAtTheNextStart() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.clearing.written = .milliseconds(10)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        _ = try await app.web.callAsyncJavaScript("Storage.prototype.removeItem = () => { throw new Error('gone') }", contentWorld: .defaultClient)
        server.person("u2", "d2")
        try await app.enterAndFinish()
        // Time for the failed clearing to be noted as done, which must not happen.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await app.run(Self.left)?.contains("pb.space") == true)
        #expect(app.account.leftover == "u1")
        let file = app.folder.appending(path: "tmp/x/report.pdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        let next = try await App(server, after: app, written: .milliseconds(10))
        #expect(!FileManager.default.fileExists(atPath: file.path()))
        // What is still on its way is for the one before.
        #expect(next.scheme.person == 1)
        #expect(try await next.run(Self.left)?.contains("pb.space") == false)
        try await eventually("nothing of the one before is left") { next.account.leftover == nil }
    }

    @Test func aSignOutWhoseClearingFailedGoesOnAtTheNextStart() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.clearing.written = .milliseconds(10)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        _ = try await app.web.callAsyncJavaScript("Storage.prototype.removeItem = () => { throw new Error('gone') }", contentWorld: .defaultClient)
        try await app.signIn.signOut(keep: false)
        // Time for the mark to go, which it must not.
        try await Task.sleep(for: .milliseconds(300))
        #expect(app.clearing.isUnderWay && app.clearing.isSignedOut)
        let next = try await App(server, after: app, written: .milliseconds(10))
        #expect(try await next.run(Self.left) == "app.cleared,pb.keep-asked.u1|0")
        try await eventually("the sign-out has ended") { !next.clearing.isUnderWay }
    }

    @Test func whatSomebodyElseLeftIsClearedAtTheNextStart() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        _ = try await app.run(Self.fill)
        server.person("u2", "d2")
        try await app.enter()
        server.set("/api/app/session", 500)
        #expect(result(await app.signIn.finish()) == "failed")
        server.reset("/api/app/session")
        let next = try await App(server, after: app)
        #expect(try await next.run(Self.left)?.contains("pb.space") == false)
        #expect(try await next.run(Self.left)?.contains("pb.capture.u1") == true)
        #expect(await next.signIn.renew() == .ok)
        // Only before the first page.
        _ = try await next.run("localStorage.setItem('pb.space', 'mine')")
        try await next.reload()
        #expect(try await next.run("return localStorage.getItem('pb.space')") == "mine")
        // Nor after a sign-out in the same run.
        try await next.signIn.signOut()
        _ = try await next.run("localStorage.setItem('pb.space', 'the next')")
        try await next.reload()
        #expect(try await next.run("return localStorage.getItem('pb.space')") == "the next")
    }

    /// The server restarted while the person was between.
    @Test func leavingAForgottenSignInKeepsWhoWasThere() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        try await app.enter()
        app.scheme.attempt = nil
        try await app.signIn.signOut()
        #expect(server.heads("/oauth/revoke").isEmpty)
        #expect(await app.signIn.renew() == .ok)
    }

    @Test func aServerThatSaysNothingHoldsNothingUp() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        server.http.set("/oauth/revoke", .never)
        let leaving = Task { try await app.signIn.signOut() }
        var looked = ContinuousClock.now, gap = Duration.zero
        try await eventually("the sign-out has taken the cookies") {
            gap = ContinuousClock.now - looked
            looked = ContinuousClock.now
            return app.scheme.cookies.session == nil && app.clearing.isSignedOut
        }
        try await leaving.value
        // The two seconds that the server is given come after that, not before. On a machine that looked too late this is not known.
        #expect(ContinuousClock.now - looked > .seconds(1) || gap > .milliseconds(500))
        #expect(try app.kept.toRevoke().count == 1)
    }

    @Test func theMarkOfTheNextSignOutStays() async throws {
        let server = try await SignInServer(), app = try await App(server)
        app.clearing.written = .milliseconds(50)
        try app.clearing.begin()
        app.clearing.end()
        try app.clearing.begin()
        // Past the time after which the mark of the one before would go.
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.clearing.isUnderWay)
    }

    @Test func theFirstStartAfterAnInstallRevokesWhatIsThere() async throws {
        let server = try await SignInServer(), app = try await App(server)
        try await app.enterAndFinish()
        try FileManager.default.removeItem(at: app.folder.appending(path: "marker"))
        let next = try await App(server, after: app)
        next.signIn.wake()
        try await eventually("what was there is revoked") { server.heads("/oauth/revoke").count == 1 }
        #expect(await next.signIn.renew() == .ended)
    }

    // MARK: The bridge

    @Test func theCapabilitiesOfASignOut() {
        let calls = ShellBridge.listed(in: .account, hasPlaces: false)
        #expect(calls.contains("account.signOut.everything") == EngineKeeper.isOn)
        #expect(!ShellBridge.listed(in: .local, hasPlaces: false).contains("account.signOut.everything"))
        #expect(calls.contains("account.signOut.leave") == EngineKeeper.isOn)
        #expect(!ShellBridge.listed(in: .local, hasPlaces: false).contains("account.signOut.leave"))
    }

    /// The page hears the word as it is: from a sign-out and from `places.open`.
    @Test func newerGoesToThePage() {
        #expect(ShellBridge.refusal(EngineKeeper.Refusal.newer) == .newer)
        #expect(ShellBridge.refusal(Engine.Failure(.newer)) == .newer)
        #expect(ShellBridge.refusal(Engine.Failure(.failed)) == .failed)
    }

    @Test func whatThePageMayAsk() async throws {
        let server = try await SignInServer(), app = try await App(server), bridge = ShellBridge()
        do {
            _ = try await bridge.answerOfAccount("account.renew", [:])
            Issue.record("answered without a sign-in")
        } catch { #expect(error as? ShellBridge.Refusal == .unsupported) }
        bridge.signIn = app.signIn
        for (name, payload) in [("signin.external", [:]), ("signin.external", ["provider": 1]), ("signin.external", ["provider": ""]), ("signin.external", ["provider": "apple", "native": 1]),
                                ("account.reauthenticate", ["tenant": "x"]), ("account.signIn", ["again": "yes"]), ("account.signOut", ["keep": 1]), ("account.signOut", ["everything": true]), ("account.signOut", ["changes": "send", "everything": true]), ("account.signOut", ["changes": "export", "everything": true]), ("account.signOut", ["changes": "discard", "everything": 1]), ("account.signOut", ["changes": "everything"]), ("account.signOut", ["changes": "leave", "everything": true]), ("unsent.changed", ["count": -1]),
                                ("unsent.changed", ["count": true])] as [(String, [String: Any])] {
            do {
                _ = try await bridge.answerOfAccount(name, payload)
                Issue.record("\(name) \(payload) was taken")
            } catch { #expect(error as? ShellBridge.Refusal == .denied) }
        }
        _ = try await bridge.answerOfAccount("unsent.changed", ["count": 2])
        #expect(app.signIn.unsent == 2)
        let begun = try await bridge.answerOfAccount("account.signIn", [:]) as? [String: String]
        #expect(begun == ["result": "ok"])
        // A word for another sheet than Apple's is of a later version, and the web's sheet is right for it.
        app.apple.answer = .back(Self.person)
        app.sheet.answer = { Self.back($0) }
        for native in ["apple", "other"] {
            #expect(try await bridge.answerOfAccount("signin.external", ["provider": "apple", "native": native]) as? [String: String] == ["result": "signedIn"])
        }
        #expect(app.apple.nonces.count == 1 && app.sheet.shown.count == 1)
    }
}

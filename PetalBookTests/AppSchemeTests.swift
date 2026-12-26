import Foundation
import Testing
import WebKit
@testable import PetalBook

@MainActor struct AppSchemeTests {
    private let server = URL(string: "https://notes.example")!

    @Test(arguments: [
        ("petalbook://app/", AppScheme.Route.file("/")),
        ("petalbook://app/s/abc", .file("/s/abc")),
        ("petalbook://app/assets/a.js", .file("/assets/a.js")),
        ("petalbook://app/api/me?x=1", .server),
        ("petalbook://app/apis", .file("/apis")),
        ("petalbook://app/assets/%2e%2e/%2e%2e/Info.plist", .none),
        ("petalbook://app/api/%2e%2e/x", .none),
        // The app's own.
        ("petalbook://app/api/app/signin", .none),
        ("petalbook://app/api/app", .none),
        ("petalbook://app/api/app/", .none),
        ("petalbook://app/api/app?x=1", .none),
        ("petalbook://app/api/App/session", .none),
        ("petalbook://app/API/app/session", .none),
        ("petalbook://app/api//app/session", .none),
        ("petalbook://app//api/app/session", .none),
        ("petalbook://app/api/%61pp/session", .none),
        ("petalbook://app/api%2Fapp%2Fsession", .none),
        ("petalbook://app/api/x/%2e%2e/app/session", .none),
        ("petalbook://app/api/./app/session", .none),
        ("petalbook://app/oauth/token", .none),
        ("petalbook://app/oauth", .none),
        ("petalbook://app/OAuth/authorize?x=1", .none),
        ("petalbook://app/%6fauth/revoke", .none),
        ("petalbook://app/api/apps", .server),
        ("petalbook://app/api/pages/app", .server),
        ("petalbook://app/s/oauth", .file("/s/oauth")),
        ("petalbook://app/device/api/spaces?x=1", .device),
        ("petalbook://app/device/api/spaces/a/files/b%2Fc", .device),
        ("petalbook://app/device/api", .none),
        ("petalbook://app/device/x", .none),
        ("petalbook://app/Device/api/spaces", .none),
        ("petalbook://app//device/api/spaces", .none),
        ("petalbook://app/%64evice/api/spaces", .none),
        ("petalbook://app/device/api/%2e%2e/x", .none),
        ("petalbook://app/devices", .file("/devices")),
        ("https://app/device/api/spaces", .none),
        ("petalbook://other/api/me", .none),
        ("petalbook://app:1/api/me", .none),
        ("https://app/api/me", .none),
    ])
    func routes(_ address: String, _ route: AppScheme.Route) {
        #expect(AppScheme.route(URL(string: address)!) == route)
    }

    @Test(arguments: [("/", true), ("/s/x/f/v1.2/notes.2024", true), ("/t/a.b", true), ("/settings/", true), ("/search", true),
                      ("/assets/index-a.js", false), ("/favicon.svg", false)])
    func pagesOfTheWebApp(_ path: String, _ page: Bool) {
        #expect(AppScheme.isPage(path) == page)
    }

    @Test func requestGoesToTheServerWithoutWhatThePageSaysOfItself() throws {
        var original = URLRequest(url: URL(string: "petalbook://app/api/pages/1?a=b%20c")!)
        original.httpMethod = "PUT"
        original.httpBody = Data("text".utf8)
        original.setValue("petalbook://app", forHTTPHeaderField: "Origin")
        original.setValue("petalbook://app/s/1", forHTTPHeaderField: "Referer")
        original.setValue("forged=1", forHTTPHeaderField: "Cookie")
        original.setValue("\"v1\"", forHTTPHeaderField: "If-Match")
        original.setValue("Bearer x", forHTTPHeaderField: "Authorization")
        original.setValue("pbs_x", forHTTPHeaderField: "petalbook-signin")
        let request = try #require(AppScheme.request(for: original, server: server))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "PetalBook-Signin") == nil)
        #expect(AppScheme.request(for: original, server: server, secret: "pbs_own")?.value(forHTTPHeaderField: "PetalBook-Signin") == "pbs_own")
        #expect(request.url?.absoluteString == "https://notes.example/api/pages/1?a=b%20c")
        #expect(request.httpMethod == "PUT")
        #expect(request.httpBody == Data("text".utf8))
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://notes.example")
        #expect(request.value(forHTTPHeaderField: "Referer") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
    }

    @Test func theEngineIsAskedByOurPageAloneAndGetsNoCredential() throws {
        var original = URLRequest(url: URL(string: "petalbook://app/device/api/spaces/a/pages?q=%E8%8A%B1%20b")!)
        #expect(!AppScheme.mayAskDevice(original))
        original.mainDocumentURL = URL(string: "https://elsewhere.example/")
        #expect(!AppScheme.mayAskDevice(original))
        original.mainDocumentURL = URL(string: "petalbook://app/s/a")
        #expect(AppScheme.mayAskDevice(original))
        for (origin, may) in [("petalbook://app", true), ("null", false), ("https://elsewhere.example", false), ("petalbook://app.elsewhere", false)] {
            original.setValue(origin, forHTTPHeaderField: "Origin")
            #expect(AppScheme.mayAskDevice(original) == may, "\(origin)")
        }
        original.httpMethod = "PUT"
        for name in ["Authorization", "Cookie", "PetalBook-Signin", "PetalBook-Request"] { original.setValue("x", forHTTPHeaderField: name) }
        let request = try #require(AppScheme.engineRequest(for: original))
        #expect(request.method == "PUT")
        #expect(request.path == "/device/api/spaces/a/pages?q=%E8%8A%B1%20b")
        #expect(request.header == ["PetalBook-Request": "x"])
    }

    @Test func pageIsNotToldOfCookiesOrRedirects() throws {
        let response = try #require(HTTPURLResponse(url: server, statusCode: 200, httpVersion: nil, headerFields: [
            "Set-Cookie": "session=secret", "Location": "https://elsewhere.example", "Content-Encoding": "gzip",
            "Content-Length": "10", "Content-Type": "application/json", "ETag": "\"v2\""]))
        let told = AppScheme.headers(for: response)
        #expect(Set(told.keys.map { $0.lowercased() }) == ["content-type", "etag"])
    }

    /// Whether a page that says nothing may be waiting for the server.
    /// Goes with Core PR 238.
    @Test func knowsWhenTheServerIsSilent() async throws {
        let server = try await TestServer()
        server.set("/api/slow", .never)
        server.set("/api/good", .data(Data("{}".utf8)))
        server.set("/api/cut", .cut(Data("{".utf8), of: 100))
        let scheme = AppScheme(server: server.url, files: Bundle.main.bundleURL.appending(path: "vendor-web"))
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.load(URLRequest(url: URL(string: "petalbook://app/favicon.svg")!))
        // Up to a minute, here and in the waits below: a busy computer takes long to load a page.
        for _ in 0..<1200 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        func ask(_ path: String) async throws { _ = try await web.callAsyncJavaScript("try { await (await fetch(path)).text() } catch {}", arguments: ["path": path], contentWorld: .page) }
        #expect(!scheme.isServerSilent)
        try await ask("/api/good")
        #expect(!scheme.isServerSilent)
        try await ask("/api/cut")
        #expect(scheme.isServerSilent)
        try await ask("/api/good")
        #expect(!scheme.isServerSilent)
        _ = try await web.callAsyncJavaScript("window.stop = new AbortController(); fetch('/api/slow', { signal: window.stop.signal }).catch(() => {})", contentWorld: .page)
        for _ in 0..<1200 where !server.asked.contains("/api/slow") { try await Task.sleep(for: .milliseconds(50)) }
        #expect(scheme.isServerSilent)
        _ = try await web.callAsyncJavaScript("window.stop.abort()", contentWorld: .page)
        for _ in 0..<1200 where scheme.isServerSilent { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!scheme.isServerSilent, "the page itself gave it up")
    }

    @Test func interfaceIsInTheApp() {
        let files = Bundle.main.bundleURL.appending(path: "vendor-web")
        #expect(FileManager.default.fileExists(atPath: files.appending(path: "index.html").path()))
        #expect(AppScheme.type(of: files.appending(path: "a.js")).hasPrefix("text/javascript"))
        #expect(AppScheme.type(of: files.appending(path: "a.woff2")) == "font/woff2")
    }

    // MARK: A sign-in that is under way

    /// The page's own requests, through a web view.
    private func page(_ server: TestServer) async throws -> (AppScheme, (String) async throws -> String?) {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<!doctype html><title>x</title>".utf8).write(to: folder.appending(path: "index.html"))
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let scheme = AppScheme(server: server.url, files: folder, store: configuration.websiteDataStore)
        configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.load(URLRequest(url: AppScheme.start))
        for _ in 0..<600 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        return (scheme, { try await web.callAsyncJavaScript($0, contentWorld: .page) as? String })
    }

    @Test func theSecretGoesWithThePagesRequestsAndThePageDoesNotSeeIt() async throws {
        let server = try await TestServer(cookie: "petalbook_session=new; Path=/; HttpOnly"), (scheme, run) = try await page(server)
        server.set("/api/login", .made { ($0.contains("PetalBook-Signin: pbs_1\r\n") ? 200 : 409, "", "{}") })
        let ask = "const r = await fetch('/api/login', { method: 'POST', body: '{}', headers: { 'PetalBook-Signin': 'pbs_x' } }); return r.status + JSON.stringify([...r.headers]) + document.cookie"
        #expect(try await run(ask)?.hasPrefix("409") == true)
        scheme.attempt = .init(secret: "pbs_1")
        let told = try #require(try await run(ask))
        #expect(told.hasPrefix("200") && !told.contains("pbs_") && !told.contains("session"))
        #expect(scheme.attempt == .init(secret: "pbs_1", session: "new"))
        #expect(server.heads.allSatisfy { !$0.contains("pbs_x") })
    }

    @Test func aReadGoesOnWhenTheServerForgotTheSignIn() async throws {
        let server = try await TestServer(), (scheme, run) = try await page(server)
        server.set("/api/session", .made { $0.contains("PetalBook-Signin") ? (409, "", #"{"error":"signin_expired"}"#) : (200, "", "nobody") })
        scheme.attempt = .init(secret: "pbs_1")
        #expect(try await run("const r = await fetch('/api/session'); return r.status + await r.text()") == "200nobody")
        #expect(scheme.attempt == nil)
        #expect(server.asked == ["/api/session", "/api/session"])
    }

    @Test func onlyAForgottenSignInIsGivenUp() async throws {
        let server = try await TestServer(), (scheme, run) = try await page(server)
        scheme.attempt = .init(secret: "pbs_1")
        let unfinished = #"{"error":"signin_unfinished"}"#, expired = #"{"error":"signin_expired"}"#
        server.set("/api/spaces", .made { _ in (409, "", unfinished) })
        #expect(try await run("const r = await fetch('/api/spaces'); return r.status + await r.text()") == "409" + unfinished)
        #expect(scheme.attempt != nil)
        // Not sent again, as it might make a session outside a sign-in. The next one goes without the secret.
        server.set("/api/x", .made { $0.contains("PetalBook-Signin") ? (409, "", expired) : (200, "", "sent") })
        let post = "const r = await fetch('/api/x', { method: 'POST', body: '{}' }); return r.status + await r.text()"
        #expect(try await run(post) == "409" + expired)
        #expect(scheme.attempt == nil)
        #expect(try await run(post) == "200sent")
    }

    @Test func allReadsGoOnWhenTheServerForgotTheSignIn() async throws {
        let server = try await TestServer(), (scheme, run) = try await page(server)
        let gate = DispatchSemaphore(value: 0)
        server.set("/api/a", .made { $0.contains("PetalBook-Signin") ? (409, "", #"{"error":"signin_expired"}"#) : (200, "", "x") })
        // Answered only when the first has found it out.
        server.set("/api/b", .late(gate, #"{"error":"signin_expired"}"#, 409))
        scheme.attempt = .init(secret: "pbs_1")
        _ = try await run("window.both = Promise.all(['a', 'b'].map((x) => fetch('/api/' + x))); return ''")
        for _ in 0..<300 where scheme.attempt != nil || !server.asked.contains("/api/b") { try await Task.sleep(for: .milliseconds(10)) }
        server.set("/api/b", .made { _ in (200, "", "x") })
        gate.signal()
        #expect(try await run("return (await window.both).map((r) => r.status).join()") == "200,200")
    }

    @Test func aMarkOnASlashDoesNotHideIt() {
        for path in ["/api/z%D8%80%2F..%2Fapp/signin/finish", "/x/%D8%80/../oauth/token"] {
            #expect(AppScheme.route(URL(string: "petalbook://app" + path)!) != .server, "\(path)")
        }
    }

    @Test func thePageCannotReachWhatIsTheApps() async throws {
        let server = try await TestServer(), (_, run) = try await page(server)
        let status = try await run("""
            const paths = ['/api/app/signin', '/api/app/session', '/oauth/token', '/oauth/revoke', '/api/x/../app/session', '/api/%61pp/session', '//app/api/app/session']
            const all = []
            for (const path of paths) for (const method of ['GET', 'POST']) all.push(await fetch(path, { method }).then((r) => r.status, () => 'failed'))
            return [...new Set(all)].join()
            """)
        #expect(status == "404")
        #expect(server.asked.isEmpty)
    }

    @Test func anotherSessionTakesThePlaceOfThePages() async throws {
        let cookies = ServerCookies(.nonPersistent())
        func session(_ name: String, _ value: String) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.domain: "one.example.com", .path: "/", .name: name, .value: value, .maximumAge: "9999", .version: "1"]))
        }
        await cookies.replaceSession(try session("petalbook_session", "one"))
        cookies.storage.setCookie(try session("other", "stays"))
        await cookies.replaceSession(try session("petalbook_session", "two"))
        #expect(cookies.session?.value == "two")
        #expect(cookies.storage.cookies?.count == 2)
    }
}

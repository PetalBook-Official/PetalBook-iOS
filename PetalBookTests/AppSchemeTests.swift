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
        let request = try #require(AppScheme.request(for: original, server: server))
        #expect(request.url?.absoluteString == "https://notes.example/api/pages/1?a=b%20c")
        #expect(request.httpMethod == "PUT")
        #expect(request.httpBody == Data("text".utf8))
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://notes.example")
        #expect(request.value(forHTTPHeaderField: "Referer") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v1\"")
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
}

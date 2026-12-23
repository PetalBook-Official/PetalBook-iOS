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

    @Test func interfaceIsInTheApp() {
        let files = Bundle.main.bundleURL.appending(path: "vendor-web")
        #expect(FileManager.default.fileExists(atPath: files.appending(path: "index.html").path()))
        #expect(AppScheme.type(of: files.appending(path: "a.js")).hasPrefix("text/javascript"))
        #expect(AppScheme.type(of: files.appending(path: "a.woff2")) == "font/woff2")
    }
}

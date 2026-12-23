import Foundation
import Testing
import WebKit
@testable import PetalBook

/// Two builds on one phone can have two servers: a test build, and the app from the App Store in its place.
@MainActor @Suite(.serialized) struct LastServerTests {
    private let first = URL(string: "https://one.example.com")!, second = URL(string: "https://two.example.com")!

    /// Nothing of the app that runs these tests.
    private func own(_ web: WKWebsiteDataStore = .nonPersistent()) -> LastServer {
        LastServer(settings: UserDefaults(suiteName: UUID().uuidString)!, web: web, cookies: URLSessionConfiguration.ephemeral.httpCookieStorage!)
    }

    private func signIn(_ last: LastServer, at server: URL) throws {
        last.cookies.setCookie(try #require(HTTPCookie(properties: [.domain: server.host()!, .path: "/", .name: "session", .value: "secret"])))
    }

    @Test func theSameServerKeepsEverything() throws {
        let last = own()
        // Also the first start: an app from before this was written down has no other server's data.
        #expect(last.change(to: first) == nil)
        #expect(last.change(to: first) == nil)
        for spelling in ["https://ONE.example.com", "https://one.example.com/", "https://one.example.com:443", "HTTPS://one.example.com"] {
            #expect(last.change(to: URL(string: spelling)!) == nil, "\(spelling)")
        }
    }

    @Test(arguments: ["https://two.example.com", "https://one.example.com:8443", "http://one.example.com"])
    func anotherServerIsNoticedOnce(_ address: String) async throws {
        let last = own(), server = URL(string: address)!
        _ = last.change(to: first)
        try signIn(last, at: first)
        let clear = try #require(last.change(to: server))
        await clear()
        #expect(last.cookies.cookies == [])
        #expect(last.change(to: server) == nil)
        #expect(last.change(to: first) != nil, "and the way back is one too")
    }

    /// Ended before all was gone: the next start begins again.
    @Test func aStartThatWasCutShortIsMadeUpFor() throws {
        let last = own()
        _ = last.change(to: first)
        #expect(last.change(to: second) != nil)
        #expect(last.change(to: second) != nil)
    }

    /// With the store on the disk and the scheme of the app, as in the app.
    @Test func theDataOfTheWebIsGone() async throws {
        let id = UUID(), last = own(WKWebsiteDataStore(forIdentifier: id))
        _ = last.change(to: first)
        #expect(try await run("""
            localStorage.setItem('pb.draft.x', 'text')
            await new Promise((done, failed) => {
                const open = indexedDB.open('kept', 1)
                open.onupgradeneeded = () => open.result.createObjectStore('things').put('text', 'x')
                open.onsuccess = () => { open.result.close(); done() }
                open.onerror = () => failed(open.error)
            })
            """ + Self.read, last.web) == "text, kept")
        #expect(try await run(Self.read, last.web) == "text, kept", "it outlives its page")
        let clear = try #require(last.change(to: second))
        await clear()
        #expect(try await run(Self.read, last.web) == "null, ")
        try? await WKWebsiteDataStore.remove(forIdentifier: id)
    }

    private static let read = """

        return localStorage.getItem('pb.draft.x') + ', ' + (await indexedDB.databases()).map((d) => d.name).join()
        """

    private func run(_ script: String, _ store: WKWebsiteDataStore) async throws -> String? {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.setURLSchemeHandler(Empty(), forURLScheme: AppScheme.scheme)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.load(URLRequest(url: AppScheme.start))
        for _ in 0..<200 where web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        return try await web.callAsyncJavaScript(script, contentWorld: .page) as? String
    }

    private final class Empty: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            task.didReceive(URLResponse(url: task.request.url!, mimeType: "text/html", expectedContentLength: 0, textEncodingName: "utf-8"))
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    /// The app itself, with a server that is not the last one.
    @Test func theAppClearsBeforeItsPageLoads() async throws {
        let last = own()
        _ = last.change(to: first)
        try signIn(last, at: first)
        let page = Shell.make(last: last).page
        #expect(page.webView.url == nil && !page.webView.isLoading)
        for _ in 0..<1200 where page.webView.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(page.webView.url != nil && last.cookies.cookies == [])
        #expect(last.change(to: Origin.current.url) == nil)
    }

    /// Not a page of the new server may see what is not gone yet.
    @Test func thePageWaitsUntilAllIsGone() async throws {
        let (gone, tell) = AsyncStream<Void>.makeStream()
        let page = WebPageModel(origin: Origin("http://localhost:9")!, first: { for await _ in gone {} })
        page.load(URL(string: "http://localhost:9/s/a")!)
        page.startOver(at: URL(string: "http://localhost:9/s/b")!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.webView.url == nil && !page.webView.isLoading && !page.failed)
        tell.finish()
        for _ in 0..<200 where !page.failed { try await Task.sleep(for: .milliseconds(50)) }
        #expect(page.failed && page.addressToRetry.path() == "/s/b", "the last address asked for")
    }
}

import Testing
import WebKit
@testable import PetalBook

@MainActor
struct WebPageTests {
    // Nothing listens on this port, so every load fails at once.
    let origin = Origin("http://localhost:9")!

    private func until(_ what: Comment, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done(), what)
    }

    @Test func theSystemRowAboveTheKeyboardIsRemoved() {
        #expect(WebPageModel(origin: origin).webView.inputAccessoryView == nil)
    }

    @Test func tryAgainAsksForThePageThatFailed() async throws {
        let page = WebPageModel(origin: origin)
        try await until("the first load fails") { page.failed }
        page.load(URL(string: "http://localhost:9/s/a/p/b")!)
        #expect(!page.failed)
        try await until("the second load fails") { page.failed }
        #expect(page.addressToRetry.path() == "/s/a/p/b")
    }

    @Test func aWindowThePageOpensGoesWhereItsAddressBelongs() async throws {
        var opened: [URL] = []
        let page = WebPageModel(origin: origin, openExternal: { opened.append($0) })
        try await until("the first load fails") { page.failed }
        page.openWindow(URL(string: "https://example.org/a")!)
        page.openWindow(URL(string: "javascript:alert(1)")!)
        #expect(opened.map(\.absoluteString) == ["https://example.org/a"])
        page.openWindow(URL(string: "http://localhost:9/s/c")!)
        try await until("the page's own address is loaded here") { page.failed }
        #expect(page.addressToRetry.path() == "/s/c")
    }

    @Test func aScriptThatOpensAWindowIsHeard() async throws {
        var opened: [URL] = []
        let page = WebPageModel(origin: origin, openExternal: { opened.append($0) })
        try await until("the first load fails") { page.failed }
        page.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        page.webView.loadHTMLString("<p>a", baseURL: nil)
        try await Task.sleep(for: .seconds(1))
        _ = try? await page.webView.evaluateJavaScript("window.open('https://example.org/b', '_blank', 'noopener'); 1")
        try await until("the address reaches the system") { !opened.isEmpty }
        #expect(opened.map(\.absoluteString) == ["https://example.org/b"])
    }

    @Test func thereIsOneWindow() {
        let scenes = Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any]
        #expect(scenes?["UIApplicationSupportsMultipleScenes"] as? Bool == false)
    }

    #if DEBUG
    private final class Ended: NSObject, WKNavigationDelegate {
        var finished = false, ended = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { ended = true }
    }

    @Test func theTestAidEndsTheWebProcess() async throws {
        let view = WKWebView(), ended = Ended()
        view.navigationDelegate = ended
        view.loadHTMLString("<p>a", baseURL: nil)
        try await until("the page loads") { ended.finished }
        #expect(DebugSceneDelegate.endWebProcess(of: view))
        try await until("the process ends") { ended.ended }
    }
    #endif
}

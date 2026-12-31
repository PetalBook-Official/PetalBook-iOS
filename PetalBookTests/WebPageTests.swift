import Testing
import WebKit
@testable import PetalBook

@MainActor
struct WebPageTests {
    // Nothing listens on this port, so every load fails at once.
    let origin = Origin("http://localhost:9")!

    private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        try await eventually(what, at: place) { done() }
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

    /// It went at once before, and showed an empty page until the next failure.
    @Test func theFailureStaysUntilThereIsSomethingToShow() async throws {
        let page = WebPageModel(origin: origin)
        try await until("the first load fails") { page.failed }
        // Longer than `eventually` waits: what ends a try here is the failure.
        page.limits.load = .seconds(600)
        page.tryAgain()
        #expect(page.failed && page.isTrying)
        try await until("the second load fails") { !page.isTrying }
        #expect(page.failed)
        page.tryAgain()
        page.hasSomethingToShow()
        #expect(!page.failed && !page.isTrying)
        try await until("and that load fails too") { page.failed }
        page.webView.loadHTMLString("<p>a", baseURL: origin.url)
        try await until("a page has been loaded") { !page.failed }
        #expect(!page.isTrying)
    }

    /// What the trial of a new interface goes by.
    @Test func thePageSaysHowFarItIs() async throws {
        let page = WebPageModel(origin: origin)
        #expect(page.progress == .waiting)
        try await until("the first load fails") { page.failed }
        #expect(page.progress == .failed)
        page.webView.loadHTMLString("<p>a", baseURL: origin.url)
        try await until("a page has begun to load") { page.progress == .begun }
        // Its process starts anew, and then ends again at once.
        page.webViewWebContentProcessDidTerminate(page.webView)
        #expect(page.progress == .waiting)
        page.webViewWebContentProcessDidTerminate(page.webView)
        #expect(page.progress == .failed)
    }

    @Test func aLoadedPageMaySayLaterThatItShowsSomething() async throws {
        let page = WebPageModel(origin: origin)
        try await until("the first load fails") { page.failed }
        page.limits.page = .milliseconds(300)
        page.tryAgain()
        page.webView(page.webView, didFinish: nil)
        #expect(page.failed && page.isTrying)
        page.webView.stopLoading()
        try await until("one that never says so is shown all the same") { !page.failed }
    }

    @Test func aLoadThatHangsGivesTheButtonBack() async throws {
        let page = WebPageModel(origin: origin)
        try await until("the first load fails") { page.failed }
        page.limits.load = .milliseconds(1)
        page.tryAgain()
        try await until("the button is there again") { !page.isTrying }
        #expect(page.failed)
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
        page.webView.loadHTMLString("<title>opens</title><p>a", baseURL: origin.url)
        try await pageLoaded(page.webView) { page.webView.title == "opens" }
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

import SwiftUI
import WebKit

/// The web's editor has its own bar above the keyboard, so the system's row is removed.
final class EditorWebView: WKWebView {
    override var inputAccessoryView: UIView? { nil }
}

@MainActor @Observable
final class WebPageModel: NSObject {
    private(set) var failed = false
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private(set) var addressToRetry: URL
    @ObservationIgnored private let origin: Origin
    @ObservationIgnored private let openExternal: (URL) -> Void
    @ObservationIgnored private var lastEnd: ContinuousClock.Instant?

    init(origin: Origin, openExternal: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.origin = origin
        self.openExternal = openExternal
        addressToRetry = origin.url
        webView = EditorWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        // iOS's own menu on a link loads the address in a small window, also one outside our origin.
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        DebugActions.webView = webView
        #endif
        load(origin.url)
    }

    func load(_ url: URL) {
        failed = false
        addressToRetry = url
        webView.load(URLRequest(url: url))
    }

    func tryAgain() { load(addressToRetry) }

    /// An address the page wants in a window of its own: ours opens here, there is only one window.
    func openWindow(_ url: URL) {
        switch origin.classify(url) {
        case .inside: load(url)
        case .external: openExternal(url)
        case .drop: break
        }
    }

    private func fail(_ url: URL?) {
        if let url, origin.classify(url) == .inside { addressToRetry = url }
        failed = true
    }
}

extension WebPageModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Frames inside a page (an embedded video) are the page's own business.
        if let frame = action.targetFrame, !frame.isMainFrame { return .allow }
        guard let url = action.request.url else { return .cancel }
        switch origin.classify(url) {
        case .inside where action.targetFrame == nil:
            load(url)
            return .cancel
        case .inside:
            return .allow
        case .external:
            openExternal(url)
            return .cancel
        case .drop:
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // A server or proxy that is down answers with a page of its own, not ours.
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 500 else { return .allow }
        fail(http.url)
        return .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    private func loadFailed(_ error: Error) {
        let error = error as NSError
        // A navigation we cancelled, or one replaced by the next, is not a failure.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        fail(error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = ContinuousClock.now
        defer { lastEnd = now }
        let url = webView.url ?? addressToRetry
        // A page that ends its process again at once would do so forever.
        if let lastEnd, now - lastEnd < .seconds(10) { return fail(url) }
        load(url)
    }
}

extension WebPageModel: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // `window.open` comes only here; a link to a new window was cancelled in decidePolicyFor.
        if let url = action.request.url { openWindow(url) }
        return nil
    }
}

struct WebScreen: View {
    let page: WebPageModel

    var body: some View {
        // The web handles the keyboard and the other safe areas. The top is ours: not every page
        // leaves room for the status bar and the Dynamic Island.
        WebViewHost(webView: page.webView)
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            .ignoresSafeArea(.keyboard)
            .overlay {
                if page.failed {
                    ContentUnavailableView {
                        Label("The page could not be loaded.", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("Try again") { page.tryAgain() }
                            .buttonStyle(.borderedProminent)
                    }
                    .background(Color(.systemBackground))
                }
            }
    }
}

private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

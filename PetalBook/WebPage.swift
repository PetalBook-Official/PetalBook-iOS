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
    /// A file the page gave, to be kept by the person.
    var downloaded: URL?
    @ObservationIgnored private var destination: URL?
    @ObservationIgnored private var scheme: AppScheme?

    /// The interface in the app's bundle, with its data from the server.
    static func packaged() -> WebPageModel {
        let server = Origin.current.url
        #if DEBUG
        let settings = UserDefaults.standard
        // For comparison: the same interface from an address, as in `docs/m0-editor.md`.
        let path = settings.string(forKey: "PBPath") ?? "/"
        if settings.bool(forKey: "PBDirect") {
            return WebPageModel(origin: Origin.current, start: URL(string: path, relativeTo: server)!.absoluteURL, configuration: configuration())
        }
        let start = URL(string: path, relativeTo: AppScheme.start)!.absoluteURL
        #else
        let start = AppScheme.start
        #endif
        let configuration = configuration()
        let scheme = AppScheme(server: server, files: Bundle.main.bundleURL.appending(path: "vendor-web"))
        configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        let page = WebPageModel(origin: Origin(AppScheme.start.absoluteString)!, start: start, configuration: configuration)
        page.scheme = scheme
        return page
    }

    private static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PBTimeStart") { StartMeter.add(to: configuration) }
        #endif
        return configuration
    }

    init(origin: Origin, start: URL? = nil, configuration: WKWebViewConfiguration = WKWebViewConfiguration(),
         openExternal: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.origin = origin
        self.openExternal = openExternal
        addressToRetry = start ?? origin.url
        webView = EditorWebView(frame: .zero, configuration: configuration)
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
        load(addressToRetry)
        #if DEBUG
        let end = UserDefaults.standard.double(forKey: "PBEndWebAfter")
        if end > 0 {
            Task {
                try? await Task.sleep(for: .seconds(end))
                Measuring.report(["check": "start", "what": "web process ended", "ms": Int(Date.now.timeIntervalSince1970 * 1000 - Measuring.processStart)])
                _ = DebugSceneDelegate.endWebProcess(of: webView)
            }
        }
        #endif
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
        // What the server answers is data: a file to keep, never a page.
        if let scheme, AppScheme.route(url) == .server, !Self.isProbe(url) {
            if action.request.httpMethod == "GET" { keep(url, from: scheme) }
            return .cancel
        }
        if action.shouldPerformDownload { return .download }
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
        // Nor a frame.
        if let url = response.response.url, AppScheme.route(url) == .server, !Self.isProbe(url) { return .cancel }
        // A server or proxy that is down answers with a page of its own, not ours.
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 500 else { return .allow }
        fail(http.url)
        return .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    private func keep(_ url: URL, from scheme: AppScheme) {
        Task {
            do { kept(try await scheme.download(url)) } catch {
                #if DEBUG
                Measuring.report(["check": "download", "failed": "\(error as NSError)"])
                #endif
            }
        }
    }

    private func kept(_ file: URL) {
        downloaded = file
        #if DEBUG
        if let data = try? Data(contentsOf: file) {
            Measuring.report(["check": "download", "name": file.lastPathComponent, "size": data.count,
                              "same": data == Data((0..<data.count).map { UInt8(truncatingIfNeeded: $0 * 31 + ($0 >> 8) * 17) })])
        }
        #endif
    }

    private static func isProbe(_ url: URL) -> Bool {
        #if DEBUG
        return url.path().hasPrefix("/probe/")
        #else
        return false
        #endif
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
        // Not a new load: meant to keep the way back and the place in the page.
        if webView.reload() == nil { load(url) }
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

extension WebPageModel: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: URL(filePath: suggestedFilename).lastPathComponent)
        destination = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let destination { kept(destination) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        #if DEBUG
        Measuring.report(["check": "download", "failed": "\(error as NSError)"])
        #endif
    }
}

struct WebScreen: View {
    @Bindable var page: WebPageModel

    var body: some View {
        // The web handles the keyboard and the other safe areas. The top is ours: not every page
        // leaves room for the status bar and the Dynamic Island.
        WebViewHost(webView: page.webView)
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            .ignoresSafeArea(.keyboard)
            .fileMover(isPresented: Binding(get: { page.downloaded != nil }, set: { if !$0 { page.downloaded = nil } }), file: page.downloaded) { _ in }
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

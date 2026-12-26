import AuthenticationServices
import SwiftUI
import WebKit

/// The web's editor has its own bar above the keyboard, so the system's row is removed.
final class EditorWebView: WKWebView {
    override var inputAccessoryView: UIView? { nil }
}

/// Makes the one page of the window: the interface on the device, with its data from the server.
@MainActor enum Shell {
    static func make(server: URL = Origin.current.url) -> ShellController {
        let kept = ServerData(server: server)
        var start = AppScheme.start
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = kept.web
        configuration.allowsInlineMediaPlayback = true
        let bridge = ShellBridge()
        #if DEBUG
        let settings = UserDefaults.standard
        if settings.bool(forKey: "PBTimeStart") { StartMeter.add(to: configuration) }
        if let path = settings.string(forKey: "PBPath") { start = URL(string: path, relativeTo: start)!.absoluteURL }
        // For comparison: the same interface from an address, as in `docs/m0-editor.md`.
        if settings.bool(forKey: "PBDirect") {
            let here = URL(string: start.path(percentEncoded: true) + (start.query().map { "?" + $0 } ?? ""), relativeTo: server)!.absoluteURL
            return ShellController(page: WebPageModel(origin: Origin.current, start: here, configuration: configuration), bridge: bridge)
        }
        #endif
        let source = UpdateSource.current
        let interfaces = Interfaces.current(source, folder: kept.interfaces)
        NavEntry.use(interfaces.files)
        let scheme = AppScheme(server: server, files: interfaces.files, store: configuration.websiteDataStore)
        configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        bridge.add(to: configuration)
        let clearing = Clearing(mark: kept.signingOut, store: configuration.websiteDataStore), sheet = SystemSheet(), apple = SystemAppleSheet()
        let app = AppServer(server)
        let signIn = SignIn(server: app, account: Account(server: app, kept: kept.credentials), scheme: scheme, sheet: sheet, apple: apple, clearing: clearing)
        signIn.goOn(configuration.userContentController)
        signIn.changed = { [weak bridge] user in bridge?.send("account.changed", ["user": user ?? NSNull()]) }
        bridge.signIn = signIn
        let saver = SystemFolderSaver()
        if EngineKeeper.isOn {
            let keeper = EngineKeeper(account: signIn.account, origin: app.origin)
            keeper.token = { [weak signIn] in await signIn?.tokenForEngine(of: $0, fresh: $1) ?? .none }
            keeper.saver = saver
            keeper.changed = { [weak bridge] in bridge?.send("copies.changed", ["space": $0, "state": $1]) }
            scheme.engine = { [weak keeper, weak signIn] in signIn?.isBetween == false ? await keeper?.ready() : nil }
            scheme.isEngineHeld = { [weak keeper] in keeper?.isLeaving == true }
            keeper.isWriting = { [weak scheme] in (scheme?.writing ?? 0) > 0 }
            signIn.keeper = keeper
            keeper.follow()
        }
        let page = WebPageModel(origin: Origin(AppScheme.start.absoluteString)!, start: start, configuration: configuration, scheme: scheme)
        let shell = ShellController(page: page, bridge: bridge)
        clearing.page = { [weak page] in page?.webView }
        saver.window = { [weak shell] in shell?.viewIfLoaded?.window }
        sheet.window = { [weak shell] in shell?.viewIfLoaded?.window }
        apple.window = sheet.window
        NotificationCenter.default.addObserver(forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil, queue: .main) { [weak bridge] _ in
            MainActor.assumeIsolated { bridge?.signIn?.appleTells() }
        }
        for (name, isActive) in [(UIApplication.didBecomeActiveNotification, true), (UIApplication.didEnterBackgroundNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak bridge] _ in
                MainActor.assumeIsolated {
                    bridge?.setActive(isActive)
                    if isActive { bridge?.signIn?.wake() }
                }
            }
        }
        if let source { keepUpToDate(shell, bridge, scheme, interfaces, InterfaceUpdates(source: source, interfaces: interfaces)) }
        return shell
    }

    /// `docs/interface-updates.md`.
    private static func keepUpToDate(_ shell: ShellController, _ bridge: ShellBridge, _ scheme: AppScheme, _ interfaces: Interfaces, _ updates: InterfaceUpdates) {
        bridge.ready = {
            interfaces.ready()
            updates.begin()
        }
        let isActive = { UIApplication.shared.applicationState == .active }
        Task { [weak shell] in
            await interfaces.watch(isActive: isActive) { files in
                scheme.files = files
                NavEntry.use(files)
                shell?.page.startOver(at: AppScheme.start)
            }
            // Only once there is no trial, or no more.
            await updates.begin(isActive: isActive)
        }
    }
}

@MainActor @Observable
final class WebPageModel: NSObject {
    private(set) var failed = false
    /// Asked for again after a failure, which stays on the screen until there is something to show.
    private(set) var isTrying = false {
        didSet { if !isTrying { patience?.cancel() } }
    }
    private var patience: Task<Void, Never>?
    /// How long a load that says nothing is waited for, and a page that is loaded and does not say that it shows something.
    var limits = (load: Duration.seconds(10), page: Duration.seconds(3))
    /// Its web process ended.
    @ObservationIgnored var ended: () -> Void = {}
    /// The page has a new web view; this was the one before.
    @ObservationIgnored var replaced: (EditorWebView) -> Void = { _ in }
    @ObservationIgnored private(set) var webView: EditorWebView
    @ObservationIgnored private(set) var addressToRetry: URL
    @ObservationIgnored private let origin: Origin
    @ObservationIgnored private let configuration: WKWebViewConfiguration
    @ObservationIgnored private let openExternal: (URL) -> Void
    @ObservationIgnored private var lastEnd: ContinuousClock.Instant?
    @ObservationIgnored private lazy var offers = FileOffers(page: self)
    /// Where WebKit puts what it loads now.
    @ObservationIgnored private var destinations: [ObjectIdentifier: URL] = [:]
    /// What the page asks now. It lives as long as its dialog.
    @ObservationIgnored private(set) weak var question: WebQuestion?
    @ObservationIgnored private let scheme: AppScheme?
    init(origin: Origin, start: URL? = nil, configuration: WKWebViewConfiguration = WKWebViewConfiguration(),
         scheme: AppScheme? = nil,
         openExternal: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.origin = origin
        self.configuration = configuration
        self.openExternal = openExternal
        self.scheme = scheme
        addressToRetry = start ?? origin.url
        webView = EditorWebView(frame: .zero, configuration: configuration)
        super.init()
        prepare()
        load(addressToRetry)
        #if DEBUG
        UploadCheck.startIfAsked(webView)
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

    private func prepare() {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        // Until the page is drawn: not white in the dark.
        webView.isOpaque = false
        webView.backgroundColor = Look.shared.color(\.ground)
        // iOS's own menu on a link loads the address in a small window, also one outside our origin.
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        DebugActions.webView = webView
        #endif
    }

    /// In a web view of its own: the one before may hang, and must not come back by a swipe.
    func startOver(at url: URL) {
        let old = webView
        old.navigationDelegate = nil
        old.uiDelegate = nil
        question?.cancel()
        webView = EditorWebView(frame: old.frame, configuration: configuration)
        prepare()
        replaced(old)
        go(to: url)
    }

    func load(_ url: URL) {
        hasSomethingToShow()
        go(to: url)
    }

    private func go(to url: URL) {
        // A page that waits for its answer cannot be left.
        question?.cancel()
        addressToRetry = url
        webView.load(URLRequest(url: url))
    }

    func back() {
        // Nothing to go back to: a failure stays on screen, with its way to try again.
        guard webView.canGoBack else { return }
        hasSomethingToShow()
        webView.goBack()
    }

    /// Another site, in the browser. False for anything of ours or that goes nowhere.
    func openOutside(_ url: URL) -> Bool {
        guard origin.classify(url) == .external else { return false }
        openExternal(url)
        return true
    }

    func tryAgain() {
        guard !isTrying else { return }
        isTrying = failed
        go(to: addressToRetry)
        // It may still come: only the button is there again.
        if isTrying { wait(limits.load) { $0.isTrying = false } }
    }

    private func wait(_ time: Duration, _ then: @escaping (WebPageModel) -> Void) {
        patience?.cancel()
        patience = Task { [weak self] in
            try? await Task.sleep(for: time)
            if let self, !Task.isCancelled { then(self) }
        }
    }

    /// The page says so (`app.shown`), or it has been loaded, or it is another one that comes.
    func hasSomethingToShow() {
        failed = false
        isTrying = false
    }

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
        isTrying = false
    }
}

extension WebPageModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Frames inside a page (an embedded video) are the page's own business.
        if let frame = action.targetFrame, !frame.isMainFrame { return .allow }
        guard let url = action.request.url else { return .cancel }
        // What the server answers is data: a file to keep, never a page.
        if let scheme, AppScheme.route(url).isData, !Self.isProbe(url) {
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
        if let url = response.response.url, AppScheme.route(url).isData, !Self.isProbe(url) { return .cancel }
        // A server or proxy that is down answers with a page of its own, not ours.
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 500 else { return .allow }
        fail(http.url)
        return .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }


    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Loaded, it still has nothing to show for a while, and says when it has.
        if isTrying { wait(limits.page) { $0.hasSomethingToShow() } } else { hasSomethingToShow() }
    }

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

    func kept(_ file: URL) {
        offers.add(file)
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
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled || error.domain == "WebKitErrorDomain" && error.code == 102 {
            isTrying = isTrying && webView.isLoading
            return
        }
        fail(error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        question?.cancel()
        ended()
        let now = ContinuousClock.now
        defer { lastEnd = now }
        let url = webView.url ?? addressToRetry
        // A page that ends its process again at once would do so forever.
        if let lastEnd, now - lastEnd < .seconds(10) { return fail(url) }
        // Not a new load: meant to keep the way back and the place in the page.
        if webView.reload() == nil { go(to: url) }
    }
}

extension WebPageModel: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // `window.open` comes only here; a link to a new window was cancelled in decidePolicyFor.
        if let url = action.request.url { openWindow(url) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable () -> Void) {
        ask(.alert, message, webView, frame) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        ask(.confirm, message, webView, frame) { completionHandler($0 != nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        ask(.prompt(defaultText), prompt, webView, frame, reply: completionHandler)
    }

    /// Only our own page asks, not a frame in it.
    private func ask(_ kind: WebQuestion.Kind, _ message: String, _ web: WKWebView, _ frame: WKFrameInfo,
                     reply: @escaping @MainActor @Sendable (String?) -> Void) {
        let asker = frame.securityOrigin
        let port = asker.port == 0 ? nil : asker.port
        guard web === webView, frame.isMainFrame, origin.isSame(scheme: asker.protocol, host: asker.host, port: port) else { return reply(nil) }
        question?.cancel()
        question = WebQuestion(kind, message, over: web, reply: reply)
    }
}

extension WebPageModel: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let file = try? FileOffers.place(for: suggestedFilename) else { return nil }
        destinations[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let file = destinations.removeValue(forKey: ObjectIdentifier(download)) { kept(file) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        if let file = destinations.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        #if DEBUG
        Measuring.report(["check": "download", "failed": "\(error as NSError)"])
        #endif
    }
}

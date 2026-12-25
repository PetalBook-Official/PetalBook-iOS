import WebKit

/// What a sign-out takes from this device, and that it was begun: an app that is ended in the middle goes on with it at its
/// next start. Text that no server has stays, as the web says of it.
@MainActor final class Clearing {
    /// Is there from the begin of a sign-out until everything is gone.
    private let mark: URL
    private let store: WKWebsiteDataStore
    private let temporary: URL
    var page: () -> WKWebView? = { nil }

    init(mark: URL, store: WKWebsiteDataStore, temporary: URL = .temporaryDirectory) {
        self.mark = mark
        self.store = store
        self.temporary = temporary
    }

    var isUnderWay: Bool { FileManager.default.fileExists(atPath: mark.path(percentEncoded: false)) }

    /// The credential and the cookies are gone: from here on somebody else may sign in, and is not signed out by what is left to do.
    var isSignedOut: Bool { (try? Data(contentsOf: mark)) == Data([1]) }

    func begin() throws {
        ending?.cancel()
        try FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: mark, options: [.atomic, .noFileProtection])
    }

    func signedOut() { try? Data([1]).write(to: mark, options: [.atomic, .noFileProtection]) }

    func giveUp() { try? FileManager.default.removeItem(at: mark) }

    /// WebKit writes what a page stores some time after it: the mark stays until then.
    var written = Duration.seconds(5)
    /// Not for the mark of the next sign-out.
    private var ending: Task<Void, Never>?
    func end() { ending = whenWritten { [weak self] in self?.giveUp() } }

    @discardableResult func whenWritten(_ work: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { [written] in
            try? await Task.sleep(for: written)
            if !Task.isCancelled { work() }
        }
    }

    /// Core's web keeps typed text that was not sent under these names. A draft the server has confirmed says so. The same
    /// is in the Android app, `signout.js`.
    /// `once`: runs with every page that is loaded, and clears only before the first. That it did is kept where no later
    /// clearing, reload or other web view takes it away.
    static func script(keepsTab: Bool, once: String? = nil) -> String {
        """
        (() => {
          if (window !== window.top) return
          \(once.map { "if (localStorage.getItem('app.cleared') === '\($0)') return" } ?? "")
          const isUnsent = (key, value) => {
            if (key === 'app.cleared') return true
            if (/^pb\\.(source|capture|template-draft)\\./.test(key)) return true
            if (!/^pb\\.draft\\d*\\./.test(key)) return false
            try { return typeof JSON.parse(value).confirmed !== 'string' } catch { return true }
          }
          const keys = Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i))
          for (const key of keys) if (!isUnsent(key, localStorage.getItem(key))) localStorage.removeItem(key)
          \(keepsTab ? "" : "sessionStorage.clear()")
          \(once.map { "localStorage.setItem('app.cleared', '\($0)')" } ?? "")
        })()
        """
    }

    /// Before the first page of a start that has something to clear.
    func prepare(_ content: WKUserContentController) {
        content.addUserScript(WKUserScript(source: Self.script(keepsTab: false, once: UUID().uuidString), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
    }

    /// Of the page's store all but the cookies, which are the caller's. `keepsTab`: the page goes on for somebody else.
    func clearStored(keepsTab: Bool) async {
        if let page = page(), AppScheme.route(page.url ?? AppScheme.start) != .none {
            _ = try? await page.callAsyncJavaScript(Self.script(keepsTab: keepsTab), contentWorld: .defaultClient)
        }
        let others = WKWebsiteDataStore.allWebsiteDataTypes().subtracting([WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage])
        await store.removeData(ofTypes: others, modifiedSince: .distantPast)
    }

    /// Files that were fetched, shown or sent.
    func clearFiles() {
        for file in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

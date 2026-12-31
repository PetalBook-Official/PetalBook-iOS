import WebKit

/// What a sign-out takes from this device, and that it was begun: an app that is ended in the middle goes on with it at its
/// next start.
@MainActor final class Clearing {
    /// What goes of the storage of the page. Cookies, caches and files always go.
    enum Stored: UInt8 {
        /// All but the text that no server has, as the web says of it: when the page did not say, or somebody else signs in.
        case butUnsent
        /// Nothing: the page has asked, and text stays, of this person or of one before.
        case nothing
        case everything
    }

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
    var isSignedOut: Bool { (try? Data(contentsOf: mark))?.first == 1 }

    /// What the sign-out that is under way takes.
    var stored: Stored {
        guard let mark = try? Data(contentsOf: mark), mark.count > 1 else { return .butUnsent }
        return Stored(rawValue: mark[1]) ?? .butUnsent
    }

    /// Which sign-out it is.
    private(set) var turn = 0

    func begin(_ stored: Stored = .butUnsent) throws {
        ending?.cancel()
        turn += 1
        try FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0, stored.rawValue]).write(to: mark, options: [.atomic, .noFileProtection])
    }

    func signedOut() { try? Data([1, stored.rawValue]).write(to: mark, options: [.atomic, .noFileProtection]) }

    /// From now on the sign-out that is under way takes no text that the server does not have.
    func spareText() {
        guard stored == .everything else { return }
        // Where that cannot be written, as on a full disk, the sign-out is forgotten rather than take it.
        do { try Data([0, Stored.butUnsent.rawValue]).write(to: mark, options: [.atomic, .noFileProtection]) } catch { giveUp() }
    }

    func giveUp() { try? FileManager.default.removeItem(at: mark) }

    /// WebKit writes what a page stores some time after it: the mark stays until then.
    var written = Duration.seconds(5)
    /// Not for the mark of the next sign-out.
    private var ending: Task<Void, Never>?
    func end(of turn: Int? = nil) {
        guard turn ?? self.turn == self.turn else { return }
        ending = whenWritten { [weak self] in self?.giveUp() }
    }

    @discardableResult func whenWritten(_ work: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { [written] in
            try? await Task.sleep(for: written)
            if !Task.isCancelled { work() }
        }
    }

    /// Core's web keeps typed text that was not sent under these names. A draft the server has confirmed says so. The same
    /// is in the Android app, `signout.js`.
    /// What is asked once on a device, a person's id and a mark, stays whoever signs out (Core's apps.md §7.2).
    /// `once`: runs with every page that is loaded, and clears only before the first. That it did is kept where no later
    /// clearing, reload or other web view takes it away.
    static func script(_ stored: Stored = .butUnsent, keepsTab: Bool, once: String? = nil) -> String {
        """
        (() => {
          if (window !== window.top) return
          \(once.map { "if (localStorage.getItem('app.cleared') === '\($0)') return" } ?? "")
          const isUnsent = (key, value) => {
            if (key === 'app.cleared') return true
            if (/^pb\\.(keep-asked|onboarding)\\./.test(key)) return true
            \(stored == .everything ? "return false" : "")
            if (/^pb\\.(source|capture|template-draft|todo-out|note-sent|shared)\\./.test(key)) return true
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

    /// Before the first page of a start that has something to clear. `isPrepared` says whether that was done.
    func prepare(_ content: WKUserContentController, _ stored: Stored = .butUnsent) -> String? {
        guard stored != .nothing else { return nil }
        let id = UUID().uuidString
        content.addUserScript(WKUserScript(source: Self.script(stored, keepsTab: false, once: id), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        return id
    }

    /// Waits for the first page, which comes some time after the start. Without one it is not done.
    func isDone(_ prepared: String?) async -> Bool {
        guard let prepared else { return true }
        for _ in 0..<300 {
            if let page = page(), AppScheme.route(page.url ?? AppScheme.start) != .none,
               let done = try? await page.callAsyncJavaScript("return localStorage.getItem('app.cleared')", contentWorld: .defaultClient) as? String,
               done == prepared { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// Of the page's store all but the cookies, which are the caller's. `keepsTab`: the page goes on for somebody else.
    /// False when the page did not clear what it stored: there is none, or its process has ended.
    func clearStored(_ stored: Stored = .butUnsent, keepsTab: Bool) async -> Bool {
        guard stored != .nothing else {
            await store.removeData(ofTypes: Self.caches, modifiedSince: .distantPast)
            return true
        }
        var isDone = false
        if let page = page(), AppScheme.route(page.url ?? AppScheme.start) != .none {
            do {
                _ = try await page.callAsyncJavaScript(Self.script(stored, keepsTab: keepsTab), contentWorld: .defaultClient)
                isDone = true
            } catch {}
        }
        let others = WKWebsiteDataStore.allWebsiteDataTypes().subtracting([WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage])
        await store.removeData(ofTypes: others, modifiedSince: .distantPast)
        return isDone
    }

    private static let caches: Set = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache,
                                      WKWebsiteDataTypeOfflineWebApplicationCache]

    /// The files there were as the account's page went. While the pages without an account are shown, what comes is theirs.
    private var filesOfAccount: Set<String>?
    func pageGoes() { filesOfAccount = Set((try? FileManager.default.contentsOfDirectory(atPath: temporary.path(percentEncoded: false))) ?? []) }
    func pageComes() { filesOfAccount = nil }

    /// The files that wait to be offered, in whichever place.
    weak var offers: FileOffers?

    /// Files that were fetched, shown or sent.
    func clearFiles() {
        // Also one that came after the account's page went.
        offers?.remove(of: .account)
        let others = offers?.folders(of: .local) ?? []
        for file in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        where filesOfAccount?.contains(file.lastPathComponent) != false && !others.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

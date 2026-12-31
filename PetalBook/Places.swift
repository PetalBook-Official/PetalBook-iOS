import AuthenticationServices
import OSLog
import SwiftUI
import WebKit

/// Where the pages are that are shown: with an account, or on this device alone. Core's `docs/design/apps.md` §6.8.
enum PlaceKind: String, Sendable { case local, account }

/// The places of the app, and the one that is shown. There is one page at a time; the account's sign-in and engine go on
/// without one, so that what waits to be sent does not wait for its page.
@MainActor @Observable final class Places {
    static let key = "place"
    /// The steps from one place to the other.
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "places")

    private(set) var shell: ShellController
    @ObservationIgnored private(set) var shown: PlaceKind
    let account: AccountPlace
    private let local: LocalPlace
    private let defaults: UserDefaults
    let reminders: Reminders
    /// Nil: no notices are pushed to this app.
    private(set) var pushing: Pushing?
    /// Where each was left.
    @ObservationIgnored private var left: [PlaceKind: URL] = [:]
    @ObservationIgnored private var isMoving = false
    /// The files that a page gave wait here, not with the page.
    @ObservationIgnored private lazy var offers = FileOffers(owner: self) { [weak self] in self?.shell.page.webView.window?.rootViewController }

    /// Begins in the place that was used last.
    init(server: URL = Origin.current.url, defaults: UserDefaults = .standard, folder: URL = LocalFolder.standard, localStore: WKWebsiteDataStore? = nil,
         reminders: Reminders = Reminders(), temporary: URL = .temporaryDirectory, push: PushParts? = nil) {
        let interface = StartInterface(server: server)
        let account = AccountPlace(server: server, interface: interface, temporary: temporary), local = LocalPlace(interface: interface, folder: folder, store: localStore)
        let isLocal = LocalKeeper.isOn && defaults.string(forKey: Self.key) == PlaceKind.local.rawValue && local.keeper.isUsed
        self.account = account
        self.local = local
        self.defaults = defaults
        self.reminders = reminders
        let who = account.signIn.account
        let pushing = push.map { parts in
            Pushing(addresses: parts.addresses, notices: parts.notices, store: parts.store, kept: parts.kept,
                           server: AccountPushServer(server: AppServer(server), account: who), kind: SystemPushKind.now,
                           people: { [weak who, weak reminders] in Self.sitting(who, reminders) }, reminds: { [weak reminders] in reminders?.reminds() },
                           leaves: { [weak reminders] in Task { await reminders?.leaves() } },
                           isPageUp: { AppDelegate.isPageUp?() ?? false })
        }
        self.pushing = pushing
        reminders.limit = { [weak pushing] in pushing?.until }
        reminders.changed = { [weak pushing] in Task { await pushing?.look() } }
        // Before the first page, for which a sign-out that was cut off goes on.
        account.signIn.signedOut = { [weak reminders, weak pushing] in
            reminders?.clear(.account)
            pushing?.clear()
        }
        reminders.turn = { [weak who] in who?.turn ?? 0 }
        who.doubted = { [weak reminders] in reminders?.hold($0) }
        who.identified = { [weak reminders] in reminders?.identified($0) }
        account.signIn.account.moved = { [weak pushing] in Task { await pushing?.look() } }
        shown = isLocal ? .local : .account
        if isLocal { account.goesOnWithoutPage() }
        shell = isLocal ? local.page() : account.page(hasPlaces: LocalKeeper.isOn)
        shell.bridge.places = self
        shell.page.offers = offers
        account.clearing.offers = offers
        account.scheme.localEngine = { [weak local] in LocalKeeper.isOn ? await local?.keeper.forAccount() : nil }
        account.window = { [weak self] in self?.shell.viewIfLoaded?.window }
        interface.watch([account.scheme, local.scheme]) { [weak self] in self?.shell }
        if pushing != nil {
            AppDelegate.isPageUp = { [weak self] in self?.isAccountUp ?? false }
            account.signedIn = { [weak self] in self?.look() }
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }
            // What did not get to the server is sent again.
            EngineNetwork.shared.whenBack { [weak self] in Task { @MainActor in self?.look() } }
            // The address is asked of iOS at every start.
            look()
        }
        if LocalKeeper.isOn {
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak reminders] _ in
                MainActor.assumeIsolated {
                    guard let reminders else { return }
                    Task { await reminders.refresh() }
                }
            }
        }
        guard isLocal else { return }
        Task { [weak self] in
            guard let self else { return }
            // Else the person would have a page that can neither show anything nor lead away.
            // Of a newer version it stays: the page says why.
            do { _ = try await local.keeper.ready() } catch {
                if !local.keeper.newer.isSo { await move(to: .account, at: nil, isChosen: false) }
            }
        }
    }

    var hasLocalPages: Bool { local.keeper.isUsed }

    func look() {
        guard let pushing else { return }
        Task { await pushing.look() }
    }

    private static func sitting(_ account: Account?, _ reminders: Reminders?) -> Pushing.Sitting {
        guard let account else { return .unknown }
        // Not readable, as before the first unlock, is not "nobody".
        do {
            guard let device = try account.kept.device(), device.refresh != nil else { return .nobody }
            // What the server is told of the lists cannot be said then.
            guard reminders?.isReadable != false else { return .unknown }
            return .somebody(device: device.id, turn: account.turn)
        } catch { return .unknown }
    }

    /// The account's page is in front, has something to show, and is past the sign-in.
    var isAccountUp: Bool {
        shown == .account && !isMoving && shell.pageIsShown && shell.isInFront && account.signIn.isFinished && account.signIn.account.isSignedIn
    }

    /// A push has come with the app in front. True: the page hears of it, and nothing is to be shown.
    func tellsOfNews() -> Bool {
        guard isAccountUp else { return false }
        shell.bridge.send("notices.changed", [:])
        return true
    }

    /// `places.list`. Nothing of the server or of an engine is waited for.
    var list: [[String: Any]] {
        let name = account.signIn.account.signedInName
        return [["id": PlaceKind.local.rawValue, "kind": PlaceKind.local.rawValue, "name": "", "used": local.keeper.isUsed],
                ["id": PlaceKind.account.rawValue, "kind": PlaceKind.account.rawValue, "name": name ?? "", "used": name != nil]]
    }

    /// An address of the interface, from a path the page gave. Nil for anything else.
    static func address(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"), path.utf8.count <= 2048,
              let url = URL(string: path, relativeTo: AppScheme.start)?.absoluteURL else { return nil }
        guard case .file(let file) = AppScheme.route(url), AppScheme.isPage(file) else { return nil }
        return url
    }

    /// `places.open`. It returns before the page goes, and fails while everything is still as it was.
    func open(_ kind: PlaceKind, at start: URL? = nil) async throws {
        guard kind != shown, !isMoving else { return }
        isMoving = true
        Self.log.debug("asked for: \(kind.rawValue, privacy: .public)")
        if kind == .local {
            do { _ = try await local.keeper.ready() } catch {
                isMoving = false
                throw error
            }
            Self.log.debug("the engine is ready")
        }
        Task {
            isMoving = false
            await move(to: kind, at: start, isChosen: true)
        }
    }

    /// A notice was tapped: the place of its to-do, at the to-do's page. A page that is up goes there by itself.
    func follow(_ path: String, in kind: PlaceKind) async {
        // Without places there are pushed notices all the same, and they lead to the account's.
        guard LocalKeeper.isOn || kind == .account, let url = Self.address(path) else { return }
        // The other place may just be opened.
        for _ in 0..<500 where isMoving { try? await Task.sleep(for: .milliseconds(20)) }
        // A place that cannot be opened leaves the page as it is.
        if kind != shown {
            do { try await open(kind, at: url) } catch {
                // No page asked, so none says why nothing comes.
                if (error as? Engine.Failure)?.code == .newer { shell.tell(Self.notOpened(error)) }
            }
        } else if shell.pageIsShown {
            shell.bridge.send("nav.open", ["path": path])
        } else {
            shell.page.load(url)
        }
    }

    /// `isChosen`: by the person, so that the next start begins there too.
    private func move(to kind: PlaceKind, at start: URL?, isChosen: Bool) async {
        guard kind != shown, !isMoving else { return }
        isMoving = true
        defer { isMoving = false }
        let old = shell
        if let url = old.page.webView.url, case .file(let file) = AppScheme.route(url), AppScheme.isPage(file) { left[shown] = url }
        Self.log.debug("the move starts: \(kind.rawValue, privacy: .public)")
        await old.cover()
        Self.log.debug("the page is covered")
        old.page.close()
        let next = start ?? left[kind] ?? AppScheme.start, new: ShellController
        switch kind {
        case .local:
            account.pageGoes()
            new = local.page(at: next)
        case .account:
            local.keeper.settle()
            // What is left of it the new page clears before anything else.
            await account.signIn.hasLeft()
            new = account.page(at: next, hasPlaces: true)
        }
        new.bridge.places = self
        new.page.offers = offers
        shown = kind
        shell = new
        Self.log.debug("the move ends: \(kind.rawValue, privacy: .public)")
        if isChosen { defaults.set(kind.rawValue, forKey: Self.key) }
    }

    /// The engine of the pages without an account is closed. For tests.
    func close() async { await local.keeper.close() }
}

/// What there is of the account for as long as the app runs, whether its page is shown or not.
@MainActor final class AccountPlace {
    let signIn: SignIn
    let scheme: AppScheme
    let clearing: Clearing
    private let server: URL
    private let store: WKWebsiteDataStore
    private let interface: StartInterface
    private weak var shell: ShellController?
    private var hasBegun = false
    /// A sign-in is finished, or one is over.
    var signedIn: () -> Void = {}
    /// The app's window, for the system's sheets.
    var window: () -> UIWindow? = { nil }

    init(server: URL, interface: StartInterface, temporary: URL = .temporaryDirectory) {
        let kept = ServerData(server: server), store = kept.web, app = AppServer(server)
        kept.keepWebOutOfBackups()
        let scheme = AppScheme(server: server, files: interface.files, store: store)
        let clearing = Clearing(mark: kept.signingOut, store: store, temporary: temporary), sheet = SystemSheet(), apple = SystemAppleSheet(), saver = SystemFolderSaver()
        let signIn = SignIn(server: app, account: Account(server: app, kept: kept.credentials), scheme: scheme, sheet: sheet, apple: apple, clearing: clearing)
        self.server = server
        self.store = store
        self.interface = interface
        self.scheme = scheme
        self.clearing = clearing
        self.signIn = signIn
        window = { [weak self] in self?.shell?.viewIfLoaded?.window }
        clearing.page = { [weak self] in self?.shell?.page.webView }
        saver.window = { [weak self] in self?.window() }
        sheet.window = { [weak self] in self?.window() }
        apple.window = { [weak self] in self?.window() }
        signIn.changed = { [weak self] user in
            self?.shell?.bridge.send("account.changed", ["user": user ?? NSNull()])
            self?.signedIn()
        }
        if EngineKeeper.isOn {
            let keeper = EngineKeeper(account: signIn.account, origin: app.origin)
            keeper.token = { [weak signIn] in await signIn?.tokenForEngine(of: $0, fresh: $1) ?? .none }
            keeper.saver = saver
            keeper.changed = { [weak self] in self?.shell?.bridge.send("copies.changed", ["space": $0, "state": $1]) }
            scheme.engine = { [weak keeper, weak signIn] in signIn?.isBetween == false ? await keeper?.ready() : nil }
            scheme.isEngineHeld = { [weak keeper] in keeper?.isLeaving == true }
            keeper.isWriting = { [weak scheme] in (scheme?.writing ?? 0) > 0 }
            signIn.keeper = keeper
        }
        NotificationCenter.default.addObserver(forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil, queue: .main) { [weak signIn] _ in
            MainActor.assumeIsolated { signIn?.appleTells() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak signIn] _ in
            MainActor.assumeIsolated { signIn?.wake() }
        }
    }

    /// The app starts with the other place.
    func goesOnWithoutPage() {
        begin(nil)
        pageGoes()
    }

    /// Nothing more is said to the page there was, nor cleared in it: the next one does that before anything else.
    func pageGoes() {
        shell = nil
        clearing.pageGoes()
    }

    /// Before each page: something of a sign-out may be left that only a page can clear.
    private func begin(_ content: WKUserContentController?) {
        signIn.goOn(content)
        guard !hasBegun else { return }
        hasBegun = true
        signIn.keeper?.follow()
    }

    func page(at start: URL? = nil, hasPlaces: Bool = false) -> ShellController {
        let bridge = ShellBridge(place: .account, hasPlaces: hasPlaces)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PBDirect") { return Shell.direct(server, store, bridge) }
        #endif
        bridge.signIn = signIn
        bridge.ready = { [interface] in interface.ready() }
        bridge.parts = self
        let new = Shell.page(scheme, store, bridge, at: start) { begin($0.userContentController) }
        new.newer = signIn.keeper?.newer
        shell = new
        clearing.pageComes()
        return new
    }
}

/// The pages of this device without an account. They have a web storage of their own, so that nothing that is cleared for
/// the account needs an exception for them, and no server.
@MainActor final class LocalPlace {
    /// Never another one: what is typed and not saved would be out of sight.
    static let storage = UUID(uuidString: "3F6581F3-E2AD-4F7D-B3A3-C4DB07398230")!

    let keeper: LocalKeeper
    let scheme: AppScheme
    private let store: WKWebsiteDataStore
    private let interface: StartInterface

    init(interface: StartInterface, folder: URL, store: WKWebsiteDataStore? = nil) {
        let keeper = LocalKeeper(folder: folder), store = store ?? WKWebsiteDataStore(forIdentifier: Self.storage)
        // Its own address in place of a server's: no request is ever sent there.
        let scheme = AppScheme(server: AppScheme.start, files: interface.files, store: store, place: .local)
        scheme.engine = { [weak keeper] in try? await keeper?.ready() }
        keeper.isWriting = { [weak scheme] in (scheme?.writing ?? 0) > 0 }
        self.keeper = keeper
        self.scheme = scheme
        self.store = store
        self.interface = interface
    }

    func page(at start: URL? = nil) -> ShellController {
        let bridge = ShellBridge(place: .local, hasPlaces: true)
        bridge.ready = { [interface] in interface.ready() }
        bridge.parts = self
        let new = Shell.page(scheme, store, bridge, at: start)
        new.newer = keeper.newer
        return new
    }
}

extension Places {
    /// What is said of a place that did not open.
    static func notOpened(_ error: any Error) -> String {
        if (error as? Engine.Failure)?.code == .newer {
            return String(localized: "A newer version of the app saved what is on this device. Update the app to open it.", bundle: Words.bundle)
        }
        let isFull = (error as? Engine.Failure)?.code == .diskFull || (error as? CocoaError)?.code == .fileWriteOutOfSpace
        return isFull ? String(localized: "This could not be opened: there is no space left on this device.", bundle: Words.bundle)
            : String(localized: "This could not be opened. Try again.", bundle: Words.bundle)
    }
}

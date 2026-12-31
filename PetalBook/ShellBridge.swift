import GameController
import UIKit
import WebKit

/// `window.petalbookShell`, the contract with the web: Core's `docs/design/apps.md` §7. Only what is made is listed.
@MainActor final class ShellBridge: NSObject, WKScriptMessageHandlerWithReply {
    enum Refusal: String, Error { case unsupported, denied, failed, unsent, canceled, offline, gone, newer, tooLarge = "too_large", diskFull = "disk_full" }

    /// Without the entries there is no bar to draw: the web then draws its own.
    static var calls: [String] { listed(in: .account, hasPlaces: false) }
    /// In the place without an account there is nothing of one. `hasPlaces`: the other place can be opened from here.
    static func listed(in place: PlaceKind, hasPlaces: Bool) -> [String] {
        var all = ["shell.info", "link.openExternal", "theme.set", "theme.colors", "language.set", "app.ready", "app.shown", "statusbar.share", "nav.layers", "share.open"]
        if place == .account { all += account + copies }
        if hasPlaces { all += ofPlaces + ofReminders }
        // In every build: notices are pushed to it with places or without.
        if place == .account { all += ofPush }
        if !NavEntry.all.isEmpty { all += ["nav.bar", "nav.page", "menu.choose"] }
        return all
    }
    nonisolated static func events(in place: PlaceKind, hasPlaces: Bool) -> [String] {
        var all = ["nav.select", "nav.back", "insets", "keyboard", "keyboard.hardware", "app.state"]
        if hasPlaces || place == .account { all.append("nav.open") }
        if place == .account { all.append("account.changed") }
        if place == .account { all.append("notices.changed") }
        if place == .account, EngineKeeper.isOn { all.append("copies.changed") }
        return all
    }
    private static let ofPlaces = ["places.list", "places.open"]
    private static let ofReminders = ["reminders.set", "reminders.settings"]
    private static let ofPush = ["push.state", "push.enable", "notices.keep"]
    /// Of the spaces kept on this device.
    private static let copies = EngineKeeper.isOn ? ["copies.set", "copies.export", "account.signOut.export", "account.signOut.everything", "account.signOut.leave"] : []
    private static let account = ["account.signIn", "account.renew", "account.reauthenticate", "account.signOut", "account.signOut.keep", "unsent.changed", "signin.external", "signin.finish"]
    private static let handler = "petalbookShell"
    private static let emit = "petalbookShellEmit"
    private static let starts = "document.starts"
    /// Every request of the page names it, and a server with a lowest version refuses an app that does not say its own.
    private static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    let place: PlaceKind
    let hasPlaces: Bool
    weak var shell: ShellController?
    weak var places: Places?
    /// What the page needs for as long as it is there, and that does not hold it.
    var parts: AnyObject?
    /// The other place is coming over this page: nothing more is sent from it.
    private var isLeft = false
    /// What is being fetched to be sent. The page asks for one at a time: a new one ends the one before.
    private var sending: Task<Void, any Error>?
    var shareLimit = SendOut.mostBytes
    var desk: any DeskKeyboard = SystemDeskKeyboard()
    /// The first screen of the interface is there.
    var ready: () -> Void = {}
    var signIn: SignIn?
    private var isActive: Bool?
    private var sent: ShellInsets?
    private var sentKeyboard: CGFloat = 0
    private var keyboardGoes: Task<Void, Never>?
    /// What the document has last heard of a keyboard on the desk. Nil: nothing yet.
    private var sentDesk: Bool?
    /// A new document hears them in the answer to its start, not twice.
    private var starting = false

    init(place: PlaceKind = .account, hasPlaces: Bool = false) {
        self.place = place
        self.hasPlaces = hasPlaces
        super.init()
    }

    private var script: String { """
        (() => {
          const port = webkit.messageHandlers.\(Self.handler)
          const handlers = {}
          let insets = null
          let keyboard = null
          let hardware = null
          const emit = (name, payload) => {
            if (name === 'insets') insets = payload
            // Who starts to listen later has nothing to move along with.
            if (name === 'keyboard') keyboard = { height: payload.height, duration: 0, curve: payload.curve }
            if (name === 'keyboard.hardware') {
              // Once for each change, also where the document's start and a change cross.
              if (hardware?.present === payload.present) return
              hardware = payload
            }
            for (const handler of [...(handlers[name] ?? [])]) handler(payload)
          }
          Object.defineProperty(window, '\(Self.emit)', { value: emit })
          const shell = {
            bridge: 1, platform: 'ios', os: 'ios', version: '\(Self.version)', place: '\(place.rawValue)',
            calls: Object.freeze(\(Self.listed(in: place, hasPlaces: hasPlaces))), events: Object.freeze(\(Self.events(in: place, hasPlaces: hasPlaces))),
            call: async (name, payload) => {
              const answer = await port.postMessage({ name: String(name), payload: payload ?? {} })
              if (answer.code) throw { code: answer.code, message: answer.code }
              return answer.result
            },
            on: (name, handler) => {
              const all = (handlers[name] ??= new Set())
              all.add(handler)
              if (name === 'insets' && insets) handler(insets)
              if (name === 'keyboard' && keyboard) handler(keyboard)
              if (name === 'keyboard.hardware' && hardware) handler(hardware)
              return () => void all.delete(handler)
            },
          }
          Object.defineProperty(window, 'petalbookShell', { value: Object.freeze(shell) })
          // A new document: the bar goes until it is asked for, and the page hears what the shell covers.
          port.postMessage({ name: '\(Self.starts)', payload: {} }).then((a) => { if (a.result) emit('insets', a.result) })
        })()
        """ }

    func add(to configuration: WKWebViewConfiguration) {
        let content = configuration.userContentController
        content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addScriptMessageHandler(self, contentWorld: .page, name: Self.handler)
        content.addUserScript(WKUserScript(source: PageStill.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        content.add(PageStill(self), contentWorld: .defaultClient, name: PageStill.handler)
        NotificationCenter.default.addObserver(self, selector: #selector(comesToTheFront), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leavesTheFront), name: UIApplication.didEnterBackgroundNotification, object: nil)
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            NotificationCenter.default.addObserver(self, selector: #selector(deskChanges), name: name, object: nil)
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let frame = message.frameInfo
        do {
            // A page that was left may still speak.
            guard message.webView === shell?.page.webView, Self.mayCall(isMainFrame: frame.isMainFrame, scheme: frame.securityOrigin.protocol, host: frame.securityOrigin.host), let body = message.body as? [String: Any], let name = body["name"] as? String,
                  let payload = body["payload"] as? [String: Any] else { throw Refusal.denied }
            if name == "menu.choose" { return (["result": try await choose(payload)], nil) }
            if name == "share.open" {
                try await share(payload)
                return (["result": NSNull()], nil)
            }
            if Self.ofPlaces.contains(name) { return (["result": try await answerOfPlaces(name, payload)], nil) }
            if Self.ofReminders.contains(name) { return (["result": try await answerOfReminders(name, payload)], nil) }
            if Self.ofPush.contains(name) { return (["result": try await answerOfPush(name, payload, places?.pushing)], nil) }
            if Self.copies.contains(name) { return (["result": try await answerOfCopies(name, payload)], nil) }
            return (["result": Self.account.contains(name) ? try await answerOfAccount(name, payload) : try answer(name, payload)], nil)
        } catch {
            return (["code": Self.refusal(error).rawValue], nil)
        }
    }

    /// Only the interface in the app, never a frame in it.
    nonisolated static func mayCall(isMainFrame: Bool, scheme: String, host: String) -> Bool {
        isMainFrame && scheme == AppScheme.scheme && host == "app"
    }

    func answer(_ name: String, _ payload: [String: Any]) throws -> Any {
        switch name {
        case "shell.info":
            #if DEBUG
            let channel = "development"
            #elseif TEST_BUILD
            let channel = "test"
            #else
            let channel = "release"
            #endif
            let info = Bundle.main.infoDictionary
            return ["app": Self.version, "build": info?["CFBundleVersion"] as? String ?? "",
                    "bridge": 1, "os": "ios", "channel": channel]
        case "link.openExternal":
            guard let text = payload["url"] as? String, text.utf8.count <= 4096, let url = URL(string: text), let page = shell?.page else { throw Refusal.denied }
            guard page.openOutside(url) else { throw Refusal.denied }
        case "nav.bar":
            guard let active = payload["active"] as? String, NavEntry.all.contains(where: { $0.id == active }),
                  let visible = Self.bool(payload["visible"]), let canCreate = Self.bool(payload["canCreate"]),
                  Self.bool(payload["unread"]) == nil, let unread = payload["unread"] as? Int, unread >= 0 else { throw Refusal.denied }
            let room = Self.bool(payload["room"])
            guard room != nil || payload["room"] == nil else { throw Refusal.denied }
            shell?.set(NavBar(active: active, visible: visible, unread: unread, canCreate: canCreate, room: room))
        case "nav.page":
            // Before anything is refused: a secret is not to be seen whatever else is wrong with it.
            shell?.ground.hides(theEntryOnTheScreen: payload["private"] != nil && Self.bool(payload["private"]) != false)
            shell?.pageIsFirst = Self.bool(payload["first"]) == true
            guard payload["private"] == nil || Self.bool(payload["private"]) != nil,
                  payload["first"] == nil || Self.bool(payload["first"]) != nil else { throw Refusal.denied }
            // The rest of it is for an app that keeps pictures of the pages.
            switch PageMotion.read(payload) {
            case nil: throw Refusal.denied
            case .nothing: break
            case .still: shell?.pageMotion = nil
            case .moves(let motion): shell?.pageMotion = motion
            }
        case "theme.set":
            guard let theme = (payload["mode"] as? String).flatMap(Theme.init) else { throw Refusal.denied }
            shell?.set(theme)
        case "theme.colors":
            guard let palette = AppPalette(payload) else { throw Refusal.denied }
            // Kept also with no window to draw in.
            if let shell { shell.set(palette) } else { Look.shared.take(palette) }
        case "language.set":
            guard let tag = payload["tag"] as? String, Words.use(tag) else { throw Refusal.denied }
            PushCategories.register()
            shell?.nameEntries()
        case "statusbar.share":
            guard let on = Self.bool(payload["on"]) else { throw Refusal.denied }
            shell?.share(on)
        case "nav.layers":
            guard let open = Self.bool(payload["open"]) else { throw Refusal.denied }
            shell?.layersOpen = open
        case "app.ready":
            ready()
        case "app.shown":
            Opening.log.debug("the page says app.shown")
            shell?.pageIsShown = true
            shell?.opening?.shown()
            shell?.page.hasSomethingToShow()
            if place == .account { places?.look() }
        case Self.starts:
            starting = true
            sentKeyboard = 0
            keyboardGoes?.cancel()
            shell?.documentStarts()
            starting = false
            sentDesk = nil
            tellDesk(desk.isConnected)
            sent = shell?.insets
            return (sent ?? ShellInsets()).payload
        default:
            throw Refusal.unsupported
        }
        return NSNull()
    }

    /// What an entry of the bar offers, in the system's menu. The texts and what is offered are the web's.
    func choose(_ payload: [String: Any]) async throws -> [String: Any] {
        guard let entry = payload["entry"] as? String, NavEntry.all.contains(where: { $0.id == entry }),
              let all = payload["choices"] as? [[String: Any]], !all.isEmpty, all.count <= 20, let shell else { throw Refusal.denied }
        let choices = try all.map { one in
            func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty || $0.utf8.count > 1000 ? nil : $0 } }
            guard let id = text(one["id"]), let label = text(one["label"]) else { throw Refusal.denied }
            return Choice(id: id, label: label, detail: text(one["detail"]), symbol: text((one["icon"] as? [String: Any])?["ios"]),
                          isDisabled: Self.bool(one["disabled"]) ?? false)
        }
        guard Set(choices.map(\.id)).count == choices.count else { throw Refusal.denied }
        do {
            let id = try await shell.choose(choices, at: entry)
            // What was chosen was not pressed in the page. WebKit brings the keyboard up for a field that the page then opens
            // only when the web view has the input, which it has not before the first tap on a field.
            if id != nil { shell.page.webView.becomeFirstResponder() }
            return ["id": id ?? NSNull()]
        } catch {
            throw Refusal.failed
        }
    }

    /// `share.open`: the files are fetched first, and it returns once the system's sheet is open. What becomes of the sheet
    /// the page is not told, and closing it is no error.
    func share(_ payload: [String: Any]) async throws {
        guard let sent = SendOut.read(payload), let shell, shell.isInFront, !isLeft else { throw Refusal.denied }
        sending?.cancel()
        let limit = shareLimit
        // Who asks: the sheet is not opened once they have signed out.
        let whose = shell.page.scheme?.person
        // A download under way is given up as they do.
        shell.page.scheme?.personGoes = { [weak self] in self?.documentEnds() }
        let task = Task {
            var folder: URL?
            do {
                var items: [Any] = []
                switch sent.content {
                case .words(let text, let url):
                    items = [text, url as Any?].compactMap { $0 }
                case .files(let files):
                    guard let scheme = shell.page.scheme else { throw Refusal.failed }
                    let all = try SendFolder.make()
                    folder = all
                    var total = 0
                    for (index, file) in files.enumerated() {
                        // Each in a folder of its own: two may have one name.
                        let own = all.appending(path: String(index))
                        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                        let to = own.appending(path: SendOut.fileName(file.name))
                        total += try await scheme.fetch(file.url, to: to, limit: limit - total)
                        items.append(to)
                    }
                }
                // Without a title the system makes a better preview of the thing itself.
                if let title = sent.title { items[0] = SentItem(items[0], title: title) }
                try await shell.offer(items, at: sent.at) {
                    guard shell.page.scheme?.person == whose else { throw CancellationError() }
                    // From here the sheet may hold them, also one that comes late: they stay as after any sheet.
                    if let folder { SendFolder.removeLater(folder) }
                    folder = nil
                }
            } catch {
                if let folder { try? FileManager.default.removeItem(at: folder) }
                throw error
            }
        }
        sending = task
        do { try await task.value } catch { throw SendOut.refusal(error) }
    }

    /// The page that asked is gone: nothing of it comes over the next one.
    func documentEnds() {
        sending?.cancel()
        sending = nil
    }

    /// The page is left for the other place. A page that is covered is not shown again.
    func placeGoes() {
        isLeft = true
        documentEnds()
    }

    static func refusal(_ error: any Error) -> Refusal {
        switch error as? EngineKeeper.Refusal {
        case .unsent: .unsent
        case .diskFull: .diskFull
        case .canceled: .canceled
        case .failed: .failed
        case .newer: .newer
        // `places.open` passes on what the engine says.
        case nil: (error as? Engine.Failure)?.code == .newer ? .newer : error as? Refusal ?? .failed
        }
    }

    func answerOfPlaces(_ name: String, _ payload: [String: Any]) async throws -> Any {
        guard hasPlaces, let places else { throw Refusal.unsupported }
        if name == "places.list" { return places.list }
        guard let kind = (payload["id"] as? String).flatMap({ PlaceKind(rawValue: $0) }) else { throw Refusal.denied }
        var start: URL?
        if let path = payload["path"], !(path is NSNull) {
            guard let text = path as? String, let address = Places.address(text) else { throw Refusal.denied }
            start = address
        }
        try await places.open(kind, at: start)
        return NSNull()
    }

    func answerOfReminders(_ name: String, _ payload: [String: Any]) async throws -> Any {
        guard hasPlaces, let places else { throw Refusal.unsupported }
        if name == "reminders.settings" {
            // The other page, `exact`, is Android's: here they always come at the minute.
            guard payload["of"] as? String == "notices", let url = URL(string: UIApplication.openNotificationSettingsURLString) else { throw Refusal.denied }
            guard await UIApplication.shared.open(url) else { throw Refusal.failed }
            return NSNull()
        }
        guard let list = Reminder.read(payload["items"]), payload["ask"] == nil || Self.bool(payload["ask"]) != nil else { throw Refusal.denied }
        // Of the account's list alone: the server says nothing of the local place's.
        var asOf: String?
        if place == .account, let value = payload["asOf"], !(value is NSNull) {
            guard let text = Reminder.asOf(value) else { throw Refusal.denied }
            asOf = text
        }
        let notices = try await places.reminders.set(list, of: place, asOf: asOf, asks: Self.bool(payload["ask"]) == true)
        return ["notices": notices.rawValue, "exact": true] as [String: Any]
    }

    /// The page never sees an address or a key.
    func answerOfPush(_ name: String, _ payload: [String: Any], _ pushing: Pushing?) async throws -> Any {
        guard place == .account else { throw Refusal.unsupported }
        switch name {
        case "push.state":
            return ["state": await pushing?.state() ?? "unavailable"]
        case "push.enable":
            return ["state": await pushing?.enable() ?? "unavailable"]
        case "notices.keep":
            guard let unread = payload["unread"] as? [String], unread.count <= 100, unread.allSatisfy(Pushed.isID) else { throw Refusal.denied }
            await pushing?.keep(Set(unread))
            return NSNull()
        default:
            throw Refusal.unsupported
        }
    }

    func answerOfCopies(_ name: String, _ payload: [String: Any]) async throws -> Any {
        guard let signIn, let keeper = signIn.keeper else { throw Refusal.unsupported }
        // In a sign-in that is not finished the page is not the account's.
        guard !signIn.isBetween, let space = payload["space"] as? String, !space.isEmpty, space.utf8.count <= 64 else { throw Refusal.denied }
        switch name {
        case "copies.set":
            let sure = Self.bool(payload["sure"])
            guard let keep = Self.bool(payload["keep"]), sure != nil || payload["sure"] == nil else { throw Refusal.denied }
            try await keeper.set(space, keep: keep, sure: sure ?? false)
        case "copies.export":
            try await keeper.export(space)
        default:
            throw Refusal.unsupported
        }
        return NSNull()
    }

    func answerOfAccount(_ name: String, _ payload: [String: Any]) async throws -> Any {
        guard let signIn else { throw Refusal.unsupported }
        /// A text of the payload that may be missing, and is not empty.
        func text(_ name: String) throws -> String? {
            guard let value = payload[name], !(value is NSNull) else { return nil }
            guard let text = value as? String, !text.isEmpty, text.utf8.count <= 2048 else { throw Refusal.denied }
            return text
        }
        switch name {
        case "account.signIn":
            let again = Self.bool(payload["again"])
            guard again != nil || payload["again"] == nil else { throw Refusal.denied }
            return await signIn.begin(again: again ?? false)
        case "account.renew":
            return ["result": await signIn.renew().rawValue]
        case "account.signOut":
            let keep = Self.bool(payload["keep"])
            guard keep != nil || payload["keep"] == nil else { throw Refusal.denied }
            var changes = (payload["changes"] as? String).flatMap(EngineKeeper.Changes.init)
            guard changes != nil || payload["changes"] == nil, changes != .everything else { throw Refusal.denied }
            // Beside `discard` alone, and it has no word of its own.
            let everything = Self.bool(payload["everything"])
            guard everything != nil || payload["everything"] == nil else { throw Refusal.denied }
            if everything == true {
                guard changes == .discard else { throw Refusal.denied }
                changes = .everything
            }
            try await signIn.signOut(keep: keep, changes: changes)
        case "unsent.changed":
            guard Self.bool(payload["count"]) == nil, let count = payload["count"] as? Int, count >= 0 else { throw Refusal.denied }
            signIn.unsent = count
        case "signin.finish":
            return await signIn.finish()
        case "signin.external":
            guard let provider = try text("provider") else { throw Refusal.denied }
            return await signIn.go(.init(provider: provider, address: try text("address"), invite: try text("invite"),
                                         link: try text("link"), isNative: try text("native") == "apple"))
        case "account.reauthenticate":
            guard let provider = try text("provider") else { throw Refusal.denied }
            return await signIn.go(.init(provider: provider, tenant: try text("tenant"), isAgain: true, isNative: try text("native") == "apple"))
        default:
            throw Refusal.unsupported
        }
        return NSNull()
    }

    /// The notification says which way it went: the last keyboard is gone, or the first has come. `GCKeyboard` itself may
    /// not say so yet. The system does not say on which thread it posts this.
    @objc private nonisolated func deskChanges(_ note: Notification) {
        let present = note.name == .GCKeyboardDidConnect
        guard !Thread.isMainThread else { return MainActor.assumeIsolated { tellDesk(present) } }
        Task { @MainActor [weak self] in self?.tellDesk(present) }
    }

    /// `keyboard.hardware`: to a new document, and then only what has changed.
    private func tellDesk(_ present: Bool) {
        guard present != sentDesk else { return }
        sentDesk = present
        send("keyboard.hardware", ["present": present])
    }

    @objc func comesToTheFront() {
        setActive(true)
        // One may have come or gone with no word of it, also while the app was only covered.
        tellDesk(desk.isConnected)
    }
    @objc private func leavesTheFront() { setActive(false) }

    /// `app.state`: the app came to the front, or left it.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        send("app.state", ["active": active])
    }

    /// A number is not a truth value, though both arrive as `NSNumber`.
    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// The whole set in one event, and only when something changed.
    func setInsets(_ insets: ShellInsets) {
        guard !starting, insets != sent else { return }
        sent = insets
        send("insets", insets.payload)
    }

    /// Before the keyboard moves, once for each height it comes to rest at: `KeyboardMove`.
    /// While the window turns the system says that it is gone, with no animation, and some milliseconds later that it is
    /// there. The page would change its layout twice, so such an end is only said once it lasts.
    func setKeyboard(_ move: KeyboardMove) {
        keyboardGoes?.cancel()
        guard move.height == 0, move.duration == 0 else { return tell(move) }
        keyboardGoes = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled { self?.tell(move) }
        }
    }

    private func tell(_ move: KeyboardMove) {
        guard move.height != sentKeyboard else { return }
        sentKeyboard = move.height
        send("keyboard", ["height": move.height, "duration": (move.duration * 1000).rounded(), "curve": move.curve, "began": move.began])
    }

    /// `data-page-still` on `<html>`: the page brings what is written in into view itself (Core's `apps.md` §7.8). It is told
    /// without an answer, so that it is known before anything the page does next is drawn.
    private final class PageStill: NSObject, WKScriptMessageHandler {
        static let handler = "petalbookPageStill"
        static let script = """
            (() => {
              const root = document.documentElement
              const tell = () => webkit.messageHandlers.\(handler).postMessage(root.hasAttribute('data-page-still'))
              new MutationObserver(tell).observe(root, { attributeFilter: ['data-page-still'] })
              tell()
            })()
            """
        weak var bridge: ShellBridge?
        init(_ bridge: ShellBridge) { self.bridge = bridge }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let shell = bridge?.shell, message.webView === shell.page.webView, message.frameInfo.isMainFrame else { return }
            shell.pageIsStill = message.body as? Bool ?? false
        }
    }

    func send(_ event: String, _ payload: [String: Any]) {
        shell?.page.webView.callAsyncJavaScript("window.\(Self.emit)?.(name, payload)", arguments: ["name": event, "payload": payload], in: nil, in: .page)
    }
}

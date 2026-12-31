import Foundation
import SwiftUI
import Testing
import WebKit
@testable import PetalBook

/// What the places are, without an engine.
@MainActor struct PlaceRuleTests {
    @Test(arguments: [("/", "petalbook://app/"), ("/login", "petalbook://app/login"), ("/s/a?x=1#b", "petalbook://app/s/a?x=1#b")])
    func aPathOfTheInterfaceIsOpened(_ path: String, _ address: String) {
        #expect(Places.address(path)?.absoluteString == address)
    }

    @Test(arguments: ["", "login", "//elsewhere.example/", "/\\elsewhere.example", "https://elsewhere.example/", "petalbook://app/", "/api/me", "/device/api/spaces",
                      "/device/local/api/spaces", "/oauth/authorize", "/../api/me", "/assets/index-a.js"])
    func anythingElseIsNot(_ path: String) { #expect(Places.address(path) == nil) }

    @Test func eachPlaceListsWhatItHas() {
        let local = ShellBridge.listed(in: .local, hasPlaces: true), account = ShellBridge.listed(in: .account, hasPlaces: true)
        for start in ["account.", "signin.", "passkey.", "copies.", "unsent."] { #expect(!local.contains { $0.hasPrefix(start) }, "\(start)") }
        #expect(!ShellBridge.events(in: .local, hasPlaces: true).contains { $0.hasPrefix("account.") || $0.hasPrefix("copies.") })
        for name in ["places.list", "places.open", "shell.info", "app.ready", "app.shown", "language.set", "reminders.set", "reminders.settings"] {
            #expect(local.contains(name) && account.contains(name), "\(name)")
        }
        #expect(account.contains("account.signIn"))
        #expect(ShellBridge.events(in: .account, hasPlaces: true).contains("account.changed"))
        for place in [PlaceKind.local, .account] { #expect(ShellBridge.events(in: place, hasPlaces: true).contains("nav.open")) }
        // A build without these pages says nothing of them.
        // A tap on a pushed notice leads there, with places or without.
        #expect(ShellBridge.events(in: .account, hasPlaces: false).contains("nav.open"))
        #expect(!ShellBridge.listed(in: .account, hasPlaces: false).contains { $0.hasPrefix("reminders.") })
        #expect(!ShellBridge.listed(in: .account, hasPlaces: false).contains { $0.hasPrefix("places.") })
    }

    @Test func aPlaceThatIsNotListedIsNotAnswered() async {
        for (name, payload) in [("places.list", [:]), ("places.open", ["id": "local"])] as [(String, [String: Any])] {
            await #expect(throws: ShellBridge.Refusal.unsupported) { _ = try await ShellBridge().answerOfPlaces(name, payload) }
        }
    }

    @Test func thePagesAreInTheBackupAndWhatIsMadeFromThemIsNot() throws {
        let folder = URL.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!LocalFolder.isUsed(folder))
        // Again, as at every start.
        for _ in 0..<2 {
            _ = try LocalFolder.prepare(folder)
            // A new address: one that was asked keeps its answer.
            let place = URL(filePath: folder.path(percentEncoded: false)), state = place.appending(path: "state")
            #expect(try place.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true)
            #expect(try state.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
        // Made anew while the app runs, as the engine might.
        let state = folder.appending(path: "state")
        try FileManager.default.removeItem(at: state)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        _ = try LocalFolder.prepare(folder)
        #expect(try URL(filePath: state.path(percentEncoded: false)).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // The folder alone has no pages.
        #expect(!LocalFolder.isUsed(folder))
        try Data().write(to: folder.appending(path: "local.db"))
        #expect(LocalFolder.isUsed(folder))
    }

    @Test func theFoldersOfThePlacesAreApart() {
        let account = EngineFolder.standard.path(), local = LocalFolder.standard.path()
        #expect(!local.hasPrefix(account) && !account.hasPrefix(local))
    }

    @Test func aSignOutLeavesTheFilesOfTheOtherPlace() throws {
        let folder = URL.temporaryDirectory.appending(path: "files-\(UUID().uuidString)", directoryHint: .isDirectory), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let clearing = Clearing(mark: folder.appending(path: "out"), store: .nonPersistent(), temporary: folder)
        let names = { try files.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted() }
        try Data().write(to: folder.appending(path: "account"))
        clearing.pageGoes()
        try Data().write(to: folder.appending(path: "local"))
        clearing.clearFiles()
        #expect(try names() == ["local"])
        clearing.pageComes()
        clearing.clearFiles()
        #expect(try names() == [])
    }
}

/// The places with the engine of the pages without an account. In the suite of the engine, which counts what is held.
extension EngineTests {
    @MainActor @Suite struct PlacesTests {
        /// What is left on the device that runs the tests must not be open beside them.
        @Test func theHostOfTheTestsOpensNoPlace() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            // The app's own window, there before any of a test's.
            let window = try #require(scene.windows.first)
            func hasPage(_ view: UIView) -> Bool { view is WKWebView || view.subviews.contains(where: hasPage) }
            #expect(!hasPage(window))
        }

        /// The app's places with a folder and settings of their own. No server listens on port 1.
        @MainActor private final class Device {
            let folder = URL.temporaryDirectory.appending(path: "places-\(UUID().uuidString)", directoryHint: .isDirectory)
            let name = "places-\(UUID().uuidString)"
            let store = WKWebsiteDataStore.nonPersistent()
            let notices = FakeNotices()
            let kept = URL.temporaryDirectory.appending(path: "reminders-\(UUID().uuidString)", directoryHint: .isDirectory)
            /// Of these places alone: a sign-out clears all of it.
            let temporary = URL.temporaryDirectory.appending(path: "places-files-\(UUID().uuidString)", directoryHint: .isDirectory)
            var reminders: Reminders { Reminders(folder: kept, notices: notices) }
            var defaults: UserDefaults { UserDefaults(suiteName: name)! }

            func start() -> Places { Places(server: URL(string: "http://127.0.0.1:1")!, defaults: defaults, folder: folder, localStore: store, reminders: reminders, temporary: temporary) }
            func clear() {
                UserDefaults.standard.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: folder)
                try? FileManager.default.removeItem(at: kept)
                try? FileManager.default.removeItem(at: temporary)
            }
        }

        private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ isSo: () -> Bool) async throws {
            try await eventually(what, at: place) { isSo() }
        }

        /// The page in the web view of the place that is shown.
        private func page(_ places: Places) async throws -> WKWebView {
            let web = places.shell.page.webView
            try await pageLoaded(web)
            return web
        }

        private func run(_ script: String, _ web: WKWebView) async throws -> String? { try await web.callAsyncJavaScript(script, contentWorld: .page) as? String }

        @Test(.enabled(if: LocalKeeper.isOn)) func fromOnePlaceToTheOtherAndBack() async throws {
            let device = Device()
            defer { device.clear() }
            let places = device.start(), first = places.shell
            #expect(places.shown == .account)
            #expect(places.list.map { $0["id"] as? String } == ["local", "account"])
            #expect(places.list.map { $0["kind"] as? String } == ["local", "account"])
            #expect(places.list[0]["used"] as? Bool == false)
            // Nothing is made before the person wants it.
            #expect(!FileManager.default.fileExists(atPath: device.folder.path(percentEncoded: false)))
            var web = try await page(places)
            #expect(try await run("return petalbookShell.place", web) == "account")
            // Every request to the server names it.
            let version = try #require(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            #expect(try await run("return petalbookShell.version", web) == version)
            #expect(try await run("return String((await fetch('/device/local/api/spaces')).status)", web) == "404")
            #expect(!FileManager.default.fileExists(atPath: device.folder.path(percentEncoded: false)))

            // The one that is shown: nothing happens.
            try await places.open(.account)
            #expect(places.shell === first)

            try await places.open(.local)
            try await until("the pages of the device are shown") { places.shown == .local }
            #expect(places.shell !== first)
            #expect(places.list[0]["used"] as? Bool == true)
            #expect(device.defaults.string(forKey: Places.key) == "local")
            web = try await page(places)
            #expect(try await run("return petalbookShell.place", web) == "local")
            #expect(try await run("return String((await fetch('/device/api/spaces')).status)", web) == "200")
            for path in ["/api/session", "/device/local/api/spaces"] {
                #expect(try await run("const a = await fetch('\(path)'); return a.status + ' ' + (await a.json()).error", web) == "404 not_found", "\(path)")
            }
            #expect(first.page.webView.configuration.websiteDataStore !== web.configuration.websiteDataStore)

            try await places.open(.account, at: Places.address("/login"))
            try await until("the account's page is shown") { places.shown == .account }
            #expect(device.defaults.string(forKey: Places.key) == "account")
            #expect(places.shell.page.addressToRetry.path() == "/login")
            web = try await page(places)
            // The account's page reads them, to copy them, and changes nothing there.
            #expect(try await run("return String((await fetch('/device/local/api/spaces')).status)", web) == "200")
            #expect(try await run("return String((await fetch('/device/local/api/spaces', { method: 'POST', body: '{}' })).status)", web) == "404")
            await places.close()
        }

        /// The app's window with these places, and what is offered in it.
        @MainActor private final class Screen {
            let window: UIWindow
            private let host: UIHostingController<PlaceView>

            init(_ places: Places) throws {
                host = UIHostingController(rootView: PlaceView(places: places))
                window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
                window.rootViewController = host
                window.isHidden = false
            }

            isolated deinit {
                window.isHidden = true
                window.rootViewController = nil
            }

            var picker: UIDocumentPickerViewController? {
                guard let shown = host.presentedViewController as? UIDocumentPickerViewController, !shown.isBeingPresented, !shown.isBeingDismissed else { return nil }
                return shown
            }

            func cancel(_ picker: UIDocumentPickerViewController) async {
                await withCheckedContinuation { done in host.dismiss(animated: false) { done.resume() } }
                picker.delegate?.documentPickerWasCancelled?(picker)
            }
        }

        /// A file in a folder of its own, as the page gave it.
        private func file(_ name: String, _ device: Device) throws -> URL {
            let folder = device.temporary.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: name)
            try Data(name.utf8).write(to: file)
            return file
        }

        private func isThere(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

        private func go(_ places: Places, to kind: PlaceKind) async throws {
            try await places.open(kind)
            try await until("the other place is shown") { places.shown == kind }
        }

        /// One is asked about and one waits as the person goes to the other place: neither is lost with the page.
        @Test(.enabled(if: LocalKeeper.isOn)) func whatWaitsIsStillOfferedInTheOtherPlace() async throws {
            let device = Device()
            defer { device.clear() }
            let places = device.start(), screen = try Screen(places)
            try await until("the page is in the window") { places.shell.page.webView.window != nil }
            for kind in [PlaceKind.local, .account] {
                let files = try ["a", "b"].map { try file("\($0).txt", device) }
                for file in files { places.shell.page.kept(file) }
                try await until("the first is offered") { screen.picker != nil }
                try await go(places, to: kind)
                for file in files {
                    try await until("\(file.lastPathComponent) is offered") { screen.picker != nil || !isThere(file) }
                    try #require(isThere(file), "lost on the way to \(kind)")
                    await screen.cancel(try #require(screen.picker))
                    try await until("answered, it is removed") { !isThere(file) }
                }
                // Once.
                try await Task.sleep(for: .seconds(1))
                #expect(screen.picker == nil)
            }
            await places.close()
        }

        /// What a sign-out clears is not shown to whoever is next, wherever the app is; and the files of the device are not the account's.
        @Test(.enabled(if: LocalKeeper.isOn)) func aSignOutTakesTheAccountsFilesThatWaitAndNoOthers() async throws {
            let device = Device()
            defer { device.clear() }
            let places = device.start(), screen = try Screen(places)
            try await until("the page is in the window") { places.shell.page.webView.window != nil }
            let old = places.shell.page, early = try file("early.txt", device), late = try file("late.txt", device)
            old.kept(early)
            try await go(places, to: .local)
            // Its download was still under way.
            old.kept(late)
            try await until("it is offered") { screen.picker != nil }
            let first = try #require(screen.picker), own = try file("own.txt", device)
            places.shell.page.kept(own)
            places.account.clearing.clearFiles()
            #expect(!isThere(early) && !isThere(late) && isThere(own))
            try await until("the window for it goes, and that for the other file comes") { screen.picker.map { $0 !== first } == true }
            // Also with the account's page shown.
            try await go(places, to: .account)
            places.account.clearing.clearFiles()
            #expect(isThere(own))
            try await until("it is offered") { screen.picker != nil }
            await screen.cancel(try #require(screen.picker))
            try await until("answered, it is removed") { !isThere(own) }
            try await Task.sleep(for: .seconds(1))
            #expect(screen.picker == nil)
            await places.close()
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func aStartBeginsWhereTheLastOneWas() async throws {
            let device = Device()
            defer { device.clear() }
            // Of a backup that has no pages, or a value that is none.
            for value in ["local", "elsewhere"] {
                device.defaults.set(value, forKey: Places.key)
                #expect(device.start().shown == .account)
            }
            device.defaults.removeObject(forKey: Places.key)
            let before = device.start()
            try await before.open(.local)
            try await until("the pages of the device are shown") { before.shown == .local }
            await before.close()

            let after = device.start()
            #expect(after.shown == .local)
            let web = try await page(after)
            #expect(try await run("return petalbookShell.place", web) == "local")
            #expect(try await run("return String((await fetch('/device/api/spaces')).status)", web) == "200")
            await after.close()
        }

        /// A page that is still there asks for its pages after the places are closed: that opens nothing, or the next ones on
        /// the same folder would be refused.
        @Test(.enabled(if: LocalKeeper.isOn)) func whatIsClosedStaysClosed() async throws {
            let device = Device()
            defer { device.clear() }
            let keeper = LocalKeeper(folder: device.folder)
            _ = try await keeper.ready()
            await keeper.close()
            await #expect(throws: Engine.Failure.self) { _ = try await keeper.ready() }
            #expect(await keeper.forAccount() == nil)

            // Also one that was still opening.
            let early = LocalKeeper(folder: device.folder)
            let opening = Task { _ = try await early.ready() }
            // Not `eventually`: it is to be caught while still opening, which a pause could miss.
            let end = ContinuousClock.now + .seconds(180)
            while !early.isOpening, ContinuousClock.now < end { await Task.yield() }
            try #require(early.isOpening, "not in time: the engine is opening")
            await early.close()
            let next = LocalKeeper(folder: device.folder)
            _ = try await next.ready()
            await next.close()
            _ = await opening.result
        }

        /// The pages of the device are of a newer app: that place says so, and the other one opens as always.
        @Test(.enabled(if: LocalKeeper.isOn)) func aPlaceOfANewerAppSaysSoAndTheOtherOpens() async throws {
            let device = Device()
            defer { device.clear() }
            let before = device.start()
            try await before.open(.local)
            try await until("the pages of the device are shown") { before.shown == .local }
            _ = try await run("return String((await fetch('/device/api/spaces')).status)", page(before))
            await before.close()
            try setVersion(99, in: device.folder)

            // Where the last start was: it stays there, and says why.
            let after = device.start()
            try await until("it says so") { after.shell.newer?.isSo == true }
            #expect(after.shown == .local)
            try await after.open(.account)
            try await until("the account's page is shown") { after.shown == .account }
            #expect(after.shell.newer?.isSo != true)
            // And back: the page is told, and stays.
            await refusedAsNewer { try await after.open(.local) }
            #expect(after.shown == .account)
            await after.close()

            // So is the page of a start that has not looked at those pages yet.
            let next = device.start()
            #expect(next.shown == .account)
            await refusedAsNewer { try await next.open(.local) }
            #expect(next.shown == .account)
            await next.close()
        }

        private func refusedAsNewer(_ body: () async throws -> Void) async {
            do {
                try await body()
                Issue.record("not refused")
            } catch { #expect((error as? Engine.Failure)?.code == .newer) }
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func aPlaceThatDoesNotOpenLeavesThePage() async throws {
            let device = Device()
            defer { device.clear() }
            // A file where the folder is to be.
            let file = URL.temporaryDirectory.appending(path: device.folder.lastPathComponent, directoryHint: .notDirectory)
            try Data().write(to: file)
            let places = device.start(), first = places.shell
            await #expect(throws: (any Error).self) { try await places.open(.local) }
            #expect(places.shown == .account && places.shell === first)
            #expect(device.defaults.string(forKey: Places.key) == nil)
            // The next time it opens.
            try FileManager.default.removeItem(at: file)
            try await places.open(.local)
            try await until("the pages of the device are shown") { places.shown == .local }
            await places.close()
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func aStartWhosePagesDoNotOpenGoesToTheAccount() async throws {
            let device = Device()
            defer { device.clear() }
            // They look used, and `state` cannot be made.
            try FileManager.default.createDirectory(at: device.folder.appending(path: "spaces"), withIntermediateDirectories: true)
            try Data().write(to: device.folder.appending(path: "state"))
            device.defaults.set("local", forKey: Places.key)
            let places = device.start()
            #expect(places.shown == .local)
            try await until("the account's page is shown") { places.shown == .account }
            // The next start tries again.
            #expect(device.defaults.string(forKey: Places.key) == "local")
            await places.close()
        }

        @Test func theBridgeTakesTheTwoPlacesAlone() async throws {
            let device = Device()
            defer { device.clear() }
            let places = device.start(), bridge = ShellBridge(hasPlaces: true)
            bridge.places = places
            for payload in [[:], ["id": "other"], ["id": 1], ["id": "local", "path": "//elsewhere.example"], ["id": "local", "path": "login"], ["id": "local", "path": 1]] as [[String: Any]] {
                await #expect(throws: ShellBridge.Refusal.denied) { _ = try await bridge.answerOfPlaces("places.open", payload) }
            }
            #expect(places.shown == .account)
            let list = try await bridge.answerOfPlaces("places.list", [:]) as? [[String: Any]]
            #expect(list?.count == 2)
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func aTappedNoticeLeadsToItsPlace() async throws {
            let device = Device()
            defer { device.clear() }
            let places = device.start(), first = places.shell
            // Not an address of the interface: nothing.
            await places.follow("/api/me", in: .account)
            // The page that is up has not said that it shows something.
            #expect(!first.pageIsShown)
            await places.follow("/s/a", in: .account)
            #expect(places.shell === first && first.page.addressToRetry.path() == "/s/a")
            // It has: the page goes there by itself.
            var web = try await page(places)
            _ = try first.bridge.answer("app.shown", [:])
            _ = try await run("window.led = ''; petalbookShell.on('nav.open', (to) => { window.led += to.path }); return ''", web)
            await places.follow("/todos", in: .account)
            try await eventually("the page is led there") { try await run("return window.led", web) == "/todos" }
            #expect(first.page.addressToRetry.path() == "/s/a")
            // A page that is loaded anew hears nothing yet.
            first.documentStarts()
            #expect(!first.pageIsShown)
            // The other place.
            await places.follow("/todos", in: .local)
            try await until("the pages of the device are shown") { places.shown == .local }
            #expect(places.shell.page.addressToRetry.path() == "/todos")
            web = try await page(places)
            #expect(try await run("return petalbookShell.place", web) == "local")
            await places.close()
        }

        @Test func theBridgeTakesAWholeListAndSaysHowNoticesStand() async throws {
            let device = Device()
            defer { device.clear() }
            let places = device.start(), bridge = ShellBridge(place: .local, hasPlaces: true)
            bridge.places = places
            let item: [String: Any] = ["id": "a", "at": "2099-01-01T00:00:00Z", "title": "A", "body": "", "path": "/todos"]
            let answer = try await bridge.answerOfReminders("reminders.set", ["items": [item], "ask": true]) as? [String: Any]
            #expect(answer?["notices"] as? String == "on")
            #expect(answer?["exact"] as? Bool == true)
            for wrong in [[:], ["items": [item, item]], ["items": [item], "ask": 1], ["items": "x"]] as [[String: Any]] {
                await #expect(throws: ShellBridge.Refusal.denied) { _ = try await bridge.answerOfReminders("reminders.set", wrong) }
            }
            // The list stays as it was.
            #expect(await device.notices.waiting.count == 1)
            #expect(places.reminders.list(.local).count == 1 && places.reminders.list(.account).isEmpty)
            await #expect(throws: ShellBridge.Refusal.denied) { _ = try await bridge.answerOfReminders("reminders.settings", ["of": "exact"]) }
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func theEngineIsOpenedOnceAndNotForTheAccountAlone() async throws {
            let device = Device()
            defer { device.clear() }
            let keeper = LocalKeeper(folder: device.folder, language: { "en" })
            #expect(await keeper.forAccount() == nil)
            #expect(!keeper.isUsed)
            async let one = keeper.ready()
            async let two = keeper.ready()
            let (first, second) = try await (one, two)
            #expect(first === second)
            #expect(keeper.isUsed)
            let state = URL(filePath: device.folder.path(percentEncoded: false)).appending(path: "state")
            #expect(try state.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            // What was typed is in the files before the account's page reads them, and the engine goes on.
            keeper.settle()
            #expect(await keeper.forAccount() === first)
            let answer = try await first.handle(.init(method: "GET", path: "/device/api/spaces", header: [:]))
            #expect(answer.status == 200)
            answer.body.close()
            await keeper.close()
        }
    }
}

import Foundation
import Synchronization
import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The engine in the app. What needs a server runs with `tools/engine/server.mjs` and its address in `ENGINE_SERVER`.
@MainActor @Suite(.serialized) struct EngineTests {
    private static let server = ProcessInfo.processInfo.environment["ENGINE_SERVER"].flatMap(URL.init(string:))
    nonisolated private static var isServed: Bool { ProcessInfo.processInfo.environment["ENGINE_SERVER"] != nil }

    /// A folder of its own, and an account in it. No server listens on port 1.
    @MainActor private final class Place {
        let folder: URL
        var account = Engine.Account(origin: "http://127.0.0.1:1", person: "bo", name: "Bo")
        init() throws { folder = try EngineFolder.prepare(.temporaryDirectory.appending(path: "engine-\(UUID().uuidString)", directoryHint: .isDirectory)) }
        deinit { try? FileManager.default.removeItem(at: folder) }
        var content: [String] { get throws { try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) } }

        func open(writes: Bool = false, metered: Bool = false, changed: @escaping @Sendable () -> Void = {}, token: @escaping @Sendable (Bool) async -> Engine.Token = { _ in .none }) async throws -> Engine {
            try await Engine.open(account, in: folder, device: "A test", writes: writes, metered: metered, token: token, changed: changed)
        }
    }

    /// Something that a test and the engine's threads share.
    private final class Says<Value: Sendable>: Sendable {
        private let value: Mutex<Value>
        init(_ value: Value) { self.value = Mutex(value) }
        var now: Value {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
    }

    /// What `tools/engine/server.mjs` says.
    private struct Sample: Decodable {
        var origin, person, name, space, page, word: String
        var times: Int

        static func get() async throws -> Sample { try JSONDecoder().decode(Sample.self, from: await ask("test")) }
        @discardableResult static func ask(_ path: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: URL(string: path, relativeTo: #require(server))!)
            try #require((response as? HTTPURLResponse)?.statusCode == 200)
            return data
        }
        static func network(_ on: Bool) async throws { try await ask("test/network?on=\(on ? 1 : 0)") }
        /// The app's half of a sign-in.
        static let token: @Sendable (Bool) async -> Engine.Token = { fresh in
            struct Answer: Decodable { var token: String }
            guard let data = try? await ask(fresh ? "test/token?fresh=1" : "test/token"),
                let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return .none }
            return .token(answer.token)
        }
    }

    private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ isSo: () throws -> Bool) async throws {
        try await eventually(what, at: place) { try isSo() }
    }

    /// Every engine, call and body is gone again.
    private func nothingHeld(at place: SourceLocation = #_sourceLocation) async throws { try await until("\(Engine.held) things are held", at: place) { Engine.held == 0 } }

    private func failure(_ code: Engine.Failure.Code, _ body: @MainActor () async throws -> Void) async {
        do {
            try await body()
            Issue.record("no failure, not \(code)")
        } catch { #expect((error as? Engine.Failure)?.code == code, "\(error)") }
    }

    @Test func theFolderIsInNoBackup() throws {
        let place = try Place()
        #expect(try place.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // Again, as at every start.
        #expect(try EngineFolder.prepare(place.folder).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func oneEngineForAnAccount() async throws {
        let place = try Place(), engine = try await place.open()
        await failure(.open) { _ = try await place.open() }
        #expect(engine.state == .init(reason: "", spaces: []))
        try await engine.close()
        try await engine.close()
        #expect(engine.state == nil)
        await failure(.closed) { _ = try await engine.handle(.init(path: "/device/api/spaces")) }
        try await place.open().close()
        place.account.origin = "http://example.org"
        await failure(.failed) { _ = try await place.open() }
        try await nothingHeld()
    }

    @Test func requestsAreAnsweredFromTheDevice() async throws {
        let place = try Place(), engine = try await place.open()
        let session = try await engine.handle(.init(path: "/device/api/session", header: ["Accept": "*/*"]))
        #expect(session.status == 200)
        #expect(session.header["Content-Type"]?.hasPrefix("application/json") == true)
        #expect(String(decoding: try await session.body.all(), as: UTF8.self).contains("user"))
        #expect(try await engine.handle(.init(path: "/api/session")).status == 404)
        #expect(try await engine.handle(.init(method: "POST", path: "/device/api/spaces")).status == 403)
        try await engine.close()
        try await nothingHeld()
    }

    /// Settings, Storage: what other accounts left on the device is listed, and can be deleted from there.
    @Test func thePageSeesAndDeletesWhatOtherAccountsLeft() async throws {
        let place = try Place()
        place.account.person = "ada"
        try await place.open(writes: true).close()
        place.account.person = "bo"
        let engine = try await place.open(writes: true)

        let files = place.folder.appending(path: "page")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("<!doctype html><title>x</title>".utf8).write(to: files.appending(path: "index.html"))
        let scheme = AppScheme(server: URL(string: place.account.origin)!, files: files)
        scheme.engine = { engine }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.load(URLRequest(url: AppScheme.start))
        try await pageLoaded(web)
        func ask(_ path: String, _ method: String = "GET") async throws -> (status: Int, body: String) {
            let script = "const r = await fetch(path, { method }); return [r.status, await r.text()]"
            let answer = try #require(try await web.callAsyncJavaScript(script, arguments: ["path": path, "method": method], contentWorld: .page) as? [Any])
            return (try #require(answer.first as? Int), try #require(answer.last as? String))
        }
        struct Storage: Decodable {
            struct Other: Decodable { var id: String }
            var others: [Other]?
        }
        func others() async throws -> [String]? {
            let answer = try await ask("/device/api/storage")
            #expect(answer.status == 200)
            return try JSONDecoder().decode(Storage.self, from: Data(answer.body.utf8)).others?.map(\.id)
        }

        let listed = try #require(try await others())
        let id = try #require(listed.first)
        #expect(listed.count == 1 && id.wholeMatch(of: /[0-9a-f]{16}/) != nil)
        // The page has to say that what was not sent goes too: the engine reads it in the address.
        #expect(try await ask("/device/api/storage/others/\(id)", "DELETE").status == 400)
        #expect(try await others() == listed)
        let deleted = try await ask("/device/api/storage/others/\(id)?unsent=delete", "DELETE")
        #expect(deleted.status == 200 && deleted.body.contains("freed"), "\(deleted)")
        #expect(try await others() == [])
        try await engine.close()
    }

    @Test func whoIsLetGoHoldsNothing() async throws {
        let place = try Place()
        do {
            let engine = try await place.open()
            // Neither read nor closed.
            _ = try await engine.handle(.init(path: "/device/api/session"))
            let answer = try await engine.handle(.init(path: "/device/api/session"))
            _ = try await answer.body.read(atMost: 1)
            #expect(Engine.held > 0)
        }
        try await nothingHeld()
        try await place.open().close()
        try await nothingHeld()
    }

    @Test func whatTheAppSaysOfItsToken() async throws {
        let place = try Place(), says = Says(Engine.Token.none), changes = Says(0)
        defer { withExtendedLifetime(place) {} }
        let engine = try await place.open(changed: { changes.now += 1 }, token: { _ in says.now })
        await failure(.offline) { _ = try await engine.spaces() }
        says.now = .notNow
        await failure(.notNow) { _ = try await engine.spaces() }
        try await until("the engine is locked") { engine.state?.reason == "locked" }
        try await until("the app is told of it") { changes.now > 0 }
        says.now = .ended(.init(code: "token_revoked"))
        do { _ = try await engine.spaces() } catch let failure as Engine.Failure {
            #expect((failure.code, failure.server) == (.ended, "token_revoked"))
        }
        try await engine.close()
        try await nothingHeld()
    }

    @Test func aCallIsCancelled() async throws {
        let place = try Place(), isAsked = Says(false)
        let engine = try await place.open(token: { _ in
            isAsked.now = true
            // Long in coming: the call is cancelled before.
            try? await Task.sleep(for: .seconds(30))
            return .none
        })
        let asking = Task { try await engine.spaces() }
        try await until("the engine asks for the token") { isAsked.now }
        // Not only when the token comes.
        let start = ContinuousClock.now
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        // Before it begins, too.
        let late = Task { @MainActor in try await engine.spaces() }
        late.cancel()
        await #expect(throws: CancellationError.self) { try await late.value }
        // Less than the token takes.
        #expect(ContinuousClock.now - start < .seconds(25))
        try await engine.close()
        try await nothingHeld()
    }

    @Test func pausedInTheBackground() async throws {
        let place = try Place(), engine = try await place.open(), center = NotificationCenter.default
        let life = EngineLife(engine)
        for _ in 0..<50 {
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            #expect(engine.state?.reason == "paused")
            #expect(try await engine.handle(.init(path: "/device/api/session")).status == 200)
            await life.pausing?.value
            #expect(engine.state?.reason == "paused")
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            #expect(engine.state?.reason == "")
            // Back before the pause was done.
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            await life.pausing?.value
            #expect(engine.state?.reason == "")
        }
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        try await engine.close()
        try await nothingHeld()
    }

    @Test(.enabled(if: isServed)) func aSpaceIsReadWithoutANetworkAndGoesWithTheSignOut() async throws {
        let sample = try await Sample.get(), place = try Place()
        place.account = .init(origin: sample.origin, person: sample.person, name: sample.name)
        try await Sample.network(true)
        var engine = try await place.open(token: Sample.token)
        let offer = try #require(try await engine.spaces().first { $0.space == sample.space })
        #expect(offer.name == "Garden" && offer.kept.isEmpty && !offer.personal)
        let id = try await engine.keep(sample.space)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        try await engine.syncNow()
        #expect(try await engine.spaces().first { $0.space == sample.space }?.kept == id)

        try await Sample.network(false)
        await failure(.offline) { _ = try await engine.spaces() }
        let page = Engine.Request(path: "/device/api/spaces/\(id)/pages/\(sample.page)")
        func isRead() async throws {
            let answer = try await engine.handle(page)
            #expect(answer.status == 200)
            let text = String(decoding: try await answer.body.all(), as: UTF8.self)
            #expect(text.components(separatedBy: sample.word).count > sample.times)
        }
        try await isRead()
        // A start without a network.
        try await engine.close()
        engine = try await place.open(token: Sample.token)
        try await isRead()

        // Reading is broken off in the middle.
        let answer = try await engine.handle(page), (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let reading = Task.detached {
            while try await answer.body.read(atMost: 10) != nil { begin.yield() }
        }
        for await _ in begun { break }
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        await failure(.closed) { _ = try await answer.body.read() }
        let request = Task { try await engine.handle(page) }
        request.cancel()
        // It may have been there already: then its body goes with it.
        if case .failure(let error) = await request.result { #expect(error is CancellationError) }

        #expect(try !place.content.isEmpty)
        try await engine.signOut()
        #expect(try place.content.isEmpty)
        await failure(.closed) { _ = try await engine.spaces() }
        try await Sample.network(true)
        try await nothingHeld()
    }

    @Test(.enabled(if: isServed)) func whatIsLeftOfAnAccountIsForgotten() async throws {
        let sample = try await Sample.get(), place = try Place()
        place.account = .init(origin: sample.origin, person: sample.person, name: sample.name)
        let says = Says<Engine.Token?>(nil)
        defer { withExtendedLifetime(place) {} }
        let engine = try await place.open(token: { fresh in
            if let answer = says.now { return answer }
            return await Sample.token(fresh)
        })
        let id = try await engine.keep(sample.space)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        await failure(.open) { try await Engine.forget(place.account, in: place.folder) }
        try await engine.drop(id)
        try await until("the copy is dropped") { engine.state?.spaces.isEmpty == true }
        _ = try await engine.keep(sample.space)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        // The server has the copies removed with the sign-in.
        says.now = .ended(.init(code: "token_revoked", copies: "remove"))
        try? await engine.syncNow()
        try await until("the copy is removed") { engine.state?.spaces.isEmpty == true }
        try await engine.close()
        try await Engine.forget(place.account, in: place.folder)
        #expect(try place.content.isEmpty)
        try await nothingHeld()
    }

    // MARK: The network

    @Test(.enabled(if: isServed)) func theFirstCopyWaitsForWiFiAndLaterChangesDoNot() async throws {
        let sample = try await Sample.get(), place = try Place()
        place.account = .init(origin: sample.origin, person: sample.person, name: sample.name)
        try await Sample.network(true)
        let engine = try await place.open(metered: true, token: Sample.token)
        _ = try await engine.keep(sample.space)
        // By hand too. It is no failure, and nothing is put off for it.
        try await engine.syncNow()
        let waits = try #require(engine.state?.spaces.first)
        #expect(waits.state == "making" && waits.reason == "waits_for_wifi" && waits.error.isEmpty && waits.next == 0)
        // Nothing else waits for it.
        #expect(try await engine.spaces().contains { $0.space == sample.space })
        engine.metered(false)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        engine.metered(true)
        try await engine.syncNow()
        let whole = try #require(engine.state?.spaces.first)
        #expect(whole.state == "ok" && whole.reason != "waits_for_wifi" && whole.error.isEmpty)
        try await engine.signOut()
        try await nothingHeld()
        #expect(EngineNetwork.shared.held == 0)
    }

    @Test func theNetworkSaysWhatChanged() {
        let network = EngineNetwork.shared, said = Mutex<[String]>([])
        network.set(isOnline: true, isMetered: false)
        network.whenChanged { isMetered, isBack in said.withLock { $0.append("\(isMetered) \(isBack)") } }
        defer {
            network.whenChanged { _, _ in }
            network.set(isOnline: true, isMetered: false)
        }
        network.set(isOnline: true, isMetered: false)
        network.set(isOnline: true, isMetered: true)
        network.set(isOnline: false, isMetered: true)
        network.set(isOnline: true, isMetered: false)
        network.set(isOnline: false, isMetered: false)
        network.set(isOnline: true, isMetered: false)
        #expect(said.withLock { $0 } == ["true false", "false true", "false true"])
        #expect(!network.isMetered)
    }

    // MARK: The keeper

    @Test func foldersThatAreOfferedSayWhen() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 7, second: 3))!
        #expect(EngineKeeper.stamp(date) == "2026-12-05 09.07.03")
        #expect(EngineKeeper.name("  a/b:c\\d. ") == "a b c d")
        #expect(EngineKeeper.name("...") == "PetalBook")
    }

    @MainActor private final class FakeSaver: FolderSaver {
        var answer = Saved.saved, seen: [[String: String]] = [], during: () async -> Void = {}
        func save(_ folders: [URL]) async -> Saved {
            var all: [String: String] = [:]
            for folder in folders {
                for file in Saved.files(in: folder).keys { all["\(folder.lastPathComponent)/\(file)"] = try? String(contentsOf: folder.appending(path: file), encoding: .utf8) }
            }
            seen.append(all)
            await during()
            return answer
        }
    }

    /// The engine of a signed-in person, with the parts of the app around it.
    @MainActor private final class Kept {
        let sample: Sample, place: Place, account: Account, keeper: EngineKeeper, saver = FakeSaver(), left: URL
        var said: [String] = []

        init() async throws {
            sample = try await Sample.get()
            place = try Place()
            try await Sample.network(true)
            let kept = Credentials(secrets: FakeSecrets(), name: "one", marker: .temporaryDirectory.appending(path: "\(place.folder.lastPathComponent).marker"))
            _ = try kept.device()
            try kept.save(.init(id: "d", name: "A test", user: sample.person, userName: sample.name, refresh: "r"))
            account = Account(server: AppServer(URL(string: sample.origin)!), kept: kept)
            left = .temporaryDirectory.appending(path: "\(place.folder.lastPathComponent).left")
            keeper = EngineKeeper(account: account, origin: sample.origin, folder: place.folder, out: .temporaryDirectory.appending(path: "\(place.folder.lastPathComponent).out"), left: left)
            keeper.token = { _, fresh in await Sample.token(fresh) }
            keeper.saver = saver
            keeper.changed = { [weak self] in self?.said.append("\($0) \($1)") }
            keeper.follow()
        }

        var state: Engine.State? { get async { await keeper.ready()?.state } }
        func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ isSo: (Engine.State) -> Bool) async throws {
            try await eventually(what, at: place) {
                guard let state = await self.state else { return false }
                return isSo(state)
            }
        }
        func keep() async throws {
            try await keeper.set(sample.space, keep: true, sure: false)
            try await until("a whole copy") { $0.spaces.first?.state == "ok" }
        }
        func write(_ title: String) async throws {
            let body = try JSONSerialization.data(withJSONObject: ["meta": ["title": title], "body": "Only here: \(title)\n"])
            let answer = try await #require(await keeper.ready()).handle(.init(method: "POST", path: "/device/api/spaces/\(sample.space)/pages", header: ["Content-Type": "application/json"]), body)
            #expect(answer.status == 201)
        }
        /// As the page does before it has something deleted: reads the list of what is not sent, and says that it was shown.
        func shown() async throws {
            let engine = try #require(await keeper.ready())
            let path = "/device/api/copies/\(sample.space)/unsent"
            struct List: Decodable { var seen: String? }
            let list = try JSONDecoder().decode(List.self, from: await engine.handle(.init(path: path)).body.all())
            guard let seen = list.seen else { return }
            let body = try JSONSerialization.data(withJSONObject: ["seen": seen])
            let answer = try await engine.handle(.init(method: "POST", path: "\(path)/seen", header: ["Content-Type": "application/json"]), body)
            #expect(answer.status == 200)
        }
    }

    /// The sign-in of a person, and a keeper without a server whose engine calls a test has its way with.
    @MainActor private final class Given {
        let place: Place, secrets = FakeSecrets(), root = URL.temporaryDirectory.appending(path: "given-\(UUID().uuidString)")
        let account: Account
        /// How each deletion was asked for, and what it fails with.
        var asked: [Engine.Leaving] = [], fails: [Engine.Leaving: Engine.Failure.Code] = [:]

        init() throws {
            place = try Place()
            let kept = Credentials(secrets: secrets, name: "one", marker: root.appending(path: "marker"))
            _ = try kept.device()
            try kept.save(.init(id: "d", name: "A test", user: place.account.person, refresh: "r"))
            account = Account(server: AppServer(URL(string: place.account.origin)!), kept: kept)
        }

        private func ask(_ how: Engine.Leaving) throws {
            asked.append(how)
            if let code = fails[how] { throw Engine.Failure(code) }
        }

        /// A start of the app.
        func start() -> EngineKeeper {
            let keeper = EngineKeeper(account: account, origin: place.account.origin, folder: place.folder, out: root.appending(path: "out"),
                                      left: root.appending(path: "left"), givenUp: root.appending(path: "given"))
            keeper.forgetAccount = { [unowned self] _, _, how in try ask(how) }
            keeper.signOutEngine = { [unowned self] engine, how, place in
                try ask(how)
                try await engine.signOut(how, to: place)
            }
            return keeper
        }

        /// Something that an engine which does not open would have.
        func put() throws { try Data("Only here".utf8).write(to: place.folder.appending(path: "rest")) }
    }

    @Test(arguments: [EngineKeeper.Changes.discard, .everything]) func whatIsNotShownHoldsTheSignOut(_ changes: EngineKeeper.Changes) async throws {
        let how = try #require(Engine.Leaving(rawValue: changes.rawValue))
        // With an engine that does not open, and with one that is open.
        for isOpen in [false, true] {
            let given = try Given(), keeper = given.start()
            if isOpen {
                keeper.follow()
                #expect(await keeper.ready() != nil)
            } else { try given.put() }
            given.fails[how] = .unsent
            await refused(.unsent) { try await keeper.leave(changes) }
            #expect(given.asked == [how])
            #expect(!keeper.isLeaving && given.account.isSignedIn)
            // Closed by the person: that is no engine that fails.
            given.fails[how] = .cancelled
            await refused(.failed) { try await keeper.leave(changes) }
            #expect(given.asked == [how, how])
            try given.account.signOut()
            #expect(await keeper.ready() == nil)
        }
        try await nothingHeld()
    }

    /// The engine fails for another reason: who has chosen to delete gets out all the same, and the app tries again by itself,
    /// as for what they were shown and never for everything.
    @Test(arguments: [EngineKeeper.Changes.discard, .everything], [false, true]) func whoHasChosenToDeleteCanAlwaysSignOut(_ changes: EngineKeeper.Changes, _ isOpen: Bool) async throws {
        let how = try #require(Engine.Leaving(rawValue: changes.rawValue))
        let given = try Given(), keeper = given.start()
        if isOpen {
            keeper.follow()
            #expect(await keeper.ready() != nil)
        } else { try given.put() }
        given.fails[how] = .failed
        given.fails[.discard] = .failed
        try await keeper.leave(changes)
        // Only the one call of the person says everything.
        #expect(given.asked == (isOpen ? [how, .discard] : [how]))
        try given.account.signOut()
        // The next start tries again.
        given.fails = [:]
        given.asked = []
        let next = given.start()
        next.follow()
        #expect(await next.ready() == nil)
        #expect(given.asked == [.discard])
        // Once it is done nothing is left to try.
        given.asked = []
        next.follow()
        #expect(await next.ready() == nil)
        #expect(given.asked.isEmpty)
        try await nothingHeld()
    }

    /// Something was there that they were not shown: it stays until they are here again.
    /// So does what a newer version of the app has made meanwhile: only an update could delete it, and it is to stay.
    @Test(arguments: [Engine.Failure.Code.unsent, .newer]) func whatTurnsOutNotToBeShownIsNotTriedForAgain(_ code: Engine.Failure.Code) async throws {
        let given = try Given(), keeper = given.start()
        try given.put()
        given.fails = [.discard: .failed]
        try await keeper.leave(.discard)
        try given.account.signOut()
        given.fails = [.discard: code]
        given.asked = []
        for _ in 0..<2 {
            keeper.follow()
            #expect(await keeper.ready() == nil)
        }
        #expect(given.asked == [.discard])
    }

    /// What a newer version of the app made is deleted by nothing: the page hears that word, also from who has chosen to delete.
    @Test(arguments: [EngineKeeper.Changes?.none, .send, .discard, .everything], [false, true]) func newerIsSaidWhateverWasAsked(_ changes: EngineKeeper.Changes?, _ isOpen: Bool) async throws {
        let how = try #require(Engine.Leaving(rawValue: changes?.rawValue ?? ""))
        let given = try Given(), keeper = given.start()
        if isOpen {
            keeper.follow()
            #expect(await keeper.ready() != nil)
        } else { try given.put() }
        // An account that is not open is not sent from.
        let asked = !isOpen && changes == .send ? Engine.Leaving.notAsked : how
        given.fails = [asked: .newer]
        await refused(.newer) { try await keeper.leave(changes) }
        #expect(given.asked == [asked])
        #expect(!keeper.isLeaving && given.account.isSignedIn)
        try given.account.signOut()
        #expect(await keeper.ready() == nil)
        try await nothingHeld()
    }

    /// `changes: 'leave'`: the sign-in ends, and the folder of the account stays without the engine being asked.
    @Test(arguments: [false, true]) func whoLeavesItAllOnTheDeviceAsksTheEngineNothing(_ isOpen: Bool) async throws {
        let given = try Given(), keeper = given.start()
        if isOpen {
            keeper.follow()
            #expect(await keeper.ready() != nil)
        } else {
            try given.put()
            // Chosen before, and not done: they have chosen anew.
            try JSONEncoder().encode([try #require(given.account.user)]).write(to: given.root.appending(path: "given"))
        }
        let before = try given.place.content
        try await keeper.leave(.leave)
        #expect(given.asked.isEmpty && !keeper.isLeaving)
        try given.account.signOut()
        for keeper in [keeper, given.start()] {
            keeper.follow()
            #expect(await keeper.ready() == nil)
        }
        #expect(given.asked.isEmpty)
        #expect(!before.isEmpty)
        #expect(try given.place.content == before)
        try await nothingHeld()
    }

    /// Nor does a sign-in of somebody else delete what was left, also not once the app is updated and could: who it is of
    /// has it again.
    @Test func whatWasLeftOutlivesTheSignInOfSomebodyElse() async throws {
        let given = try Given(), keeper = given.start()
        try given.put()
        try await keeper.leave(.leave)
        try given.account.signOut()
        #expect(await keeper.ready() == nil)
        try given.account.adopt(id: "e", name: "B", .init(access_token: "a", refresh_token: "s", expires_in: 600))
        given.account.identify("ada", "Ada")
        #expect(given.account.leftover == "bo")
        let next = given.start()
        next.follow()
        #expect(await next.ready() != nil)
        #expect(given.asked.isEmpty)
        try given.account.signOut()
        next.follow()
        #expect(await next.ready() == nil)
        try await nothingHeld()
    }

    /// What was noted then is of the sign-in that was left: once they are signed in again it says nothing, also when their
    /// engine does not open, so that the server's end of that sign-in is heard.
    @Test func whoIsSignedInAgainIsNotNotedAsGone() async throws {
        let given = try Given()
        try await given.place.open(writes: true).close()
        try setVersion(99, in: given.place.folder)
        let keeper = given.start(), note = given.root.appending(path: "EngineStays.json")
        try await keeper.leave(.leave)
        try given.account.signOut()
        #expect(await keeper.ready() == nil)
        #expect(String(decoding: try Data(contentsOf: note), as: UTF8.self).contains("bo"))
        try given.account.adopt(id: "d", name: "A", .init(access_token: "a", refresh_token: "s", expires_in: 600))
        keeper.follow()
        #expect(await keeper.ready() == nil)
        #expect(!String(decoding: try Data(contentsOf: note), as: UTF8.self).contains("bo"))
        try await nothingHeld()
    }

    /// The screen that says a newer version saved what is here goes with the sign-out, also where the server had ended the
    /// sign-in before: else it would cover the page where one signs in.
    @Test func leavingEndsWhatIsSaidOfANewerApp() async throws {
        let given = try Given()
        try await given.place.open(writes: true).close()
        try setVersion(99, in: given.place.folder)
        let keeper = given.start()
        keeper.follow()
        #expect(await keeper.ready() == nil)
        var device = try #require(try given.account.kept.device())
        device.ended = .init(code: "revoked")
        device.refresh = nil
        try given.account.kept.save(device)
        keeper.follow()
        #expect(await keeper.ready() == nil)
        #expect(keeper.newer.isSo)
        try await keeper.leave(.leave)
        try given.account.signOut()
        keeper.follow()
        #expect(await keeper.ready() == nil)
        #expect(!keeper.newer.isSo)
        try await nothingHeld()
    }

    /// One change that a newer version wrote, in an account that opens: no sign-out deletes it, and an export says so before
    /// anybody is asked where to save the files.
    @Test(.enabled(if: isServed)) func aChangeOfANewerAppAsksForNoPlaceToSaveTo() async throws {
        let app = try await Kept()
        try await app.keep()
        try await Sample.network(false)
        try await app.write("Fern")
        try await app.write("Moss")
        try await app.until("both are unsent") { $0.spaces.first?.unsent == 2 }
        // The engine reads what is on the disk as it opens: closed, and one change is made a newer one's. The form of a record
        // is in its first line, which its sum does not cover.
        var device = try #require(try app.account.kept.device())
        // A token that was signed out with is good for nothing again.
        device.refresh = "r2"
        try app.account.signOut()
        app.keeper.follow()
        #expect(await app.keeper.ready() == nil)
        let all = FileManager.default.enumerator(at: app.place.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let record = try #require(all.first { $0.pathExtension == "unsent" })
        let data = try Data(contentsOf: record), end = try #require(data.firstIndex(of: 10))
        var words = String(decoding: data[..<end], as: UTF8.self).split(separator: " ").map(String.init)
        try #require(words.count == 3)
        words[1] = "99"
        try (Data(words.joined(separator: " ").utf8) + data[end...]).write(to: record)
        try app.account.kept.save(device)
        app.keeper.follow()
        try await app.until("opened again") { $0.spaces.first?.unsent == 2 }

        for changes in [EngineKeeper.Changes.export, .discard] {
            await refused(.newer) { try await app.keeper.leave(changes) }
            #expect(app.saver.seen.isEmpty)
            #expect(app.account.isSignedIn && !app.keeper.isLeaving)
        }
        try await app.keeper.leave(.leave)
        #expect(FileManager.default.fileExists(atPath: record.path(percentEncoded: false)))
        try app.account.signOut()
        try await Sample.network(true)
    }

    /// The server had ended the sign-in already: the folder is not opened again to be told so.
    @Test func whatWasLeftIsNotOpenedForASignInThatTheServerEnded() async throws {
        let given = try Given(), keeper = given.start()
        var device = try #require(try given.account.kept.device())
        device.ended = .init(code: "revoked")
        device.refresh = nil
        try given.account.kept.save(device)
        try given.put()
        let before = try given.place.content
        try await keeper.leave(.leave)
        try given.account.signOut()
        for keeper in [keeper, given.start()] {
            keeper.follow()
            #expect(await keeper.ready() == nil)
        }
        #expect(try given.place.content == before)
        try await nothingHeld()
    }

    @Test(arguments: [EngineKeeper.Changes?.none, .send, .export]) func whoHasNotChosenToDeleteStays(_ changes: EngineKeeper.Changes?) async throws {
        let given = try Given(), keeper = given.start()
        try given.put()
        given.fails = [.notAsked: .failed, .send: .failed]
        await refused(.failed) { try await keeper.leave(changes) }
        #expect(given.account.isSignedIn)
    }

    /// No engine can show anything of it: only who was told that gets rid of it. With the engine as it is.
    @Test func aDamagedAccountGoesOnlyWithEverything() async throws {
        let given = try Given()
        try await given.place.open(writes: true).close()
        let files = FileManager.default.enumerator(at: given.place.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let database = try #require(files.first { $0.lastPathComponent == "local.db" })
        for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(filePath: database.path(percentEncoded: false) + end)) }
        try Data(String(repeating: "not a database ", count: 512).utf8).write(to: database)
        let keeper = EngineKeeper(account: given.account, origin: given.place.account.origin, folder: given.place.folder, out: given.root.appending(path: "out"),
                                  left: given.root.appending(path: "left"), givenUp: given.root.appending(path: "given"))
        await refused(.unsent) { try await keeper.leave(.discard) }
        #expect(FileManager.default.fileExists(atPath: database.path(percentEncoded: false)))
        try await keeper.leave(.everything)
        // As a sign-out goes on: else the engine of who is still signed in opens again.
        try given.account.signOut()
        #expect(!FileManager.default.fileExists(atPath: database.path(percentEncoded: false)))
        #expect(await keeper.ready() == nil)
        try await nothingHeld()
    }

    /// A newer app saved the account: it says so, does not try again by itself, and changes nothing.
    @Test func anAccountOfANewerAppIsLeftAsItIs() async throws {
        let given = try Given()
        try await given.place.open(writes: true).close()
        try setVersion(99, in: given.place.folder)
        let before = try contents(of: given.place.folder)
        await failure(.newer) { _ = try await given.place.open() }
        let keeper = given.start()
        keeper.follow()
        #expect(await keeper.ready() == nil)
        #expect(keeper.newer.isSo)
        #expect(try contents(of: given.place.folder) == before)
        // No sign-out deletes anything of it, with the engine's own deleting, and each one says why.
        let real = EngineKeeper(account: given.account, origin: given.place.account.origin, folder: given.place.folder, out: given.root.appending(path: "out"),
                                left: given.root.appending(path: "left"), givenUp: given.root.appending(path: "given"))
        for changes in [EngineKeeper.Changes?.none, .send, .export, .discard, .everything] { await refused(.newer) { try await real.leave(changes) } }
        #expect(try contents(of: given.place.folder) == before)
        // Leaving it there is the way out.
        try await real.leave(.leave)
        #expect(try contents(of: given.place.folder) == before)
        // Not even where it would open now.
        try setVersion(7, in: given.place.folder)
        keeper.follow()
        #expect(await keeper.ready() == nil)
        #expect(keeper.newer.isSo)
        #expect(given.asked.isEmpty)
        // Nobody is signed in: nothing of this is said any more.
        try given.account.signOut()
        keeper.follow()
        #expect(await keeper.ready() == nil)
        #expect(!keeper.newer.isSo)
        try await nothingHeld()
    }

    @Test func pagesOfANewerAppAreLeftAsTheyAre() async throws {
        let folder = URL.temporaryDirectory.appending(path: "local-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = LocalKeeper(folder: folder)
        _ = try await before.ready()
        await before.close()
        try setVersion(99, in: folder)
        let kept = try contents(of: folder)
        let keeper = LocalKeeper(folder: folder)
        await failure(.newer) { _ = try await keeper.ready() }
        #expect(keeper.newer.isSo)
        #expect(try contents(of: folder) == kept)
        try setVersion(7, in: folder)
        await failure(.newer) { _ = try await keeper.ready() }
        #expect(await keeper.forAccount() == nil)
        try await nothingHeld()
    }

    /// Where it cannot be noted that the data is still to be deleted, nothing would ever try again: the sign-out says so.
    @Test func whoCannotBeNotedIsNotLetOut() async throws {
        let given = try Given()
        try FileManager.default.createDirectory(at: given.root.appending(path: "given"), withIntermediateDirectories: true)
        let keeper = given.start()
        try given.put()
        given.fails = [.discard: .diskFull]
        await refused(.failed) { try await keeper.leave(.discard) }
        #expect(given.account.isSignedIn)
    }

    /// What the person was shown, and one more after that.
    @Test(.enabled(if: isServed), arguments: [EngineKeeper.Changes.discard, .everything]) func oneMoreAfterTheListDeletesNothing(_ changes: EngineKeeper.Changes) async throws {
        let app = try await Kept()
        try await app.keep()
        try await Sample.network(false)
        try await app.write("Fern")
        try await app.until("unsent") { $0.spaces.first?.unsent == 1 }
        // Nobody was shown anything.
        await refused(.unsent) { try await app.keeper.leave(changes) }
        try await app.shown()
        try await app.write("Moss")
        await refused(.unsent) { try await app.keeper.leave(changes) }
        #expect(app.account.isSignedIn && !app.keeper.isLeaving)
        try await app.until("both are there") { $0.spaces.first?.unsent == 2 }
        try await app.shown()
        try await app.keeper.leave(changes)
        #expect(try app.place.content.isEmpty)
        try await Sample.network(true)
    }

    private func refused(_ refusal: EngineKeeper.Refusal, _ body: @MainActor () async throws -> Void) async {
        do {
            try await body()
            Issue.record("not refused")
        } catch { #expect(error as? EngineKeeper.Refusal == refusal) }
    }

    @Test(.enabled(if: isServed)) func theEngineOfWhoIsSignedInHearsOfTheNetwork() async throws {
        let network = EngineNetwork.shared
        network.set(isOnline: true, isMetered: true)
        defer { network.set(isOnline: true, isMetered: false) }
        // As it opens.
        let app = try await Kept()
        try await app.keeper.set(app.sample.space, keep: true, sure: false)
        try await app.until("it waits for Wi-Fi") { $0.spaces.first?.reason == "waits_for_wifi" }
        #expect(await app.state?.spaces.first?.state == "making")
        // And later.
        network.set(isOnline: true, isMetered: false)
        try await app.until("a whole copy") { $0.spaces.first?.state == "ok" }
        network.set(isOnline: true, isMetered: true)
        try await app.write("On mobile data")
        try await app.until("sent all the same") { $0.spaces.first.map { $0.state == "ok" && $0.unsent == 0 } == true }
        try await app.keeper.leave(nil)
    }

    @Test(.enabled(if: isServed)) func aCopyIsSetExportedAndDropped() async throws {
        let app = try await Kept(), space = app.sample.space
        try await app.keep()
        #expect(app.said.contains { $0.hasPrefix(space) })
        try await Sample.network(false)
        try await app.write("Marigold")
        try await app.until("unsent") { $0.spaces.first?.unsent == 1 }
        await refused(.unsent) { try await app.keeper.set(space, keep: false, sure: false) }
        app.saver.answer = .canceled
        await refused(.canceled) { try await app.keeper.export(space) }
        app.saver.answer = .failed
        await refused(.failed) { try await app.keeper.export(space) }
        app.saver.answer = .saved
        try await app.keeper.export(space)
        #expect(app.saver.seen.count == 3)
        let saved = try #require(app.saver.seen[2].keys.first)
        #expect(app.saver.seen[2].count == 1 && saved.wholeMatch(of: /Garden \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d\/Marigold\.md/) != nil, "\(saved)")
        #expect(app.saver.seen[2].values.first?.contains("Only here: Marigold") == true)
        await refused(.failed) { try await app.keeper.export("elsewhere") }
        // Also a person who is sure has to have been shown it.
        await refused(.unsent) { try await app.keeper.set(space, keep: false, sure: true) }
        try await app.shown()
        try await app.keeper.set(space, keep: false, sure: true)
        try await app.until("dropped") { $0.spaces.isEmpty }
        // One that is not there is dropped already.
        try await app.keeper.set(space, keep: false, sure: false)
        try await app.keeper.leave(nil)
        #expect(try app.place.content.isEmpty)
        try await Sample.network(true)
    }

    @Test(.enabled(if: isServed)) func aSignOutAsksWhatBecomesOfWhatIsNotSent() async throws {
        let app = try await Kept()
        try await app.keep()
        try await Sample.network(false)
        try await app.write("Fern")
        try await app.until("unsent") { $0.spaces.first?.unsent == 1 }
        await refused(.unsent) { try await app.keeper.leave(nil) }
        await refused(.unsent) { try await app.keeper.leave(.send) }
        // Given up, or not saved: all is as it was, and can be written in.
        for (answer, refusal) in [(Saved.canceled, EngineKeeper.Refusal.canceled), (.failed, .failed)] {
            app.saver.answer = answer
            await refused(refusal) { try await app.keeper.leave(.export) }
            #expect(!app.keeper.isLeaving)
            #expect(await app.state?.spaces.first?.unsent == 1)
        }
        try await app.write("Moss")
        // What came after the files were written is offered too, before it is gone.
        app.saver.answer = .saved
        app.saver.seen = []
        app.saver.during = { [unowned app] in
            #expect(app.keeper.isLeaving)
            if app.saver.seen.count == 1 { try? await app.write("Late") }
            // The engine has deleted it by now, and it is in no file of the person's: a window that is closed, or files
            // that are not where they should be, are no end of it.
            app.saver.answer = [2: .canceled, 3: .failed][app.saver.seen.count] ?? .saved
            if app.saver.seen.count == 2 { #expect((try? app.place.content.isEmpty) == true) }
            if app.saver.seen.count > 1 { #expect(!Saved.files(in: app.left).isEmpty) }
        }
        try await app.keeper.leave(.export)
        #expect(app.saver.seen.map(\.count) == [2, 1, 1, 1])
        for seen in app.saver.seen.dropFirst() { #expect(seen.values.first?.contains("Only here: Late") == true) }
        #expect(try app.place.content.isEmpty)
        #expect(Saved.files(in: app.left).isEmpty)
        try await Sample.network(true)
    }

    /// A link to a file of a kept space is no page: the file is offered, as one of the server's is.
    @Test(.enabled(if: isServed)) func whatTheEngineHasCanBeSavedAsAFile() async throws {
        let app = try await Kept()
        try await app.keep()
        let scheme = AppScheme(server: URL(string: app.sample.origin)!, files: .temporaryDirectory)
        scheme.engine = { [weak app] in await app?.keeper.ready() }
        let path = "/device/api/spaces/\(app.sample.space)/pages"
        let file = try await scheme.download(URL(string: "petalbook://app\(path)")!)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let same = try await #require(await app.keeper.ready()).handle(.init(path: path)).body.all()
        #expect(try Data(contentsOf: file) == same && !same.isEmpty)
        // What the engine does not have is no file.
        await #expect(throws: URLError.self) { try await scheme.download(URL(string: "petalbook://app/device/api/spaces/none/files/x.png")!) }
        // Without an engine there is nothing to ask.
        scheme.engine = { nil }
        await #expect(throws: URLError.self) { try await scheme.download(URL(string: "petalbook://app\(path)")!) }
        try await app.keeper.leave(.discard)
    }

    /// The engine refuses the delete also where more came after the person saw the list: the page is to hear that. Of the
    /// sign-out with an engine open.
    @Test func anOpenEnginesUnsentIsHandedOnWhateverWasChosen() {
        for changes in [nil, .send, .export, .discard] as [EngineKeeper.Changes?] {
            for holds in [false, true] {
                #expect(EngineKeeper.refusal(leaving: changes, after: Engine.Failure(.unsent), holdsUnsent: holds) == .unsent)
            }
            // Another failure is taken for it only where the person was not yet asked.
            let asks = changes == nil || changes == .send
            #expect(EngineKeeper.refusal(leaving: changes, after: Engine.Failure(.failed), holdsUnsent: true) == (asks ? .unsent : .failed))
            #expect(EngineKeeper.refusal(leaving: changes, after: Engine.Failure(.failed), holdsUnsent: false) == .failed)
        }
    }

    /// A keeper with an engine open, a sign-in and no server: a sign-out with export goes through, as nothing is kept.
    private func signedIn(_ place: Place, _ root: URL, before: () throws -> Void = {}) async throws -> EngineKeeper {
        let kept = Credentials(secrets: FakeSecrets(), name: "one", marker: root.appending(path: "marker"))
        _ = try kept.device()
        try kept.save(.init(id: "d", name: "A test", user: place.account.person, refresh: "r"))
        try before()
        let keeper = EngineKeeper(account: Account(server: AppServer(URL(string: place.account.origin)!), kept: kept), origin: place.account.origin,
                                  folder: place.folder, out: root.appending(path: "out"), left: root.appending(path: "left"))
        keeper.follow()
        #expect(await keeper.ready() != nil)
        return keeper
    }

    private func marks(_ folder: URL) throws -> (out: Bool, protection: String?) {
        let fresh = URL(filePath: folder.path(percentEncoded: false))
        return (try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true,
                (try FileManager.default.attributesOfItem(atPath: fresh.path(percentEncoded: false))[.protectionKey] as? FileProtectionType)?.rawValue)
    }

    /// The disk was full as the app started: the folders are made only at the sign-out, and are marked then.
    @Test func aFolderMadeOnlyAtAnExportIsMarkedThen() async throws {
        let place = try Place(), root = URL.temporaryDirectory.appending(path: "late-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appending(path: "out"), left = root.appending(path: "left")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // A file in their way.
        let keeper = try await signedIn(place, root) {
            for folder in [out, left] { try Data().write(to: folder) }
        }
        for folder in [out, left] { try FileManager.default.removeItem(at: folder) }
        var made: [URL] = []
        keeper.prepare = { folder in
            made.append(folder)
            return try EngineFolder.prepare(folder)
        }
        try await keeper.leave(.export)
        let wanted = try marks(EngineFolder.prepare(root.appending(path: "as-the-engines")))
        for folder in [out, left] {
            #expect(try marks(folder) == wanted, "\(folder.lastPathComponent)")
            // Also each folder in it, as it is made.
            #expect(made.contains { $0.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent }, "\(folder.lastPathComponent)")
        }
    }

    /// What an earlier sign-out left is offered again and again, and an empty folder found there is cleared away: not the
    /// one that the engine is about to write into, which it would make anew without its marks.
    @Test func theFolderBeingFilledStaysWhileLeftoversAreOffered() async throws {
        let place = try Place(), root = URL.temporaryDirectory.appending(path: "beside-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        /// A folder with a file, as one that waits to be saved.
        func fill(_ folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("text".utf8).write(to: folder.appending(path: "a.md"))
        }
        let keeper = try await signedIn(place, root) { try fill(root.appending(path: "left/old/Old")) }
        let saver = FakeSaver()
        keeper.saver = saver
        var batch: URL?, isStillThere: Bool?
        keeper.prepare = { folder in
            let made = try EngineFolder.prepare(folder)
            let parent = folder.deletingLastPathComponent().lastPathComponent
            // So that the person is asked where to save before the engine writes: they take their time.
            if parent == "out" { try fill(made.appending(path: "Now")) }
            if parent == "left" { batch = made }
            return made
        }
        saver.during = { [unowned saver] in
            guard saver.seen.last?.keys.contains("Now/a.md") == true else {
                saver.answer = isStillThere == nil ? .failed : .saved
                return
            }
            // What is left is offered again meanwhile, which clears away empty folders.
            let before = saver.seen.count
            try? await eventually("what is left is offered again") { saver.seen.count > before }
            isStillThere = batch.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
            saver.answer = .saved
        }
        try await keeper.leave(.export)
        #expect(isStillThere == true)
    }

    @Test(arguments: ["out", "left"]) func anExportWritesNothingIntoAFolderThatCannotBeMarked(_ name: String) async throws {
        struct Full: Error {}
        let place = try Place(), root = URL.temporaryDirectory.appending(path: "full-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let keeper = try await signedIn(place, root), saver = FakeSaver()
        keeper.saver = saver
        let held = try place.content
        keeper.prepare = { folder in
            let made = try EngineFolder.prepare(folder)
            let parent = folder.deletingLastPathComponent().lastPathComponent
            // What would be offered, were anything written before both folders are there.
            if parent == "out" { try Data("text".utf8).write(to: made.appending(path: "a.md")) }
            // It fails once the folder is there: nothing of it is to stay.
            guard parent != name else { throw Full() }
            return made
        }
        await refused(.failed) { try await keeper.leave(.export) }
        #expect(saver.seen.isEmpty)
        for folder in ["out", "left"] {
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path(percentEncoded: false)) == [], "\(folder)")
        }
        // Nothing was deleted, and the engine is still there.
        #expect(try place.content == held && !held.isEmpty)
        #expect(await keeper.ready() != nil)
        keeper.prepare = { try EngineFolder.prepare($0) }
        try await keeper.leave(.discard)
    }

    /// The keychain does not answer. It was taken for "nobody is signed in": when it answered again a moment later, the person
    /// was signed out, and what was not sent stayed behind without a word.
    @Test func nobodyIsSignedOutWhileItCannotBeSaidWhoIsThere() async throws {
        let place = try Place(), secrets = FakeSecrets(), root = URL.temporaryDirectory.appending(path: "unread-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = Credentials(secrets: secrets, name: "one", marker: root.appending(path: "marker"))
        _ = try kept.device()
        try kept.save(.init(id: "d", name: "A test", user: place.account.person, refresh: "r"))
        let account = Account(server: AppServer(URL(string: place.account.origin)!), kept: kept)
        func start() -> EngineKeeper {
            EngineKeeper(account: account, origin: place.account.origin, folder: place.folder, out: root.appending(path: "out"), left: root.appending(path: "left"))
        }

        // No engine could be opened: whose that is, and whether it was sent, cannot be found out.
        let rest = place.folder.appending(path: "rest")
        try Data("Only here".utf8).write(to: rest)
        secrets.isLocked = true
        let closed = start()
        await refused(.unsent) { try await closed.leave(nil) }
        await refused(.unsent) { try await closed.leave(.send) }
        // The sign-in cannot be ended now, so nothing is deleted for it either.
        await refused(.failed) { try await closed.leave(.export) }
        await refused(.failed) { try await closed.leave(.discard) }
        await refused(.failed) { try await closed.leave(.everything) }
        await refused(.failed) { try await closed.leave(.leave) }
        #expect(try place.content == ["rest"] && !closed.isLeaving)
        // Nothing of anybody is here.
        try FileManager.default.removeItem(at: rest)
        try await closed.leave(nil)
        // It looks once more who is there: before the keychain answers again.
        #expect(await closed.ready() == nil)

        // With an engine that has nothing unsent.
        secrets.isLocked = false
        let open = start()
        open.follow()
        #expect(await open.ready() != nil)
        secrets.isLocked = true
        for changes in [nil, .send, .export, .discard, .everything, .leave] as [EngineKeeper.Changes?] { await refused(.failed) { try await open.leave(changes) } }
        #expect(try !place.content.isEmpty)
        // It answers again.
        secrets.isLocked = false
        #expect(await open.ready() != nil)
        try await open.leave(nil)
        // As a sign-out goes on: else the engine of who is still signed in opens again.
        try account.signOut()
        #expect(await open.ready() == nil)
        #expect(try place.content.isEmpty)
        try await nothingHeld()
    }

    /// The system can take the app's window away in the background, and with it the one that asks where the files are to go. No
    /// answer came then, and the sign-out never ended.
    @Test(.timeLimit(.minutes(8))) func aWindowThatIsTakenAwayIsACancel() async throws {
        let root = URL.temporaryDirectory.appending(path: "window-\(UUID().uuidString)"), folder = root.appending(path: "Garden", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Only here".utf8).write(to: folder.appending(path: "Fern.md"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func make() -> UIWindow {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIViewController()
            window.isHidden = false
            return window
        }
        func shown(in window: UIWindow) async throws -> UIDocumentPickerViewController {
            try await eventually("the system asks where the files go") { window.rootViewController?.presentedViewController is UIDocumentPickerViewController }
            return try #require(window.rootViewController?.presentedViewController as? UIDocumentPickerViewController)
        }
        let first = make(), second = make(), saver = SystemFolderSaver(), said = Says<Saved?>(nil)
        defer { for window in [first, second] { window.isHidden = true; window.rootViewController = nil } }
        var there: UIWindow? = first
        saver.window = { there }
        let asked = Task { said.now = await saver.save([folder]) }
        let picker = try await shown(in: first)
        // What covers the whole window can take the app's view out of it.
        there = nil
        // Longer than the saver takes to look at its window again: it must not take this for a cancel.
        try await Task.sleep(for: .milliseconds(600))
        #expect(said.now == nil)
        first.windowScene = nil
        await asked.value
        #expect(said.now == .canceled)

        // It is asked again in the window made anew. A late answer from the one that has gone is not for this.
        there = second
        said.now = nil
        let again = Task { said.now = await saver.save([folder]) }
        let next = try await shown(in: second)
        saver.documentPicker(picker, didPickDocumentsAt: [folder])
        // Time for the late answer to be taken, which must not happen.
        try await Task.sleep(for: .milliseconds(300))
        #expect(said.now == nil)
        saver.documentPicker(next, didPickDocumentsAt: [folder])
        await again.value
        #expect(said.now == .saved)
    }

    /// The app may end while the person is asked where the rest goes.
    @Test func whatASignOutLeftIsOfferedAtTheNextStart() async throws {
        let root = URL.temporaryDirectory.appending(path: "left-\(UUID().uuidString)"), left = root.appending(path: "left")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = left.appending(path: "\(UUID().uuidString)/Garden 2026-12-26 10.00.00")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: left.appending(path: "empty/Nothing"), withIntermediateDirectories: true)
        try Data("Only here".utf8).write(to: folder.appending(path: "Fern.md"))
        let kept = Credentials(secrets: FakeSecrets(), name: "one", marker: root.appending(path: "marker"))
        let account = Account(server: AppServer(URL(string: "http://127.0.0.1:9")!), kept: kept)
        func start() -> EngineKeeper {
            EngineKeeper(account: account, origin: "http://127.0.0.1:9", folder: root.appending(path: "engine"), out: root.appending(path: "out"), left: left)
        }
        let saver = FakeSaver()
        saver.answer = .canceled
        do {
            let keeper = start()
            keeper.saver = saver
            try await eventually("they are offered, and again") { saver.seen.count >= 2 }
            #expect(saver.seen.count >= 2 && saver.seen.first == ["Garden 2026-12-26 10.00.00/Fern.md": "Only here"])
            #expect(Saved.files(in: left).count == 1)
        }
        // Another start, and now it is taken.
        let before = saver.seen.count
        saver.answer = .saved
        let keeper = start()
        keeper.saver = saver
        try await eventually("they are saved and gone") { Saved.files(in: left).isEmpty }
        #expect(saver.seen.count > before && Saved.files(in: left).isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: left.path(percentEncoded: false)))?.isEmpty == true)
        // With nothing left, nobody is asked.
        let asked = saver.seen.count
        let next = start()
        next.saver = saver
        // Time to offer something, which must not happen.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(saver.seen.count == asked)
        _ = (keeper, next)
    }

    @Test func onlyWhatThePersonHasIsDroppedFromWhatIsLeft() throws {
        let root = URL.temporaryDirectory.appending(path: "drop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ files: [String: String], in side: String) throws {
            for (path, content) in files {
                let file = root.appending(path: side).appending(path: path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(content.utf8).write(to: file)
            }
        }
        // Saved under the names the app gave; left under the engine's.
        try make(["Garden 1/Fern.md": "fern", "Garden 1/Moss.md": "moss", "Garden 1/files/a.png": "same", "Trips 1/Rome.md": "rome", "Trips 1/todo.md": ""], in: "saved")
        try make(["Garden/Fern.md": "fern", "Garden/Moss.md": "moss, and more", "Garden/files/a.png": "same", "Garden/Late.md": "late",
                  "Trips/Rome.md": "rome", "Trips/todo.md": "",
                  // Of a space that was on no list: like files that were saved, but in none of those places.
                  "Notes/Fern.md": "fern", "Notes/todo.md": "", "Notes/files/b.png": "same"], in: "left")
        EngineKeeper.drop(from: root.appending(path: "left"), whatIsIn: root.appending(path: "saved"))
        #expect(Set(Saved.files(in: root.appending(path: "left")).keys) == ["Garden/Moss.md", "Garden/Late.md", "Notes/Fern.md", "Notes/todo.md", "Notes/files/b.png"])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "left/Trips").path(percentEncoded: false)))
        // The saved ones are not touched.
        #expect(Saved.files(in: root.appending(path: "saved")).count == 5)
    }

    @Test(.enabled(if: isServed)) func aSignOutSendsOrThrowsAway() async throws {
        for changes in [EngineKeeper.Changes.send, .discard] {
            let app = try await Kept(), title = "Way \(changes.rawValue) \(UUID().uuidString.prefix(6))"
            try await app.keep()
            if changes == .discard { try await Sample.network(false) }
            try await app.write(title)
            if changes == .discard { try await app.shown() }
            try await app.keeper.leave(changes)
            #expect(try app.place.content.isEmpty)
            #expect(app.saver.seen.isEmpty)
            try await Sample.network(true)
            // Another start finds what the server has.
            let next = try await Kept()
            try await next.keep()
            let list = try await #require(await next.keeper.ready()).handle(.init(path: "/device/api/spaces/\(next.sample.space)/pages"))
            #expect(String(decoding: try await list.body.all(), as: UTF8.self).contains(title) == (changes == .send))
            try await next.keeper.leave(.discard)
        }
    }

    @Test(.enabled(if: isServed)) func somebodyElseSignsIn() async throws {
        let app = try await Kept(), kept = app.account.kept
        try await app.keep()
        try await Sample.network(false)
        try await app.write("Heath")
        try await app.until("unsent") { $0.spaces.first?.unsent == 1 }
        // Until the server has said whose it is, nobody gets anything.
        try app.account.adopt(id: "e", name: "B", .init(access_token: "a", refresh_token: "s", expires_in: 600))
        app.keeper.follow()
        #expect(await app.keeper.ready() == nil)
        app.account.identify("other")
        app.keeper.follow()
        #expect(await app.state?.spaces.isEmpty == true)
        // Back again: what was not sent is still there.
        try kept.save(.init(id: "d", name: "A", user: app.sample.person, refresh: "another"))
        app.keeper.follow()
        try await app.until("still unsent") { $0.spaces.first?.unsent == 1 }
        app.saver.seen = []
        try await app.keeper.export(app.sample.space)
        #expect(app.saver.seen.first?.values.first?.contains("Only here: Heath") == true)
        try await app.shown()
        try await app.keeper.leave(.discard)
        try await Sample.network(true)
    }

    @Test func theServersEndIsToldAlsoByTheNextStart() async throws {
        let http = try await TestServer(), secrets = FakeSecrets(), marker = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let kept = Credentials(secrets: secrets, name: "one", marker: marker)
        func account() -> Account { Account(server: AppServer(http.url, timeout: 60), kept: kept) }
        func ended(_ token: Engine.Token) -> Engine.End? { if case .ended(let end) = token { end } else { nil } }
        _ = try kept.device()
        try kept.save(.init(id: "d", name: "A", user: "bo", refresh: "r"))
        // An answer that says nothing of the sign-in ends nothing.
        http.set("/oauth/token", .made { _ in (400, "", #"{"error":"invalid_grant"}"#) })
        #expect(ended(await account().tokenForEngine(of: "bo", after: nil)) == nil)
        http.set("/oauth/token", .made { _ in (400, "", #"{"error":"invalid_grant","petalbook_reason":"device_signed_out","copies":"release","remove":["S"]}"#) })
        #expect(ended(await account().tokenForEngine(of: "kim", after: nil)) == nil)
        let end = Engine.End(code: "device_signed_out", copies: "release", remove: ["S"])
        #expect(ended(await account().tokenForEngine(of: "bo", after: nil)) == end)
        #expect(try kept.device()?.refresh == nil)
        #expect(ended(await account().tokenForEngine(of: "bo", after: nil)) == end)
        try account().adopt(id: "d", name: "A", .init(access_token: "a", refresh_token: "s", expires_in: 600))
        #expect(try kept.device()?.ended == nil)
    }
}

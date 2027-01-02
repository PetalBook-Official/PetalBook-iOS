import Foundation
import Testing
@testable import PetalBook

@MainActor final class FakeAddresses: PushAddresses {
    var registered = 0, unregistered = 0
    /// What iOS answers at once; nil: nothing yet.
    var token: Data? = Data([0xab, 0x01])
    var app: Pushing?
    func register() {
        registered += 1
        if let token { app?.registered(token) }
    }
    func unregister() { unregistered += 1 }
}

actor FakePushNotices: PushNotices {
    var state = Reminders.Standing.on, answer = Reminders.Standing.on
    var asked = 0
    /// How often it was asked how notices stand: once in each look of these tests.
    var looks = 0
    /// Runs while the system is asked how notices stand, once.
    private var during: (@MainActor @Sendable () -> Void)?
    func whileStanding(_ work: @escaping @MainActor @Sendable () -> Void) { during = work }
    var list: [ShownPush] = []
    func set(_ standing: Reminders.Standing, answer: Reminders.Standing = .on) { (state, self.answer) = (standing, answer) }
    func show(_ all: [ShownPush]) { list = all }
    func standing() async -> Reminders.Standing {
        looks += 1
        if let work = during {
            during = nil
            await work()
        }
        return state
    }
    func ask() async { asked += 1; state = answer }
    func shown() async -> [ShownPush] { list }
    func remove(_ ids: [String]) async { list.removeAll { ids.contains($0.identifier) } }
}

final class FakePushStore: PushKeeping {
    var keys: PushKeys?
    var failsToWrite = false, failsToDestroy = false
    func read() -> PushKeys? { keys }
    func write(_ keys: PushKeys) throws { if failsToWrite { throw CocoaError(.fileWriteUnknown) }; self.keys = keys }
    func destroy() -> Bool { if failsToDestroy { return false }; keys = nil; return true }
}

final class FakePushKept: PushKept { var state = Pushing.State() }

@MainActor final class FakePushServer: PushServer {
    struct Asked { let method: String, body: [String: String]? }
    var asked: [Asked] = []
    var answer: () -> AppServer.Answer? = { .init(status: 204, body: Data(), cookies: []) }
    var session: () -> Bool = { true }
    func hasSession(turn: Int) async -> Bool { session() }
    func send(_ method: String, _ body: [String: String]?, turn: Int) async -> AppServer.Answer? {
        asked.append(.init(method: method, body: body))
        return answer()
    }
    func methods() -> [String] { defer { asked = [] }; return asked.map(\.method) }
}

/// What a `Pushing` is made of, in memory.
@MainActor final class PushWorld {
    let addresses = FakeAddresses(), notices = FakePushNotices(), store = FakePushStore(), kept = FakePushKept(), server = FakePushServer()
    var who = Pushing.Sitting.somebody(device: "d1", turn: 1)
    var reminds: Reminders.Reminds?
    var leaves = 0, isPageUp = false
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A start of the app.
    func start() -> Pushing {
        let app = Pushing(addresses: addresses, notices: notices, store: store, kept: kept, server: server, kind: "apns_sandbox",
                          people: { self.who }, reminds: { self.reminds }, leaves: { self.leaves += 1 }, isPageUp: { self.isPageUp }, now: { self.now })
        addresses.app = app
        return app
    }
    /// The address that iOS answers with at once brings a second look, after the one that asked for it. Waits until that one
    /// has asked how notices stand: what is left of it then waits for nothing.
    func addressLooked(at place: SourceLocation = #_sourceLocation) async throws {
        try await eventually("the look that the address brought", at: place) { await notices.looks >= 2 }
    }
}

@MainActor struct PushingTests {
    private let world = PushWorld()
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
    private func answer(_ status: Int, _ error: String? = nil) -> AppServer.Answer {
        .init(status: status, body: Data(error.map { #"{"error":"\#($0)"}"# }?.utf8 ?? "".utf8), cookies: [])
    }

    // MARK: What the server is told

    @Test func theAddressIsToldAtEachStartAndWhenSomethingChanged() async throws {
        var app = world.start()
        await app.look(); await app.look()
        let body = try #require(world.server.asked.first?.body)
        #expect(world.server.methods() == ["PUT"])
        #expect(body == ["kind": "apns_sandbox", "address": "ab01", "key": PushKeys.text(world.store.keys!.publicKey), "auth": PushKeys.text(world.store.keys!.auth)])
        #expect(world.addresses.registered == 1)
        app = world.start()
        await app.look()
        #expect(world.server.methods() == ["PUT"])
        // Asked of iOS at every start.
        #expect(world.addresses.registered == 2)
        app.registered(Data([0x0f]))
        try await eventually("the new address is told") { !world.server.asked.isEmpty }
        #expect(world.server.asked.first?.body?["address"] == "0f")
        #expect(world.server.methods() == ["PUT"])
        world.reminds = .init(asOf: "2027-01-15T08:00:00.123Z", until: at(1_800_000_000))
        let left = world.leaves
        await app.look()
        let second = try #require(world.server.asked.first?.body)
        #expect(second["asOf"] == "2027-01-15T08:00:00.123Z" && second["until"] == "2027-01-15T08:00:00.000Z")
        #expect(app.until == at(1_800_000_000))
        #expect(world.leaves > left)
    }

    @Test func nothingIsAskedOfIOSBeforeSomebodyIsSignedInAndNoticesAreAllowed() async {
        let app = world.start()
        await world.notices.set(.unasked)
        await app.look()
        #expect(await app.state() == "unasked")
        await world.notices.set(.on)
        for one in [Pushing.Sitting.nobody, .unknown] { world.who = one; await app.look() }
        #expect(world.addresses.registered == 0 && world.store.keys == nil && world.server.asked.isEmpty)
    }

    @Test func theQuestionComesByItselfOnlyOverTheAccountsPage() async {
        let app = world.start()
        await world.notices.set(.unasked)
        await app.look()
        #expect(await world.notices.asked == 0)
        world.isPageUp = true
        world.who = .nobody
        await app.look()
        #expect(await world.notices.asked == 0)
        world.who = .somebody(device: "d1", turn: 1)
        await app.look(); await app.look()
        #expect(await world.notices.asked == 1)
        #expect(world.server.methods() == ["PUT"])
    }

    @Test func theQuestionWaitsForASessionAndAPageThatIsStillUp() async {
        let app = world.start()
        await world.notices.set(.unasked)
        world.isPageUp = true
        world.server.session = { false }
        await app.look()
        #expect(await world.notices.asked == 0, "no session")
        world.server.session = { self.world.isPageUp = false; return true }
        await app.look()
        #expect(await world.notices.asked == 0, "the page went meanwhile")
        world.isPageUp = true
        world.server.session = { true }
        await app.look()
        #expect(await world.notices.asked == 1)
    }

    /// What found no room is the server's from the next request on.
    @Test func whatLosesItsPlaceIsWithinTheUntilOfTheNextRequest() async throws {
        let folder = URL.temporaryDirectory.appending(path: "r-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: FakeNotices()), start = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970).rounded())
        let app = world.start()
        reminders.limit = { app.until }
        let account = (0..<60).map { Reminder(id: "a\($0)", at: start + 3600 + Double($0) * 60, title: "a\($0)", body: "", path: "/todos") }
        _ = try await reminders.set(account, of: .account, asOf: "2027-01-15T08:00:00Z", asks: false)
        world.reminds = reminders.reminds()
        await app.look()
        try await world.addressLooked()
        #expect(world.server.asked.last?.body?["asOf"] != nil && world.server.asked.last?.body?["until"] == nil, "told none")
        _ = try await reminders.set([Reminder(id: "l", at: start + 600, title: "l", body: "", path: "/todos")], of: .local, asks: false)
        world.reminds = reminders.reminds()
        _ = world.server.methods()
        await app.look()
        let lost = account[59].at
        #expect(world.server.asked.first?.body?["until"] == Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(lost))
        #expect(app.until == lost)
    }

    @Test func aRefusalIsNotAskedAgain() async {
        let app = world.start()
        await world.notices.set(.unasked, answer: .off)
        world.isPageUp = true
        await app.look(); await app.look()
        #expect(await app.enable() == "off")
        #expect(await world.notices.asked == 1)
        #expect(world.server.asked.isEmpty)
    }

    @Test func theButtonAsksAndRegisters() async {
        let app = world.start()
        await world.notices.set(.unasked)
        #expect(await app.enable() == "on")
        #expect(await world.notices.asked == 1)
        #expect(world.server.methods() == ["PUT"])
    }

    @Test func withoutAnAnswerItIsTriedAgain() async throws {
        let app = world.start()
        // The first one also brings the address.
        world.server.answer = { nil }
        await app.look()
        try await eventually("the address is told, also without an answer") { world.server.asked.count == 2 }
        _ = world.server.methods()
        for one in [nil, answer(500), answer(426), answer(429), answer(409, "other")] {
            world.server.answer = { one }
            await app.look()
            #expect(world.kept.state.told == nil)
        }
        #expect(world.server.methods().count == 5)
        world.server.answer = { self.answer(204) }
        await app.look(); await app.look()
        #expect(world.server.methods() == ["PUT"])
        #expect(await app.state() == "on")
    }

    @Test func aServerWithoutAKeySaysSoOnceForEachStart() async {
        world.reminds = .init(asOf: "2027-01-15T08:00:00Z", until: at(100))
        var app = world.start()
        await app.look()
        world.server.answer = { self.answer(409, "provider_not_configured") }
        app = world.start()
        await app.look(); await app.look()
        #expect(await app.state() == "unavailable")
        // The phone reminds of all then.
        #expect(app.until == nil)
        #expect(world.server.methods() == ["PUT", "PUT"])
        // It may have a key by now.
        world.server.answer = { self.answer(204) }
        #expect(await app.enable() == "on")
        #expect(world.server.methods() == ["PUT"])
    }

    @Test func turnedOffTheServerIsToldOnce() async {
        world.reminds = .init(asOf: "2027-01-15T08:00:00Z", until: at(100))
        let app = world.start()
        await app.look()
        _ = world.server.methods()
        await world.notices.set(.off)
        await app.look(); await app.look()
        #expect(world.server.methods() == ["DELETE"])
        #expect(await app.state() == "off")
        #expect(app.until == nil)
        await world.notices.set(.on)
        await app.look()
        #expect(world.server.methods() == ["PUT"])
    }

    /// A reminder said twice is a pity, one that is never said a fault.
    @Test func whileItIsNotKnownWhatTheServerTookThePhoneRemindsOfMore() async {
        func reminds(_ until: Date?) { world.reminds = .init(asOf: "2027-01-15T08:00:00Z", until: until) }
        let app = world.start()
        reminds(at(100))
        await app.look()
        #expect(app.until == at(100))
        world.server.answer = { nil }
        reminds(at(50))
        await app.look()
        #expect(app.until == at(100), "the old one may hold")
        reminds(at(200))
        await app.look()
        #expect(app.until == at(200), "the new one may")
        reminds(nil)
        await app.look()
        #expect(app.until == nil)
        // Nor is anything left to the server before it has said so.
        reminds(at(50))
        await app.look()
        #expect(app.until == nil)
        world.server.answer = { self.answer(204) }
        await app.look()
        #expect(app.until == at(50))
        // Kept for the next start, which schedules before the server has answered.
        #expect(world.start().until == at(50))
    }

    // MARK: Whose they are

    private func shown(_ id: String?, _ identifier: String, age: TimeInterval = 100) -> ShownPush {
        .init(identifier: identifier, id: id, at: world.now.addingTimeInterval(-age))
    }

    @Test func aSignOutDestroysTheKeysAtOnceAndWithoutANetwork() async throws {
        world.reminds = .init(asOf: "2027-01-15T08:00:00Z", until: at(100))
        let app = world.start()
        await app.look()
        try await world.addressLooked()
        _ = world.server.methods()
        await world.notices.show([shown("n1", "a")])
        world.server.answer = { nil }
        app.clear()
        // Before anything else has run.
        #expect(world.store.keys == nil && world.addresses.unregistered == 1)
        #expect(app.until == nil && world.kept.state.of == nil && world.kept.state.told == nil)
        try await eventually("the notices that are shown are taken away") { await world.notices.list.isEmpty }
        #expect(world.server.asked.isEmpty)
        world.who = .nobody
        await app.look()
        #expect(world.store.keys == nil)
    }

    @Test func somebodyElseAndANewSignInHaveOtherKeys() async {
        let app = world.start()
        await app.look()
        let first = world.store.keys
        world.who = .somebody(device: "d2", turn: 2)
        await app.look()
        let second = world.store.keys
        #expect(second != first && world.kept.state.of == "d2")
        world.who = .somebody(device: "d2", turn: 3)
        await app.look()
        #expect(world.store.keys != second)
        #expect(world.server.methods() == ["PUT", "PUT", "PUT"])
        // Asked of iOS again after each.
        #expect(world.addresses.registered == 3)
    }

    @Test func whatWasUnderWayAtTheSignOutIsNotKept() async {
        let app = world.start()
        world.server.answer = { app.clear(); return self.answer(204) }
        await app.look()
        #expect(world.kept.state.of == nil && world.kept.state.told == nil && world.store.keys == nil)
    }

    @Test func aSignInThatEndedElsewhereClearsAtTheNextLook() async throws {
        let app = world.start()
        await app.look()
        // What the address brought is over, and the app has ended.
        try await world.addressLooked()
        world.who = .nobody
        await world.start().look()
        #expect(world.store.keys == nil)
        #expect(world.addresses.unregistered == 1)
    }

    /// The app was deleted and installed again: the keychain outlives that.
    @Test func keysWithoutAStateFileAreDestroyed() async {
        let left = PushKeys.make()
        world.store.keys = left
        world.who = .nobody
        await world.start().look()
        #expect(world.store.keys == nil)
        world.store.keys = left
        world.who = .somebody(device: "d1", turn: 0)
        await world.start().look()
        #expect(world.store.keys != nil && world.store.keys != left)
    }

    @Test func keysThatCannotBeDestroyedAreTriedAgain() async {
        let app = world.start()
        await app.look()
        world.store.failsToDestroy = true
        app.clear()
        world.who = .nobody
        await app.look()
        #expect(world.store.keys != nil)
        world.store.failsToDestroy = false
        await app.look()
        #expect(world.store.keys == nil)
    }

    /// 11. Whoever signs in next, also the same device.
    @Test func keysThatCouldNotBeDestroyedAreNeverUsedAgain() async {
        let app = world.start()
        await app.look()
        let old = world.store.keys
        world.store.failsToDestroy = true
        app.clear()
        world.who = .somebody(device: "d1", turn: 2)
        await world.start().look()
        #expect(world.store.keys != nil && world.store.keys != old)
    }

    /// 12.
    @Test func keysThatCannotBeKeptMakeItUnavailable() async {
        let app = world.start()
        world.store.failsToWrite = true
        #expect(await app.enable() == "unavailable")
        #expect(world.server.asked.isEmpty)
        world.store.failsToWrite = false
        #expect(await app.enable() == "on")
    }

    /// 1. Another person signs in over the sign-in while the system or the server is asked.
    @Test func nothingOfTheOneBeforeIsSentOrKeptForTheOneNow() async throws {
        var app = world.start()
        await app.look()
        // What the address brought is over.
        try await world.addressLooked()
        _ = world.server.methods()
        world.reminds = .init(asOf: "2027-01-15T08:00:00Z", until: at(100))
        await world.notices.whileStanding { self.world.who = .somebody(device: "d2", turn: 2) }
        await app.look()
        #expect(world.server.asked.isEmpty, "the keys and the list are of the one before")
        app = world.start()
        // The address brings a look of its own, which tells the server of the one now: that one gets no answer.
        world.server.answer = {
            guard self.world.who != .somebody(device: "d3", turn: 3) else { return nil }
            self.world.who = .somebody(device: "d3", turn: 3)
            return self.answer(204)
        }
        await app.look()
        #expect(world.kept.state.told == nil && app.until == nil)
    }

    /// 4. A request whose answer is lost may have arrived.
    @Test func whatMayHaveArrivedIsNotTakenForTheLastAnswer() async {
        func reminds(_ until: TimeInterval) { world.reminds = .init(asOf: "2027-01-15T08:00:00Z", until: at(until)) }
        let app = world.start()
        reminds(100)
        await app.look()
        world.server.answer = { nil }
        reminds(50)
        await app.look()
        world.server.answer = { self.answer(204) }
        _ = world.server.methods()
        reminds(100)
        await app.look()
        #expect(world.server.methods() == ["PUT"], "the server may hold 50")
        // Turned off, and the answer to that is lost.
        await world.notices.set(.off)
        world.server.answer = { nil }
        await app.look()
        #expect(app.until == nil, "it may remind of nothing now")
        await world.notices.set(.on)
        world.server.answer = { self.answer(204) }
        _ = world.server.methods()
        await app.look()
        #expect(world.server.methods() == ["PUT"], "it may have nothing now")
    }

    /// 5. A phone that sends no `asOf` reminds of nothing of the account's itself.
    @Test func registeredWithoutATimeOfTheListThePhoneLeavesAllToTheServer() async throws {
        let app = world.start()
        world.server.answer = { nil }
        await app.look()
        try await eventually("the address is told, also without an answer") { world.server.asked.count == 2 }
        #expect(app.until == nil)
        world.server.answer = { self.answer(204) }
        await app.look()
        #expect(app.until == .distantPast)
        #expect(world.leaves == 1)
        #expect(world.start().until == .distantPast)
        await world.notices.set(.off)
        await app.look()
        #expect(app.until == nil)
    }

    /// 3. Before the first unlock the file is there and cannot be read.
    @Test func aStateThatCannotBeReadNowIsNotTakenForNone() async throws {
        let folder = URL.temporaryDirectory.appending(path: "push-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        PushFile(folder: folder).state = .init(of: "d1", told: "x", until: at(5))
        let path = folder.appending(path: "state.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let keys = PushKeys.make(), file = PushFile(folder: folder)
        world.store.keys = keys
        let app = Pushing(addresses: world.addresses, notices: world.notices, store: world.store, kept: file, server: world.server, kind: "apns",
                          people: { self.world.who }, reminds: { nil }, leaves: {}, isPageUp: { false })
        world.addresses.app = app
        await app.look()
        #expect(world.store.keys == keys && world.server.asked.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(file.state == Pushing.State(of: "d1", told: "x", until: at(5)))
    }

    @Test func nothingIsConcludedWhereItCannotBeSaidWhoIsThere() async {
        let app = world.start()
        await app.look()
        world.who = .unknown
        await app.look()
        #expect(world.store.keys != nil && world.addresses.unregistered == 0)
    }

    // MARK: What comes

    @Test func whatIsReadGoes() async {
        let app = world.start()
        await world.notices.show([shown("n1", "a"), shown("n2", "b"), shown(nil, "c"), shown("n5", "d", age: 30)])
        await app.came(["n1"])
        #expect(await world.notices.list.map(\.identifier) == ["b", "c", "d"])
        // One that came a moment ago stays, and one without an id while something is unread.
        await app.keep(["other"])
        #expect(await world.notices.list.map(\.identifier) == ["c", "d"])
        await app.keep([])
        #expect(await world.notices.list.map(\.identifier) == ["d"])
    }

    // MARK: Which of Apple's two services

    @Test func theKindIsDecidedByWhatSignedTheApp() {
        func profile(_ environment: String) -> Data {
            Data("\u{30}\u{82}junk<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>aps-environment</key><string>\(environment)</string></dict></dict></plist>junk".utf8)
        }
        #expect(SystemPushKind.of(profile: profile("development"), isSimulator: false) == "apns_sandbox")
        #expect(SystemPushKind.of(profile: profile("production"), isSimulator: false) == "apns")
        #expect(SystemPushKind.of(profile: nil, isSimulator: false) == "apns")
        #expect(SystemPushKind.of(profile: nil, isSimulator: true) == "apns_sandbox")
        #expect(SystemPushKind.now == "apns_sandbox")
    }

    @Test func theStateIsKeptInAFolderThatIsInNoBackup() throws {
        let folder = URL.temporaryDirectory.appending(path: "push-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PushFile(folder: folder)
        #expect(file.state == Pushing.State())
        file.state = .init(of: "d1", told: "x", until: at(5))
        #expect(PushFile(folder: folder).state == Pushing.State(of: "d1", told: "x", until: at(5)))
        let kept = try URL(filePath: folder.path(percentEncoded: false)).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(kept.isExcludedFromBackup == true)
    }

    // MARK: The request itself

    private func account(_ server: TestServer) throws -> (Account, AccountPushServer) {
        let marker = URL.temporaryDirectory.appending(path: "push-sign-in-\(UUID().uuidString)/marker")
        let kept = Credentials(secrets: FakeSecrets(), name: "one", marker: marker)
        _ = try kept.device()
        try kept.save(.init(id: "d1", name: "iPhone", refresh: "r1"))
        let app = AppServer(server.url, timeout: 60), account = Account(server: app, kept: kept)
        return (account, AccountPushServer(server: app, account: account))
    }

    private func tokens(_ n: Int) -> String { #"{"access_token":"a\#(n)","expires_in":600,"refresh_token":"r\#(n)"}"# }

    @Test func aRefusedTokenIsRenewedOnce() async throws {
        let server = try await TestServer(), (account, push) = try account(server), one = tokens(2), two = tokens(3)
        server.set("/oauth/token", .made { $0.contains("refresh_token=r1&") ? (200, "", one) : (200, "", two) })
        server.set("/api/app/push", .made { $0.contains("Bearer a2") ? (401, "", #"{"error":"token_expired"}"#) : (204, "", "") })
        #expect(await push.send("PUT", ["kind": "apns"], turn: account.turn)?.status == 204)
        let asked = server.heads.filter { $0.contains(" /api/app/push ") }
        #expect(asked.count == 2 && asked[1].hasPrefix("PUT ") && asked[1].contains("Bearer a3") && asked[1].hasSuffix(#"{"kind":"apns"}"#))
        server.set("/api/app/push", .made { _ in (204, "", "") })
        #expect(await push.send("DELETE", nil, turn: account.turn)?.status == 204)
        #expect(server.heads.last?.hasPrefix("DELETE /api/app/push ") == true)
    }

    @Test func anAnswerForTheSignInBeforeIsThrownAway() async throws {
        let server = try await TestServer(), (account, push) = try account(server), body = tokens(2), gate = DispatchSemaphore(value: 0)
        server.set("/oauth/token", .made { _ in (200, "", body) })
        server.set("/api/app/push", .late(gate, "", 204))
        let asked = Task { await push.send("PUT", [:], turn: account.turn)?.status }
        try await eventually("the server is asked") { server.asked.contains("/api/app/push") }
        try account.signOut()
        gate.signal()
        #expect(await asked.value == nil)
    }
}

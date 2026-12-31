import Foundation
import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The app's places with somebody signed in to a server of the test's, and the system in memory.
@MainActor private final class Phone {
    let world = PushWorld(), notices = FakeNotices(), server: TestServer
    let name = "push-places-\(UUID().uuidString)"
    let folder = URL.temporaryDirectory.appending(path: "push-places-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var window: UIWindow?

    init() async throws {
        server = try await TestServer()
        let kept = ServerData(server: server.url).credentials
        _ = try kept.device()
        try kept.save(.init(id: "d1", name: "iPhone", refresh: "r1"))
        tokens()
    }

    func tokens() { server.set("/oauth/token", .made { _ in (200, "", #"{"access_token":"a","expires_in":600,"refresh_token":"r2"}"#) }) }

    func start() throws -> Places {
        let parts = PushParts(addresses: world.addresses, notices: world.notices, store: world.store, kept: world.kept)
        let places = Places(server: server.url, defaults: try #require(UserDefaults(suiteName: name)), folder: folder, localStore: .nonPersistent(),
                            reminders: Reminders(folder: folder.appending(path: "r"), notices: notices), push: parts)
        world.addresses.app = places.pushing
        return places
    }

    /// The page has something to show, in a window in front.
    func front(_ places: Places) throws {
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = places.shell
        window.makeKeyAndVisible()
        places.shell.pageIsShown = true
        self.window = window
    }

    func clear(_ places: Places) async {
        window?.isHidden = true
        window = nil
        (AppDelegate.isPageUp, AppDelegate.pushing) = (nil, nil)
        try? places.account.signIn.account.signOut()
        await places.close()
        UserDefaults().removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor @Suite(.serialized) struct PushPlacesTests {
    private func until(_ isSo: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await isSo() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 2. Another person over the sign-in, with no sign-out.
    @Test func theListOfTheOneBeforeIsNoLongerTheAccounts() async throws {
        let phone = try await Phone(), places = try phone.start(), account = places.account.signIn.account
        let item = Reminder(id: "a", at: .now + 3600, title: "A", body: "", path: "/todos")
        func count() async -> Int { await phone.notices.waiting.count }
        func list() async throws { _ = try await places.reminders.set([item], of: .account, asOf: "2027-01-15T08:00:00Z", asks: false) }
        let tokens = Account.Tokens(access_token: "a", refresh_token: "r9", expires_in: 600)
        account.identify("u1")
        try await list()
        // The same person signs in anew.
        try account.adopt(id: "d1", name: "iPhone", tokens)
        account.identify("u1")
        try await until { await count() == 1 }
        #expect(await count() == 1 && places.reminders.reminds() != nil)
        // The same person as another device: it stays, once the server has said who it is.
        try account.adopt(id: "d2", name: "iPhone", tokens)
        #expect(places.reminders.reminds() == nil, "nobody knows yet whose it is")
        try await until { await count() == 0 }
        #expect(await count() == 0)
        account.identify("u1")
        try await until { await count() == 1 }
        #expect(await count() == 1 && places.reminders.reminds() != nil)
        // Another person.
        try account.adopt(id: "d3", name: "iPhone", tokens)
        account.identify("u2")
        try await until { await count() == 0 }
        #expect(await count() == 0 && places.reminders.reminds() == nil && places.reminders.list(.account).isEmpty)
        await phone.clear(places)
    }

    /// The question never comes over the sign-in page: not where the refresh was refused without a final reason.
    @Test func theQuestionDoesNotComeAfterARefusal() async throws {
        let phone = try await Phone()
        await phone.world.notices.set(.unasked)
        // The token is kept, and the page shows the sign-in.
        phone.server.set("/oauth/token", .made { _ in (400, "", #"{"error":"invalid_grant"}"#) })
        let places = try phone.start()
        try phone.front(places)
        await places.pushing?.look()
        #expect(await phone.world.notices.asked == 0)
        await phone.clear(places)
    }

    /// A start with somebody signed in: the page works by its cookie, and there is no token yet.
    @Test func aColdStartTellsThePageAndAsksOnceThereIsASession() async throws {
        let phone = try await Phone()
        await phone.world.notices.set(.unasked)
        // As without a network.
        phone.server.set("/oauth/token", .made { _ in (500, "", "") })
        let places = try phone.start()
        try phone.front(places)
        #expect(places.isAccountUp && places.tellsOfNews())
        await places.pushing?.look()
        #expect(await phone.world.notices.asked == 0)
        phone.tokens()
        places.shell.pageIsShown = true
        EngineNetwork.shared.set(isOnline: false, isMetered: false)
        EngineNetwork.shared.set(isOnline: true, isMetered: false)
        try await until { await phone.world.notices.asked == 1 }
        #expect(await phone.world.notices.asked == 1)
        await phone.clear(places)
    }

    /// 13.
    @Test func aRequestThatDidNotArriveIsMadeAgainWhenTheNetworkIsBack() async throws {
        let phone = try await Phone()
        phone.server.set("/api/app/push", .made { _ in (500, "", "") })
        let places = try phone.start()
        func puts() -> Int { phone.server.asked.filter { $0 == "/api/app/push" }.count }
        try await until { puts() > 0 }
        try await Task.sleep(for: .milliseconds(200))
        let before = puts()
        #expect(before > 0)
        phone.server.set("/api/app/push", .made { _ in (204, "", "") })
        EngineNetwork.shared.set(isOnline: false, isMetered: false)
        EngineNetwork.shared.set(isOnline: true, isMetered: false)
        try await until { puts() > before }
        #expect(puts() > before)
        await phone.clear(places)
    }

    /// 1. The request is for the sign-in it was made for.
    @Test func aRequestForAnotherSignInIsNotMade() async throws {
        let phone = try await Phone(), places = try phone.start(), account = places.account.signIn.account
        let server = AccountPushServer(server: AppServer(phone.server.url), account: account), before = account.turn
        try account.adopt(id: "d2", name: "iPhone", .init(access_token: "a", refresh_token: "r3", expires_in: 600))
        let asked = phone.server.asked.filter { $0 == "/api/app/push" }.count
        #expect(await server.send("PUT", [:], turn: before) == nil)
        #expect(phone.server.asked.filter { $0 == "/api/app/push" }.count == asked)
        await phone.clear(places)
    }
}

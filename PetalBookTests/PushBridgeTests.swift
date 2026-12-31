import Foundation
import Testing
import WebKit
@testable import PetalBook

@MainActor @Suite(.serialized) struct PushBridgeTests {
    private let world = PushWorld()

    /// 6. Also in a build without places, where notices are pushed all the same.
    @Test func theCallsAreListedInTheAccountPlaceInEveryBuild() {
        for (place, hasPlaces) in [(PlaceKind.account, true), (.account, false), (.local, true)] {
            let calls = ShellBridge.listed(in: place, hasPlaces: hasPlaces), events = ShellBridge.events(in: place, hasPlaces: hasPlaces)
            for name in ["push.state", "push.enable", "notices.keep"] { #expect(calls.contains(name) == (place == .account), "\(name)") }
            #expect(events.contains("notices.changed") == (place == .account))
            #expect(events.contains("nav.open"))
            #expect(calls.contains("places.open") == hasPlaces && calls.contains("reminders.set") == hasPlaces)
        }
    }

    @Test func theAppAnswersPushInABuildWithoutPlaces() async throws {
        let bridge = ShellBridge(place: .account, hasPlaces: false)
        #expect(try await bridge.answerOfPush("push.state", [:], world.start()) as? [String: String] == ["state": "on"])
    }

    /// As the app makes them at its start. A sign-out takes the account's push with it.
    @Test func thePlacesHaveTheOnePushing() async throws {
        let name = "push-\(UUID().uuidString)", folder = URL.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        defer {
            UserDefaults().removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
            (AppDelegate.isPageUp, AppDelegate.pushing) = (nil, nil)
        }
        let parts = PushParts(addresses: world.addresses, notices: world.notices, store: world.store, kept: world.kept)
        let places = Places(server: URL(string: "http://127.0.0.1:1")!, defaults: try #require(UserDefaults(suiteName: name)), folder: folder,
                            localStore: .nonPersistent(), reminders: Reminders(folder: folder.appending(path: "r"), notices: FakeNotices()), push: parts)
        #expect(places.pushing != nil)
        #expect(!places.isAccountUp && !places.tellsOfNews())
        #expect(AppDelegate.isPageUp?() == false)
        world.store.keys = .make()
        try await eventually("the keys that were left are destroyed") {
            places.look()
            return world.store.keys == nil
        }
        // Nobody is signed in: keys that were left are destroyed.
        #expect(world.store.keys == nil && world.server.asked.isEmpty)
        await places.close()
    }

    @Test func theCallsAreAnswered() async throws {
        let bridge = ShellBridge(place: .account, hasPlaces: true), app = world.start()
        #expect(try await bridge.answerOfPush("push.state", [:], app) as? [String: String] == ["state": "on"])
        await world.notices.set(.unasked)
        #expect(try await bridge.answerOfPush("push.state", [:], app) as? [String: String] == ["state": "unasked"])
        #expect(try await bridge.answerOfPush("push.enable", [:], app) as? [String: String] == ["state": "on"])
        await world.notices.show([.init(identifier: "a", id: "n1", at: .distantPast)])
        _ = try await bridge.answerOfPush("notices.keep", ["unread": [String]()], app)
        #expect(await world.notices.list.isEmpty)
    }

    @Test func badPayloadsAreDeniedAndTheLocalPlaceHasNone() async {
        let bridge = ShellBridge(place: .account, hasPlaces: true), app = world.start()
        for payload: [String: Any] in [[:], ["unread": "a"], ["unread": [1]], ["unread": [""]], ["unread": ["a/b"]], ["unread": Array(repeating: "a", count: 101)]] {
            await #expect(throws: ShellBridge.Refusal.denied) { _ = try await bridge.answerOfPush("notices.keep", payload, app) }
        }
        await #expect(throws: ShellBridge.Refusal.unsupported) { _ = try await ShellBridge(place: .local, hasPlaces: true).answerOfPush("push.state", [:], app) }
    }
}

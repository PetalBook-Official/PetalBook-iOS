import Foundation
import Security
import Testing
import UIKit
import UserNotifications
@testable import PetalBook

/// In the running app: what the system lets it do, and what the bundle says.
@MainActor @Suite(.serialized) struct PushSetupTests {
    private func group() throws -> String {
        try #require(Bundle.main.object(forInfoDictionaryKey: "PBPushGroup") as? String)
    }

    private func find(_ service: String, group: String?) -> (status: OSStatus, group: String?) {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitOne]
        if let group { query[kSecAttrAccessGroup] = group }
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        return (status, (found as? [String: Any])?[kSecAttrAccessGroup as String] as? String)
    }

    /// The extension reads the push group: the refresh token must never lie there.
    @Test func whatTheCredentialsWriteIsNotInTheExtensionsGroup() throws {
        let push = try group(), keychain = Keychain(service: "app.petalbook.tests.\(UUID().uuidString)")
        #expect(push.hasSuffix("app.petalbook.push"))
        try keychain.write("one", Data("secret".utf8))
        defer { try? keychain.delete("one") }
        let own = find(keychain.service, group: nil)
        #expect(own.status == errSecSuccess)
        #expect(own.group == String(push.dropLast("app.petalbook.push".count)) + "app.petalbook.ios")
        #expect(find(keychain.service, group: push).status == errSecItemNotFound)
    }

    @Test func thePushKeysAreInTheirGroup() throws {
        let store = PushStore(group: try group(), service: "app.petalbook.tests.\(UUID().uuidString)")
        defer { _ = store.destroy() }
        #expect(store.read() == nil)
        let one = PushKeys.make(), other = PushKeys.make()
        try store.write(one)
        #expect(store.read() == one)
        try store.write(other)
        #expect(store.read() == other)
        #expect(find(store.service, group: nil).group == store.group)
        var found: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: store.service, kSecReturnAttributes: true]
        #expect(SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess)
        let attributes = try #require(found as? [String: Any])
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect((attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false)
        #expect(store.destroy())
        #expect(store.read() == nil)
        #expect(store.destroy())
        #expect(PushStore.service == "app.petalbook.push")
    }

    @Test func theBundleSaysWhatPushNeeds() throws {
        #expect((Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("remote-notification") == true)
        let plugins = try #require(Bundle.main.builtInPlugInsURL)
        let notices = try #require(Bundle(url: plugins.appending(path: "PetalBookNotices.appex")))
        #expect(notices.bundleIdentifier == "app.petalbook.ios.push")
        for key in ["CFBundleShortVersionString", "CFBundleVersion", "PBPushGroup"] {
            #expect(notices.object(forInfoDictionaryKey: key) as? String == Bundle.main.object(forInfoDictionaryKey: key) as? String, "\(key)")
        }
        let it = try #require(notices.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])
        #expect(it["NSExtensionPointIdentifier"] as? String == "com.apple.usernotifications.service")
        #expect(it["NSExtensionPrincipalClass"] as? String == "PetalBookNotices.NoticeService")
    }

    @Test func thePrivacyManifestNamesTheDeviceID() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let all = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let types = try #require(all["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let id = try #require(types.first { $0["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeDeviceID" })
        #expect(id["NSPrivacyCollectedDataTypeLinked"] as? Bool == true)
        #expect(id["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
        #expect(id["NSPrivacyCollectedDataTypePurposes"] as? [String] == ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
    }

    @Test(arguments: [("en-US", ["New share or invitation", "To-do reminder", "Account and security notice", "Urgent announcement", "New notification"]),
                      ("zh-CN", ["新的分享或邀请", "待办提醒", "账号与安全通知", "紧急公告", "新通知"]),
                      // No words of it: as the rest of the app's own.
                      ("de-DE", [])])
    func theCategoriesSayTheSentence(_ tag: String, _ sentences: [String]) {
        let before = UserDefaults.standard.string(forKey: Words.key)
        defer { UserDefaults.standard.set(before, forKey: Words.key) }
        #expect(Words.use(tag))
        let all = Dictionary(uniqueKeysWithValues: PushCategories.all().map { ($0.identifier, $0.hiddenPreviewsBodyPlaceholder) })
        #expect(all.keys.sorted() == ["account", "announcements", "reminders", "results", "shares"])
        let said = ["shares", "reminders", "account", "announcements", "results"].map { all[$0]! }
        if sentences.isEmpty { #expect(said.allSatisfy { !$0.isEmpty }) } else { #expect(said == sentences) }
    }

    /// `simctl push` brings no silent one: the handler is called as iOS calls it.
    @Test func aSilentPushTakesAwayAndIsAlwaysAnswered() async {
        let notices = FakePushNotices(), before = AppDelegate.notices
        AppDelegate.notices = notices
        defer { AppDelegate.notices = before }
        await notices.show([.init(identifier: "a", id: "n1", at: .now), .init(identifier: "b", id: "n2", at: .now)])
        for (info, expected): ([AnyHashable: Any], UIBackgroundFetchResult) in [(["aps": ["content-available": 1], "read": ["n1"]], .newData), (["aps": [:]], .noData)] {
            let result = await withCheckedContinuation { (done: CheckedContinuation<UIBackgroundFetchResult, Never>) in
                AppDelegate().application(.shared, didReceiveRemoteNotification: info) { done.resume(returning: $0) }
            }
            #expect(result == expected)
        }
        #expect(await notices.list.map(\.identifier) == ["b"])
    }

    private func registered() async -> [String: String] {
        await withCheckedContinuation { (done: CheckedContinuation<[String: String], Never>) in
            UNUserNotificationCenter.current().getNotificationCategories { @Sendable all in
                done.resume(returning: Dictionary(uniqueKeysWithValues: all.map { ($0.identifier, $0.hiddenPreviewsBodyPlaceholder) }))
            }
        }
    }

    /// The app that hosts the tests has started as any other.
    @Test func theCategoriesAreRegisteredAtTheStartAndInAnotherLanguage() async throws {
        #expect(await registered().keys.sorted() == ["account", "announcements", "reminders", "results", "shares"])
        let before = UserDefaults.standard.string(forKey: Words.key)
        defer {
            UserDefaults.standard.set(before, forKey: Words.key)
            PushCategories.register()
        }
        for (tag, sentence) in [("zh-CN", "待办提醒"), ("en-US", "To-do reminder")] {
            _ = try ShellBridge().answer("language.set", ["tag": tag])
            var said: String?
            for _ in 0..<200 where said != sentence {
                try await Task.sleep(for: .milliseconds(10))
                said = await registered()["reminders"]
            }
            #expect(said == sentence)
        }
    }

    @Test func whereATapLeads() {
        func request(_ info: [AnyHashable: Any]) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.userInfo = info
            return UNNotificationRequest(identifier: "x", content: content, trigger: nil)
        }
        #expect(NoticeTaps.target(request(["aps": [:], "n": "a1"]))! == (.account, "/notifications/a1"))
        #expect(NoticeTaps.target(request(["aps": [:], "n": ""]))! == (.account, "/notifications"))
        #expect(NoticeTaps.target(request(["aps": [:], "n": "a/../b"]))! == (.account, "/notifications"))
        #expect(NoticeTaps.target(request([:])) == nil)
        let reminder = Notice(place: .local, reminder: Reminder(id: "a", at: .now, title: "t", body: "", path: "/todos"))
        #expect(NoticeTaps.target(reminder.request)! == (.local, "/todos"))
        for path in ["/notifications", "/notifications/announcement:3"] { #expect(Places.address(path) != nil) }
    }
}

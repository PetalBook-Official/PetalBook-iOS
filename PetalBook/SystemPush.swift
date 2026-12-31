import UIKit
import UserNotifications

/// Which of Apple's two services an app gets its address from: by what signed it, not by how it was built.
enum SystemPushKind {
    static var now: String {
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        return of(profile: profile, isSimulator: isSimulator)
    }

    /// Without a profile the app came from the store or TestFlight. The profile is a signed message with a list in it.
    static func of(profile: Data?, isSimulator: Bool) -> String {
        if isSimulator { return "apns_sandbox" }
        guard let profile, let from = profile.range(of: Data("<?xml".utf8)), let to = profile.range(of: Data("</plist>".utf8), in: from.lowerBound..<profile.endIndex),
              let all = try? PropertyListSerialization.propertyList(from: profile[from.lowerBound..<to.upperBound], format: nil) as? [String: Any],
              (all["Entitlements"] as? [String: Any])?["aps-environment"] as? String == "development" else { return "apns" }
        return "apns_sandbox"
    }
}

struct SystemPushAddresses: PushAddresses {
    func register() { UIApplication.shared.registerForRemoteNotifications() }
    func unregister() { UIApplication.shared.unregisterForRemoteNotifications() }
}

/// It answers on threads of its own, so only what may cross them leaves the closures.
struct SystemPushNotices: PushNotices {
    func standing() async -> Reminders.Standing { await SystemNotices().standing() }
    func ask() async { await SystemNotices().ask() }

    func shown() async -> [ShownPush] {
        await withCheckedContinuation { (done: CheckedContinuation<[ShownPush], Never>) in
            UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable notices in
                done.resume(returning: notices.filter { $0.request.content.userInfo["aps"] != nil }.map {
                    ShownPush(identifier: $0.request.identifier, id: Pushed($0.request.content.userInfo).id, at: $0.date)
                })
            }
        }
    }

    func remove(_ ids: [String]) async { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
}

/// What the app's part of the system is, for the one `Pushing`.
@MainActor struct PushParts {
    var addresses: any PushAddresses
    var notices: any PushNotices
    var store: any PushKeeping
    var kept: any PushKept

    /// Nil: the build names no group for the keys.
    static func system() -> PushParts? {
        PushStore.ofBundle().map { PushParts(addresses: SystemPushAddresses(), notices: SystemPushNotices(), store: $0, kept: PushFile()) }
    }
}

/// One category for each group: where a locked screen hides what a notice says, the group's sentence stands there.
@MainActor enum PushCategories {
    static func all() -> Set<UNNotificationCategory> {
        let bundle = Words.bundle
        return Set(PushGroup.allCases.map { group in
            let sentence = switch group {
            case .shares: String(localized: "New share or invitation", bundle: bundle)
            case .reminders: String(localized: "To-do reminder", bundle: bundle)
            case .account: String(localized: "Account and security notice", bundle: bundle)
            case .announcements: String(localized: "Urgent announcement", bundle: bundle)
            case .results: String(localized: "New notification", bundle: bundle)
            }
            return UNNotificationCategory(identifier: group.rawValue, actions: [], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: sentence, options: [])
        })
    }

    /// At each start, before anything is scheduled, and again in another language.
    static func register() { UNUserNotificationCenter.current().setNotificationCategories(all()) }
}

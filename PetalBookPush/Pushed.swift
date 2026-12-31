import Foundation
import UserNotifications

/// A group of the account's notices: Core's `docs/api.md`, "What is pushed".
enum PushGroup: String, CaseIterable, Sendable {
    case shares, reminders, account, announcements, results
}

/// What the server had Apple bring: Core's `docs/api.md`, "The messages".
struct Pushed: Sendable {
    struct Details: Equatable, Sendable { let title, body: String }

    /// Nil: one that stands for several, a test, or nothing that may stand in an address.
    let id: String?
    let group: PushGroup
    private let sealed: String?

    init(_ info: [AnyHashable: Any]) {
        id = (info["n"] as? String).flatMap { Self.isID($0) ? $0 : nil }
        // One that this version does not know says no more than that there is something.
        group = (info["g"] as? String).flatMap(PushGroup.init) ?? .results
        sealed = info["e"] as? String
    }

    /// What was read on another device. Nil: the message is not of that.
    static func read(_ info: [AnyHashable: Any]) -> Set<String>? {
        (info["read"] as? [Any]).map { Set($0.compactMap { $0 as? String }.filter(isID)) }
    }

    /// What an address of the interface may have in it, in one piece.
    static func isID(_ text: String) -> Bool {
        (1...200).contains(text.utf8.count) && text.utf8.allSatisfy {
            switch $0 {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: ":"), UInt8(ascii: "-"): true
            default: false
            }
        }
    }

    /// Where a tap leads.
    static func path(_ id: String?) -> String { id.flatMap { isID($0) ? "/notifications/\($0)" : nil } ?? "/notifications" }

    /// Who and what. Nil: only the sentence is for showing, whatever the reason is.
    func details(_ keys: PushKeys?) -> Details? {
        guard let id, let sealed, sealed.utf8.count <= 4096, let data = PushKeys.data(sealed), let plain = keys?.open(data),
              let all = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
              // Else the details of one notice could be put on another.
              all["n"] as? String == id else { return nil }
        func words(_ name: String) -> String { (all[name] as? String).flatMap { $0.unicodeScalars.count <= 200 ? $0 : nil } ?? "" }
        let title = words("title")
        return title.isEmpty ? nil : Details(title: title, body: words("body"))
    }

    /// What the extension hands the system: the sentence is the body it came with.
    static func content(_ content: UNNotificationContent, keys: PushKeys?) -> UNNotificationContent {
        guard let details = Pushed(content.userInfo).details(keys), let shown = content.mutableCopy() as? UNMutableNotificationContent else { return content }
        shown.title = details.title
        shown.body = details.body
        return shown
    }
}

import UIKit
import UserNotifications

/// A to-do with a time, as a page hands it over: Core's `docs/design/apps.md` §7.2, "Reminders".
struct Reminder: Codable, Equatable, Sendable {
    var id: String
    var at: Date
    /// What the notice says: the to-do's name, and its space's or "".
    var title, body: String
    /// Where a tap leads, an address of the interface.
    var path: String

    /// The whole list of `reminders.set`, or nil where anything in it is not as the contract has it.
    @MainActor static func read(_ items: Any?) -> [Reminder]? {
        guard let items = items as? [[String: Any]], items.count <= 100 else { return nil }
        let whole = ISO8601DateFormatter(), parts = ISO8601DateFormatter()
        parts.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var all: [Reminder] = [], ids: Set<String> = []
        for item in items {
            guard let id = item["id"] as? String, isID(id), ids.insert(id).inserted,
                  let time = item["at"] as? String, let at = whole.date(from: time) ?? parts.date(from: time),
                  let title = item["title"] as? String, (1...200).contains(title.unicodeScalars.count),
                  let body = item["body"] as? String, body.unicodeScalars.count <= 200,
                  let path = item["path"] as? String, path.unicodeScalars.count <= 500, Places.address(path) != nil else { return nil }
            all.append(Reminder(id: id, at: at, title: title, body: body, path: path))
        }
        return all
    }

    private static func isID(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy {
            switch $0 {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
    }
}

/// A notice as the system has it.
struct Notice: Equatable, Sendable {
    /// iOS keeps 64 of an app that are still to come, and does not say which.
    static let most = 60
    private static let start = "reminder."

    var place: PlaceKind
    var reminder: Reminder

    /// Of the to-do and its time: with another time it is another one.
    var id: String { "\(Self.start)\(place.rawValue).\(reminder.id).\(Int(reminder.at.timeIntervalSince1970))" }
    static func isOurs(_ id: String) -> Bool { id.hasPrefix(start) }

    /// All that the lists have. A to-do that was copied to the account is in both: the same title at the same minute is one
    /// notice, the account's.
    static func all(_ lists: [PlaceKind: [Reminder]]) -> [Notice] {
        struct Said: Hashable { let title: String, minute: Double }
        func said(_ one: Reminder) -> Said { Said(title: one.title, minute: (one.at.timeIntervalSince1970 / 60).rounded(.down)) }
        let account = lists[.account] ?? [], known = Set(account.map(said))
        return account.map { Notice(place: .account, reminder: $0) }
            + (lists[.local] ?? []).filter { !known.contains(said($0)) }.map { Notice(place: .local, reminder: $0) }
    }

    /// Those that the system is given: the soonest that are still to come.
    static func toCome(_ all: [Notice], now: Date) -> [Notice] {
        let sorted = all.filter { $0.reminder.at > now }.sorted { ($0.reminder.at, $0.id) < ($1.reminder.at, $1.id) }
        return Array(sorted.prefix(most))
    }

    /// The instant by the calendar in UTC, so that another time zone does not move it.
    static func components(of instant: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
        parts.calendar = calendar
        parts.timeZone = calendar.timeZone
        return parts
    }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = .default
        content.userInfo = ["place": place.rawValue, "id": reminder.id, "at": reminder.at.timeIntervalSince1970, "path": reminder.path]
        return UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: Self.components(of: reminder.at), repeats: false))
    }

    init(place: PlaceKind, reminder: Reminder) { (self.place, self.reminder) = (place, reminder) }

    /// Nil: not one of these.
    init?(_ request: UNNotificationRequest) {
        let info = request.content.userInfo
        guard Self.isOurs(request.identifier), let place = (info["place"] as? String).flatMap({ PlaceKind(rawValue: $0) }), let id = info["id"] as? String,
              let at = info["at"] as? Double, let path = info["path"] as? String else { return nil }
        self.init(place: place, reminder: Reminder(id: id, at: Date(timeIntervalSince1970: at), title: request.content.title, body: request.content.body, path: path))
    }
}

/// The system's notices: `SystemNotices`, and memory in tests.
protocol Notices: Sendable {
    func standing() async -> Reminders.Standing
    /// The system's question. It returns once it is answered.
    func ask() async
    /// Those that are still to come, and those that lie in the system's list, by their ids.
    func pending() async -> [String: Notice]
    func shown() async -> [String]
    func add(_ notice: Notice) async
    func removePending(_ ids: [String]) async
    func removeShown(_ ids: [String]) async
}

/// It answers on threads of its own, so only what may cross them leaves the closures.
struct SystemNotices: Notices {
    func standing() async -> Reminders.Standing {
        await withCheckedContinuation { (done: CheckedContinuation<Reminders.Standing, Never>) in
            UNUserNotificationCenter.current().getNotificationSettings { @Sendable settings in
                switch settings.authorizationStatus {
                case .notDetermined: done.resume(returning: .unasked)
                case .denied: done.resume(returning: .off)
                default: done.resume(returning: .on)
                }
            }
        }
    }

    func ask() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in done.resume() }
        }
    }

    func pending() async -> [String: Notice] {
        await withCheckedContinuation { (done: CheckedContinuation<[String: Notice], Never>) in
            UNUserNotificationCenter.current().getPendingNotificationRequests { @Sendable requests in
                var all: [String: Notice] = [:]
                for request in requests { if let notice = Notice(request) { all[request.identifier] = notice } }
                done.resume(returning: all)
            }
        }
    }

    func shown() async -> [String] {
        await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable notices in
                done.resume(returning: notices.map { $0.request.identifier }.filter { Notice.isOurs($0) })
            }
        }
    }

    func add(_ notice: Notice) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            // Refused where notices are off: it is given again when the app comes to the front.
            UNUserNotificationCenter.current().add(notice.request) { @Sendable _ in done.resume() }
        }
    }

    func removePending(_ ids: [String]) async { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids) }
    func removeShown(_ ids: [String]) async { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
}

/// Keeps the list of each place, and has the system show both, whichever place has the page.
@MainActor final class Reminders {
    /// Whether the app may show notices.
    enum Standing: String, Sendable { case on, off, unasked }

    /// Beside the folders of the engines. Not in a backup: the pages hand the lists over again.
    static let standard = URL.applicationSupportDirectory.appending(path: "Reminders", directoryHint: .isDirectory)

    private let folder: URL
    private let notices: any Notices
    private let now: () -> Date
    /// One after the other, in the order they come.
    private var last: Task<Void, Never>?

    init(folder: URL = Reminders.standard, notices: any Notices = SystemNotices(), now: @escaping () -> Date = { .now }) {
        self.folder = folder
        self.notices = notices
        self.now = now
    }

    /// `reminders.set`: the list of a place, in place of the one there was. `asks`: the person has just set a time, so the
    /// system's question may come. It fails where the list cannot be kept, which is then as it was.
    func set(_ list: [Reminder], of place: PlaceKind, asks: Bool) async throws -> Standing {
        try await next {
            // First, as the question may stand for long.
            try self.keep(list, of: place)
            if asks, await self.notices.standing() == .unasked { await self.notices.ask() }
            await self.apply()
            return await self.notices.standing()
        }
    }

    /// Whoever had the place has signed out. At once, as the app may be ended; and after what is still under way.
    func clear(_ place: PlaceKind) {
        try? FileManager.default.removeItem(at: file(place))
        Task {
            try? await next {
                try? FileManager.default.removeItem(at: self.file(place))
                await self.apply()
            }
        }
    }

    /// The app came to the front: the next ones are given to the system, and all of them again if it has lost them or was not
    /// allowed to show any.
    func refresh() async {
        try? await next { if self.hasLists { await self.apply() } }
    }

    private func next<Value: Sendable>(_ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        let before = last
        let task: Task<Value, any Error> = Task {
            await before?.value
            return try await work()
        }
        last = Task { _ = try? await task.value }
        return try await task.value
    }

    private func apply() async {
        let all = Notice.all([.local: list(.local), .account: list(.account)]), wanted = Notice.toCome(all, now: now())
        let pending = await notices.pending(), ids = Set(wanted.map(\.id))
        let gone = pending.keys.filter { !ids.contains($0) }
        if !gone.isEmpty { await notices.removePending(gone) }
        for notice in wanted where pending[notice.id] != notice { await notices.add(notice) }
        // One of a to-do that is done, deleted or has another time says nothing any more.
        let known = Set(all.map(\.id)), old = await notices.shown().filter { !known.contains($0) }
        if !old.isEmpty { await notices.removeShown(old) }
    }

    // MARK: The lists

    private func file(_ place: PlaceKind) -> URL { folder.appending(path: "\(place.rawValue).json", directoryHint: .notDirectory) }
    private var hasLists: Bool { [PlaceKind.local, .account].contains { FileManager.default.fileExists(atPath: file($0).path(percentEncoded: false)) } }

    /// Nothing where it cannot be read: the page sends it again.
    func list(_ place: PlaceKind) -> [Reminder] {
        guard let data = try? Data(contentsOf: file(place)) else { return [] }
        return (try? JSONDecoder().decode([Reminder].self, from: data)) ?? []
    }

    private func keep(_ list: [Reminder], of place: PlaceKind) throws {
        // As the engine's folder: in no backup, and readable from the first unlock on.
        let folder = try EngineFolder.prepare(folder)
        try JSONEncoder().encode(list).write(to: folder.appending(path: file(place).lastPathComponent), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Where a tapped notice leads. The tap that starts the app may come before there is a page, and waits for it.
@MainActor final class TappedNotice {
    private var go: ((PlaceKind, String) -> Void)?
    private var waiting: (PlaceKind, String)?

    nonisolated init() {}

    func take(_ place: PlaceKind, _ path: String) {
        if let go { go(place, path) } else { waiting = (place, path) }
    }

    func lead(_ go: @escaping (PlaceKind, String) -> Void) {
        self.go = go
        if let (place, path) = waiting { go(place, path) }
        waiting = nil
    }
}

/// Hears of a notice that was tapped, and has them shown with the app in front too. It has to be there before the app has
/// started, or the tap that started it is lost. The system calls it on any thread.
final class NoticeTaps: NSObject, UNUserNotificationCenterDelegate {
    private let opened: @MainActor @Sendable (PlaceKind, String) -> Void

    init(opened: @escaping @MainActor @Sendable (PlaceKind, String) -> Void) {
        self.opened = opened
        super.init()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let notice = Notice(response.notification.request) {
            let (place, path, opened) = (notice.place, notice.reminder.path, opened)
            Task { @MainActor in opened(place, path) }
        }
        completionHandler()
    }
}

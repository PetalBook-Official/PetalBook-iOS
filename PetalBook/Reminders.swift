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

    /// `asOf`: the server's time of the list, as it came. Nil: it is none.
    static func asOf(_ value: Any?) -> String? {
        guard let text = value as? String, text.utf8.count <= 40, date(text) != nil else { return nil }
        return text
    }

    private static func date(_ text: String) -> Date? {
        let whole = ISO8601DateFormatter(), parts = ISO8601DateFormatter()
        parts.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return whole.date(from: text) ?? parts.date(from: text)
    }

    /// The whole list of `reminders.set`, or nil where anything in it is not as the contract has it.
    @MainActor static func read(_ items: Any?) -> [Reminder]? {
        guard let items = items as? [[String: Any]], items.count <= 100 else { return nil }
        var all: [Reminder] = [], ids: Set<String> = []
        for item in items {
            guard let id = item["id"] as? String, isID(id), ids.insert(id).inserted,
                  let time = item["at"] as? String, let at = date(time),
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

    /// The same for the phone's own and the pushed: its placeholder stands where a locked screen hides what is said.
    static let category = PushGroup.reminders.rawValue

    var place: PlaceKind
    var reminder: Reminder
    /// The version before gave none, and such a request is given again.
    var category = Notice.category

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
    static func toCome(_ all: [Notice], now: Date) -> [Notice] { Array(ahead(all, now: now).prefix(most)) }

    static func ahead(_ all: [Notice], now: Date) -> [Notice] {
        all.filter { $0.reminder.at > now }.sorted { ($0.reminder.at, $0.id) < ($1.reminder.at, $1.id) }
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
        content.categoryIdentifier = category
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
        category = request.content.categoryIdentifier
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
            // All that the app will ever show: what is asked for later is not asked of the person.
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { @Sendable _, _ in done.resume() }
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

    /// What the server needs to know, so that no to-do comes twice: Core's `docs/api.md`, `asOf` and `until`.
    struct Reminds: Equatable {
        var asOf: String
        var until: Date?
    }

    /// From when on the server reminds of the account's to-dos. Nil: the phone does, of all it has room for.
    var limit: () -> Date? = { nil }
    /// Of the account's sign-in: another one with each.
    var turn: () -> Int = { 0 }
    /// A list is another one, or time has passed: the server is to know of which the phone reminds.
    var changed: () -> Void = {}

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
    func set(_ list: [Reminder], of place: PlaceKind, asOf: String? = nil, asks: Bool) async throws -> Standing {
        let mine = turn()
        return try await next {
            // Handed over by whoever was signed in then, and not the list of who is there now.
            if place == .account, self.turn() != mine { return await self.notices.standing() }
            // First, as the question may stand for long.
            try self.save(Kept(asOf: asOf, items: list), of: place)
            if asks, await self.notices.standing() == .unasked { await self.notices.ask() }
            await self.apply()
            // Both places take from the same room.
            self.changed()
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
        try? await next {
            if self.hasLists { await self.apply() }
            self.changed()
        }
    }

    /// `limit` is another one.
    func leaves() async {
        try? await next { if self.hasLists { await self.apply() } }
    }

    /// The account's sign-in is of another device now, and it is not known yet whether of another person than `person`. Until
    /// it is, nothing of the list is said, to the system or to the server.
    func hold(_ person: String) {
        guard var account = read(.account), account.held == nil, !account.items.isEmpty || account.asOf != nil else { return }
        account.held = person
        try? save(account, of: .account)
        another()
    }

    /// Who has signed in: the list that is held is theirs and stays, or goes.
    func identified(_ user: String) {
        guard var account = read(.account), let held = account.held else { return }
        account.held = nil
        if held == user { try? save(account, of: .account) } else { try? FileManager.default.removeItem(at: file(.account)) }
        another()
    }

    private func another() {
        Task {
            try? await next {
                await self.apply()
                self.changed()
            }
        }
    }

    /// Of the account's list. Nil: it says of no time, or there is none. `until`: that of the first of it that the phone has no
    /// room for, or, where it is as long as a page sends at most and there may be more, that of its last.
    func reminds() -> Reminds? {
        guard let account = read(.account), account.held == nil, let asOf = account.asOf else { return nil }
        let without = Notice.ahead(Notice.all([.local: list(.local), .account: account.items]), now: now()).dropFirst(Notice.most).first { $0.place == .account }
        let last = account.items.count < 100 ? nil : account.items.map(\.at).max()
        return Reminds(asOf: asOf, until: [without?.reminder.at, last].compactMap { $0 }.min())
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
        // A list that cannot be read now is not an empty one: what the system has stays.
        guard let local = read(.local), let account = read(.account) else { return }
        let all = Notice.all([.local: local.items, .account: account.held == nil ? account.items : []]), until = limit()
        // Those from `until` on are the server's to say. The room they leave is for the local place's.
        let wanted = Notice.toCome(all.filter { $0.place != .account || $0.reminder.at < until ?? .distantFuture }, now: now())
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

    /// Nothing where it cannot be read.
    func list(_ place: PlaceKind) -> [Reminder] { read(place)?.items ?? [] }

    /// False before the first unlock, where there is a list.
    var isReadable: Bool { read(.local) != nil && read(.account) != nil }

    /// The list and its time in one file, so that neither is ever of another than the other.
    private struct Kept: Codable {
        var asOf: String?
        var items: [Reminder]
        /// Who it was of, while it is not known whose it is now.
        var held: String?
    }

    /// Nil: there is one, and it cannot be read now. One that is not whole is as none: the page sends it again.
    private func read(_ place: PlaceKind) -> Kept? {
        do {
            let data = try Data(contentsOf: file(place))
            // The version before kept the list alone.
            return (try? JSONDecoder().decode(Kept.self, from: data)) ?? Kept(items: (try? JSONDecoder().decode([Reminder].self, from: data)) ?? [])
        } catch CocoaError.fileReadNoSuchFile {
            return Kept(items: [])
        } catch {
            return nil
        }
    }

    private func save(_ kept: Kept, of place: PlaceKind) throws {
        // As the engine's folder: in no backup, and readable from the first unlock on.
        let folder = try EngineFolder.prepare(folder)
        try JSONEncoder().encode(kept).write(to: folder.appending(path: file(place).lastPathComponent), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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

/// Hears of a notice that was tapped, and has them shown with the app in front too, a pushed one only where the account's page
/// is not up. It has to be there before the app has
/// started, or the tap that started it is lost. The system calls it on any thread.
final class NoticeTaps: NSObject, UNUserNotificationCenterDelegate {
    private let opened: @MainActor @Sendable (PlaceKind, String) -> Void
    /// A push has come with the app in front. True: the page was told, and nothing is shown.
    private let isTold: @MainActor @Sendable () -> Bool

    init(isTold: @escaping @MainActor @Sendable () -> Bool = { false }, opened: @escaping @MainActor @Sendable (PlaceKind, String) -> Void) {
        self.isTold = isTold
        self.opened = opened
        super.init()
    }

    /// Apple's part of a message is there in a pushed one alone.
    static func isPushed(_ request: UNNotificationRequest) -> Bool { request.content.userInfo["aps"] != nil }

    /// Where a tap on it leads. Nil: it is none of ours.
    static func target(_ request: UNNotificationRequest) -> (PlaceKind, String)? {
        if isPushed(request) { return (.account, Pushed.path(Pushed(request.content.userInfo).id)) }
        return Notice(request).map { ($0.place, $0.reminder.path) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let shown: UNNotificationPresentationOptions = [.banner, .list, .sound]
        guard Self.isPushed(notification.request) else { return completionHandler(shown) }
        nonisolated(unsafe) let done = completionHandler
        let isTold = isTold
        Task { @MainActor in done(isTold() ? [] : shown) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let (place, path) = Self.target(response.notification.request) {
            let opened = opened
            Task { @MainActor in opened(place, path) }
        }
        completionHandler()
    }
}

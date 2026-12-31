import Foundation
import Testing
import UserNotifications
import WebKit
@testable import PetalBook

/// The system's notices, in memory.
actor FakeNotices: Notices {
    var state = Reminders.Standing.on
    /// What the person will answer.
    var answer = Reminders.Standing.on
    var asked = 0, added = 0
    var waiting: [String: Notice] = [:]
    var seen: [String] = []

    func begin(_ standing: Reminders.Standing, answer: Reminders.Standing = .on) { (self.state, self.answer) = (standing, answer) }
    /// The system showed one.
    func show(_ id: String) {
        waiting[id] = nil
        seen.append(id)
    }

    func standing() async -> Reminders.Standing { state }
    /// The question stands until `answerQuestion`.
    private var isHeld = false
    func holdQuestion() { isHeld = true }
    func answerQuestion() { isHeld = false }

    func ask() async {
        asked += 1
        // Whoever comes meanwhile waits.
        try? await Task.sleep(for: .milliseconds(50))
        while isHeld { try? await Task.sleep(for: .milliseconds(10)) }
        state = answer
    }
    func pending() async -> [String: Notice] { waiting }
    func shown() async -> [String] { seen }
    func add(_ notice: Notice) async {
        added += 1
        waiting[notice.id] = notice
    }
    func removePending(_ ids: [String]) async { for id in ids { waiting[id] = nil } }
    func removeShown(_ ids: [String]) async { seen.removeAll { ids.contains($0) } }
}

@MainActor struct RemindersTests {
    /// 3. Before the first unlock a list is there and cannot be read.
    @Test func aListThatCannotBeReadNowTakesNothingAway() async throws {
        let folder = URL.temporaryDirectory.appending(path: "r-\(UUID().uuidString)", directoryHint: .isDirectory), notices = FakeNotices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices)
        _ = try await reminders.set([Reminder(id: "a", at: .now + 3600, title: "A", body: "", path: "/todos")], of: .account, asks: false)
        let path = folder.appending(path: "account.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        await reminders.refresh()
        #expect(await notices.waiting.count == 1)
    }

    /// The soonest have the room, whichever place they are of, also while a new time of the server's is not agreed.
    @Test func aLocalOneSoonerThanSixtyOfTheAccountsIsScheduled() async throws {
        let folder = URL.temporaryDirectory.appending(path: "r-\(UUID().uuidString)", directoryHint: .isDirectory), notices = FakeNotices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices), start = Date.now
        reminders.limit = { start + 100_000 }
        let account = (0..<60).map { Reminder(id: "a\($0)", at: start + 3600 + Double($0) * 60, title: "a\($0)", body: "", path: "/todos") }
        _ = try await reminders.set(account, of: .account, asks: false)
        _ = try await reminders.set([Reminder(id: "l", at: start + 600, title: "l", body: "", path: "/todos")], of: .local, asks: false)
        let waiting = await notices.waiting.values
        #expect(waiting.filter { $0.place == .local }.count == 1)
        #expect(waiting.filter { $0.place == .account }.count == 59)
    }

    /// A list that was handed over before somebody else signed in, and waits for its turn.
    @Test func aListThatWaitedWhileAnotherSignedInIsDropped() async throws {
        let folder = URL.temporaryDirectory.appending(path: "r-\(UUID().uuidString)", directoryHint: .isDirectory), notices = FakeNotices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices)
        var turn = 1, taken = 0
        reminders.turn = { taken += 1; return turn }
        func item(_ id: String) -> Reminder { Reminder(id: id, at: .now + 3600, title: id, body: "", path: "/todos") }
        await notices.begin(.unasked)
        await notices.holdQuestion()
        // The question of this one stands, and the next waits for it.
        let first = Task { try await reminders.set([item("a")], of: .account, asOf: "2027-01-15T08:00:00Z", asks: true) }
        try await eventually("the question stands") { await notices.asked == 1 }
        let before = taken
        let second = Task { try await reminders.set([item("b")], of: .account, asOf: "2027-01-15T08:00:00Z", asks: false) }
        try await eventually("the second list waits for its turn") { taken > before }
        turn = 2
        reminders.hold("u1")
        await notices.answerQuestion()
        _ = try await (first.value, second.value)
        #expect(reminders.list(.account).map(\.id) == ["a"])
        #expect(reminders.reminds() == nil)
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func one(_ id: String, _ after: TimeInterval, _ title: String = "Water the plants", _ path: String = "/todos") -> Reminder {
        Reminder(id: id, at: start.addingTimeInterval(after), title: title, body: "Home", path: path)
    }

    // MARK: What a page hands over

    private let good: [String: Any] = ["id": "aZ09_-", "at": "2027-01-15T16:00:00+08:00", "title": "浇花", "body": "", "path": "/s/a/p/b"]
    private func with(_ name: String, _ value: Any?) -> [[String: Any]] {
        var item = good
        item[name] = value
        return [item]
    }

    @Test func aListIsRead() throws {
        #expect(Reminder.read([[String: Any]]()) == [])
        let read = try #require(Reminder.read([good])?.first)
        #expect(read == Reminder(id: "aZ09_-", at: start, title: "浇花", body: "", path: "/s/a/p/b"))
        #expect(Reminder.read(with("at", "2027-01-15T08:00:00.000Z"))?.first?.at == start)
        #expect(Reminder.read(with("title", String(repeating: "花", count: 200))) != nil)
        #expect(Reminder.read(with("body", String(repeating: "花", count: 200))) != nil)
        #expect(Reminder.read((0..<100).map { with("id", "t\($0)")[0] })?.count == 100)
    }

    @Test func anythingElseIsRefusedWhole() {
        let long = String(repeating: "x", count: 201)
        let wrong: [(String, Any?)] = [
            ("id", nil), ("id", ""), ("id", "a.b"), ("id", "ä"), ("id", String(repeating: "a", count: 65)), ("id", 1),
            ("at", nil), ("at", "2027-01-15"), ("at", "2027-01-15T08:00:00"), ("at", 1_800_000_000),
            ("title", nil), ("title", ""), ("title", long), ("body", nil), ("body", long),
            ("path", nil), ("path", "todos"), ("path", "//elsewhere.example"), ("path", "/api/me"), ("path", "/s/" + String(repeating: "x", count: 500)),
        ]
        for (name, value) in wrong { #expect(Reminder.read([with("id", "other")[0]] + with(name, value)) == nil, "\(name) \(value ?? "missing")") }
        #expect(Reminder.read(nil) == nil)
        #expect(Reminder.read(["id": "a"]) == nil)
        // Each once, and at most a hundred.
        #expect(Reminder.read([good, good]) == nil)
        #expect(Reminder.read((0..<101).map { with("id", "t\($0)")[0] }) == nil)
    }

    // MARK: What the system is given

    @Test func theSoonestOfBothPlacesAreGiven() {
        let local = (0..<50).map { one("l\($0)", Double($0) * 120 + 60, "local \($0)") }, account = (0..<50).map { one("a\($0)", Double($0) * 120 + 120, "account \($0)") }
        let given = Notice.toCome(Notice.all([.local: local.reversed(), .account: account]), now: start)
        #expect(given.count == 60)
        #expect(given.map(\.reminder.at) == given.map(\.reminder.at).sorted())
        #expect(given.filter { $0.place == .local }.count == 30)
        // Nothing of what has passed, nor of this moment.
        #expect(Notice.toCome(Notice.all([.local: [one("a", -60), one("b", 0), one("c", 1)]]), now: start).map(\.reminder.id) == ["c"])
    }

    @Test func theSameInBothPlacesIsOneNotice() {
        let all = Notice.all([.local: [one("a", 60), one("b", 60, "Other"), one("c", 180)], .account: [one("x", 65)]])
        #expect(all.map(\.reminder.id) == ["x", "b", "c"])
        // Two of one place are two.
        #expect(Notice.all([.local: [one("a", 60), one("b", 60)]]).count == 2)
    }

    @Test func aRequestKeepsTheInstantAndAllThatATapNeeds() throws {
        let notice = Notice(place: .account, reminder: one("a", 0, "Water", "/s/a/p/b")), request = notice.request
        #expect(Notice(request) == notice)
        #expect(request.content.title == "Water" && request.content.body == "Home")
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(!trigger.repeats)
        let parts = trigger.dateComponents
        #expect(parts.timeZone?.secondsFromGMT() == 0)
        #expect([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second] == [2027, 1, 15, 8, 0, 0])
        // Somebody else's.
        #expect(Notice(UNNotificationRequest(identifier: "x", content: UNNotificationContent(), trigger: nil)) == nil)
    }

    // MARK: The lists

    private func place() -> URL { URL.temporaryDirectory.appending(path: "reminders-\(UUID().uuidString)", directoryHint: .isDirectory) }

    @Test func aListTakesThePlaceOfTheOneBeforeInItsPlaceAlone() async throws {
        let folder = place(), notices = FakeNotices(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices, now: { start })
        _ = try await reminders.set([one("a", 60, "A"), one("b", 120, "B")], of: .local, asks: false)
        _ = try await reminders.set([one("x", 60, "X")], of: .account, asks: false)
        #expect(await notices.waiting.values.map(\.reminder.id).sorted() == ["a", "b", "x"])
        // What is as it was is not given again.
        let added = await notices.added
        _ = try await reminders.set([one("b", 120, "B"), one("c", 180, "C")], of: .local, asks: false)
        #expect(await notices.waiting.values.map(\.reminder.id).sorted() == ["b", "c", "x"])
        #expect(await notices.added == added + 1)
        // Another name, and another time.
        _ = try await reminders.set([one("b", 120, "B2"), one("c", 240, "C")], of: .local, asks: false)
        #expect(await notices.waiting.count == 3)
        #expect(await notices.waiting.values.contains { $0.reminder.title == "B2" })
        #expect(await notices.waiting.values.first { $0.reminder.id == "c" }?.reminder.at == start.addingTimeInterval(240))
        _ = try await reminders.set([], of: .local, asks: false)
        #expect(await notices.waiting.values.map(\.reminder.id) == ["x"])
        let kept = try URL(filePath: folder.path(percentEncoded: false)).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(kept.isExcludedFromBackup == true)
    }

    @Test func aSignOutTakesTheAccountsAlone() async throws {
        let folder = place(), notices = FakeNotices(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices, now: { start })
        _ = try await reminders.set([one("a", 60)], of: .local, asks: false)
        _ = try await reminders.set([one("x", 60)], of: .account, asks: false)
        #expect(await notices.waiting.values.map(\.reminder.id) == ["x"])
        reminders.clear(.account)
        // At once, also if the app ends now.
        #expect(reminders.list(.account) == [])
        // After what is under way.
        await reminders.refresh()
        // The one that stood for both is the local one's now.
        #expect(await notices.waiting.values.map(\.reminder.id) == ["a"])
    }

    @Test func aNoticeOfWhatIsNotInTheListAnyMoreGoes() async throws {
        let folder = place(), notices = FakeNotices(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        var time = start
        let reminders = Reminders(folder: folder, notices: notices, now: { time })
        let first = one("a", 60, "A"), second = one("b", 60, "B")
        _ = try await reminders.set([first, second], of: .local, asks: false)
        for one in [first, second] { await notices.show(Notice(place: .local, reminder: one).id) }
        time = start.addingTimeInterval(90)
        // Both are still open: neither goes, and neither comes twice.
        await reminders.refresh()
        #expect(await notices.seen.count == 2)
        #expect(await notices.waiting.isEmpty)
        _ = try await reminders.set([second], of: .local, asks: false)
        #expect(await notices.seen == [Notice(place: .local, reminder: second).id])
    }

    @Test func theQuestionComesOnlyWhenATimeWasSetAndOnlyOnce() async throws {
        let folder = place(), notices = FakeNotices()
        defer { try? FileManager.default.removeItem(at: folder) }
        await notices.begin(.unasked, answer: .off)
        let reminders = Reminders(folder: folder, notices: notices)
        #expect(try await reminders.set([one("a", 60)], of: .local, asks: false) == .unasked)
        await reminders.refresh()
        #expect(await notices.asked == 0)
        #expect(try await reminders.set([one("a", 60)], of: .local, asks: true) == .off)
        #expect(try await reminders.set([one("a", 60)], of: .local, asks: true) == .off)
        #expect(await notices.asked == 1)
        // A refusal takes nothing from the list.
        #expect(reminders.list(.local).count == 1)
    }

    @Test func callsAreTakenInTheirOrder() async throws {
        let folder = place(), notices = FakeNotices(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        await notices.begin(.unasked)
        let reminders = Reminders(folder: folder, notices: notices, now: { start })
        let first = Task { try await reminders.set([one("a", 60)], of: .local, asks: true) }
        try await eventually("the question stands") { await notices.asked > 0 }
        // While the question stands.
        #expect(try await reminders.set([one("b", 60)], of: .local, asks: false) == .on)
        #expect(try await first.value == .on)
        #expect(await notices.waiting.values.map(\.reminder.id) == ["b"])
        #expect(reminders.list(.local).map(\.id) == ["b"])
    }

    @Test func aListThatCannotBeKeptIsRefusedAndAStartWithoutOneDoesNothing() async throws {
        let folder = URL.temporaryDirectory.appending(path: "reminders-\(UUID().uuidString)", directoryHint: .notDirectory), notices = FakeNotices()
        try Data().write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices)
        await #expect(throws: (any Error).self) { _ = try await reminders.set([one("a", 60)], of: .local, asks: true) }
        await reminders.refresh()
        #expect(await notices.asked == 0)
        #expect(await notices.added == 0)
    }

    @Test func aTapThatStartsTheAppWaitsForThePage() {
        let tapped = TappedNotice()
        var led: [String] = []
        tapped.take(.local, "/a")
        tapped.take(.account, "/b")
        tapped.lead { led.append("\($0.rawValue) \($1)") }
        // The last one, and once.
        #expect(led == ["account /b"])
        tapped.lead { led.append("\($0.rawValue) \($1)") }
        tapped.take(.local, "/c")
        #expect(led == ["account /b", "local /c"])
    }

    // MARK: What is left to the server

    private func many(_ count: Int, _ name: String, from: Double = 60) -> [Reminder] {
        (0..<count).map { one("\(name)\($0)", from + Double($0) * 120, "\(name) \($0)") }
    }

    @Test func asOfIsKeptWithTheList() async throws {
        let folder = place(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: FakeNotices(), now: { start })
        _ = try await reminders.set([one("a", 60)], of: .account, asOf: "2027-01-15T08:00:00.123Z", asks: false)
        #expect(Reminders(folder: folder, notices: FakeNotices(), now: { start }).reminds() == .init(asOf: "2027-01-15T08:00:00.123Z", until: nil))
        _ = try await reminders.set([one("a", 60)], of: .account, asks: false)
        #expect(reminders.reminds() == nil)
        // A list as the version before kept it.
        try JSONEncoder().encode([one("a", 60)]).write(to: folder.appending(path: "account.json"))
        #expect(reminders.list(.account).map(\.id) == ["a"] && reminders.reminds() == nil)
        for wrong: Any in ["", "2027-01-15", "2027-01-15T08:00:00", 1, String(repeating: "1", count: 50)] { #expect(Reminder.asOf(wrong) == nil) }
        #expect(Reminder.asOf("2027-01-15T16:00:00+08:00") != nil)
    }

    @Test func untilIsThatOfTheFirstWithoutRoomOrOfTheLastOfAHundred() async throws {
        let folder = place(), start = self.start, asOf = "2027-01-15T08:00:00Z"
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: FakeNotices(), now: { start })
        _ = try await reminders.set(many(60, "a"), of: .account, asOf: asOf, asks: false)
        #expect(reminders.reminds()?.until == nil)
        // The local ones take room as well.
        _ = try await reminders.set([one("l", 90, "local")], of: .local, asks: false)
        #expect(reminders.reminds()?.until == start.addingTimeInterval(60 + 59 * 120))
        // One of this place alone without room says nothing of the account's.
        _ = try await reminders.set([one("l", 100_000, "local")], of: .local, asks: false)
        #expect(reminders.reminds()?.until == nil)
        _ = try await reminders.set([], of: .local, asks: false)
        _ = try await reminders.set(many(100, "a"), of: .account, asOf: asOf, asks: false)
        #expect(reminders.reminds()?.until == start.addingTimeInterval(60 + 60 * 120))
        // A hundred of which most have passed: all that are to come have room, and there may be more after the last.
        _ = try await reminders.set(many(100, "a", from: -95 * 120), of: .account, asOf: asOf, asks: false)
        #expect(reminders.reminds()?.until == start.addingTimeInterval(4 * 120))
    }

    @Test func nothingAtUntilOrLaterIsScheduledAndNothingBeforeIsLost() async throws {
        let folder = place(), notices = FakeNotices(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        let reminders = Reminders(folder: folder, notices: notices, now: { start })
        var limit: Date?, changes = 0
        reminders.limit = { limit }
        reminders.changed = { changes += 1 }
        _ = try await reminders.set([one("a", 60, "A"), one("b", 120, "B"), one("c", 180, "C")], of: .account, asks: false)
        _ = try await reminders.set([one("l", 600, "L")], of: .local, asks: false)
        #expect(await notices.waiting.count == 4 && changes == 2)
        limit = start.addingTimeInterval(120)
        await reminders.leaves()
        // The local place's are never pushed.
        #expect(await notices.waiting.values.map(\.reminder.id).sorted() == ["a", "l"])
        limit = nil
        await reminders.leaves()
        #expect(await notices.waiting.count == 4 && changes == 2)
        await reminders.refresh()
        #expect(changes == 3)
    }

    @Test func aScheduledOneHasTheCategoryAndAnOlderOneIsGivenAgain() async throws {
        let folder = place(), notices = FakeNotices(), start = self.start
        defer { try? FileManager.default.removeItem(at: folder) }
        let notice = Notice(place: .local, reminder: one("a", 60))
        #expect(notice.request.content.categoryIdentifier == "reminders")
        let old = notice.request.content.mutableCopy() as! UNMutableNotificationContent
        old.categoryIdentifier = ""
        let before = try #require(Notice(UNNotificationRequest(identifier: notice.id, content: old, trigger: notice.request.trigger)))
        #expect(before != notice)
        await notices.add(before)
        let reminders = Reminders(folder: folder, notices: notices, now: { start })
        _ = try await reminders.set([one("a", 60)], of: .local, asks: false)
        #expect(await notices.added == 2)
        #expect(await notices.waiting[notice.id] == notice)
    }

    // MARK: What WebKit is told

    @Test func aWebViewThatWasLeftIsToldNothingMore() async throws {
        let folder = place()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<!doctype html><title>x</title>".utf8).write(to: folder.appending(path: "index.html"))
        let scheme = AppScheme(server: URL(string: "http://127.0.0.1:1")!, files: folder, place: .local)
        var goesOn = false, asked = 0, returned = 0
        scheme.engine = {
            asked += 1
            // Not `eventually`, which gives up at once in a task that was cancelled: these are to be held.
            while !goesOn { try? await Task.sleep(for: .milliseconds(10)) }
            returned += 1
            return nil
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(scheme, forURLScheme: AppScheme.scheme)
        var web: WKWebView? = WKWebView(frame: .zero, configuration: configuration)
        web?.load(URLRequest(url: AppScheme.start))
        try await pageLoaded(try #require(web))
        let ask = "fetch('/device/api/a'); fetch('/device/api/b', { method: 'POST', body: 'x' }); return 0"
        _ = try await web?.callAsyncJavaScript(ask, contentWorld: .page)
        try await eventually("the engine is asked for both") { asked >= 2 }
        #expect(asked == 2 && scheme.waiting == 2)
        if let web { scheme.leave(web) }
        #expect(scheme.waiting == 0)
        // It may still ask, and is not answered.
        _ = try await web?.callAsyncJavaScript(ask, contentWorld: .page)
        // Time for them to arrive, which must change nothing.
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked == 2 && scheme.waiting == 0)
        web = nil
        // WebKit would end the app here if one of them were told.
        goesOn = true
        // Each goes on to its end once it has the engine's answer, with nothing to wait for.
        try await eventually("both have their answer") { returned == 2 }
        #expect(scheme.waiting == 0)
    }
}

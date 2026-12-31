import CryptoKit
import Foundation

/// What iOS reaches this device at. It answers `register` later, through the app's delegate.
@MainActor protocol PushAddresses {
    func register()
    func unregister()
}

/// A pushed notice in the system's list. `id`: nil for one without.
struct ShownPush: Sendable {
    let identifier: String
    let id: String?
    let at: Date
}

/// The system's part of the account's notices: `SystemPushNotices`, and memory in tests.
protocol PushNotices: Sendable {
    func standing() async -> Reminders.Standing
    /// The system's question. It returns once it is answered.
    func ask() async
    /// The pushed ones alone.
    func shown() async -> [ShownPush]
    func remove(_ ids: [String]) async
}

/// Asks in the name of whoever is signed in. Nil: there was no answer that is theirs.
@MainActor protocol PushServer {
    /// A token of the sign-in can be had now.
    func hasSession(turn: Int) async -> Bool
    /// `turn`: of the sign-in that the request is made of. Nothing is sent in the name of another one.
    func send(_ method: String, _ body: [String: String]?, turn: Int) async -> AppServer.Answer?
}

protocol PushKept: AnyObject {
    var state: Pushing.State { get set }
    /// False: there is one, and it cannot be read now. Nothing follows from that.
    var isReadable: Bool { get }
}

extension PushKept {
    var isReadable: Bool { true }
}

/// The server's notices to a closed app: Core's `docs/api.md`, "Push", and `docs/design/apps.md` §7.2. It has the address and
/// the keys of whoever is signed in, tells the server of them when something changed, and takes away what was read. With the
/// sign-in all of it goes, at once and without a network.
@MainActor final class Pushing {
    /// On the disk. `of`: the device whose keys and address these are. `isStale`: notices of somebody who has left may still be
    /// shown. `isSpent`: keys that could not be destroyed, never to be used again. `told`: a sum of what the server has confirmed,
    /// nothing while a request is out. `isThere`: the server may have a registration. `isAll`: it took one that said of no time
    /// of the list, and reminds of all. `until`: from when on it reminds, as it took it. `isRefused`: it has no key for Apple's
    /// service.
    struct State: Codable, Equatable {
        var of: String?
        var isStale = false
        var isSpent = false
        var told: String?
        var isThere = false
        var isAll = false
        var until: Date?
        var isRefused = false
    }

    enum Sitting: Equatable {
        /// `turn`: another one with each sign-in.
        case somebody(device: String, turn: Int)
        case nobody
        /// It cannot be said now, and nothing follows from that.
        case unknown
    }

    private let addresses: any PushAddresses
    private let notices: any PushNotices
    private let store: any PushKeeping
    private let kept: any PushKept
    private let server: any PushServer
    private let kind: String
    private let people: () -> Sitting
    /// What the phone reminds of itself. Nil: of nothing.
    private let reminds: () -> Reminders.Reminds?
    /// What it leaves to the server is another part now.
    private let leaves: () -> Void
    /// The account's page is in front, past the sign-in: the question may come.
    private let isPageUp: () -> Bool
    private let now: () -> Date

    /// Another one once somebody has left: what was under way for them is not kept.
    private var round = 0
    private var turn: Int?
    /// The server has answered since the app was started.
    private var isAnswered = false
    /// iOS was asked for the address since the start, or since the last sign-out. It is kept here alone.
    private var isAsked = false
    private var address: String?
    /// The build may not have any: it is not signed for them.
    private var isImpossible = false
    /// The keys could not be written.
    private var isUnkept = false
    /// One after the other.
    private var last: Task<Void, Never>?

    init(addresses: any PushAddresses, notices: any PushNotices, store: any PushKeeping, kept: any PushKept, server: any PushServer, kind: String,
         people: @escaping () -> Sitting, reminds: @escaping () -> Reminders.Reminds?, leaves: @escaping () -> Void, isPageUp: @escaping () -> Bool,
         now: @escaping () -> Date = { .now }) {
        self.addresses = addresses
        self.notices = notices
        self.store = store
        self.kept = kept
        self.server = server
        self.kind = kind
        self.people = people
        self.reminds = reminds
        self.leaves = leaves
        self.isPageUp = isPageUp
        self.now = now
    }

    /// What the phone need not remind of from then on, as the server does.
    var until: Date? { kept.state.isAll ? .distantPast : kept.state.until }

    /// `push.state`.
    func state() async -> String {
        kept.state.isRefused || isImpossible || isUnkept ? "unavailable" : await notices.standing().rawValue
    }

    /// Somebody may have come or gone, a network be there, notices be allowed, or the list of reminders be another one.
    func look() async {
        await next { await self.lookNow() }
    }

    /// `push.enable`: asks where the system's question was never answered, and registers.
    func enable() async -> String {
        await next {
            if await self.notices.standing() == .unasked { await self.notices.ask() }
            // It may have a key by now.
            if self.kept.state.isRefused { self.isAnswered = false }
            await self.lookNow()
        }
        return await state()
    }

    /// iOS says the address.
    func registered(_ token: Data) {
        // One that comes after a sign-out is nobody's.
        guard isAsked else { return }
        let new = token.map { String(format: "%02x", $0) }.joined()
        guard new != address else { return }
        address = new
        Task { await look() }
    }

    /// `isForGood`: the build is not signed for notices. Else it is asked again.
    func failed(isForGood: Bool) {
        isAsked = false
        if isForGood { isImpossible = true }
    }

    /// Whoever was signed in has left. From the moment this returns nothing can be opened for them.
    func clear() {
        round += 1
        turn = nil
        isAnswered = false
        isAsked = false
        address = nil
        isUnkept = false
        // First, as the app may be ended.
        let isGone = store.destroy()
        let before = until
        kept.state = State(isStale: true, isSpent: !isGone)
        addresses.unregister()
        if before != nil { leaves() }
        Task { await sweep() }
    }

    /// `notices.keep`. One that came a moment ago the page may not have read of yet.
    func keep(_ unread: Set<String>) async {
        let before = now().addingTimeInterval(-60)
        await remove { $0.at < before && ($0.id.map { !unread.contains($0) } ?? unread.isEmpty) }
    }

    /// Read on another device.
    func came(_ read: Set<String>) async {
        await Self.takeAway(read, from: notices)
    }

    /// Needs nothing of the sign-in, so also a start that has no `Pushing` yet does it.
    static func takeAway(_ read: Set<String>, from notices: any PushNotices) async {
        await remove(from: notices) { $0.id.map(read.contains) ?? false }
    }

    private func remove(_ which: (ShownPush) -> Bool) async { await Self.remove(from: notices, which) }

    private static func remove(from notices: any PushNotices, _ which: (ShownPush) -> Bool) async {
        let gone = await notices.shown().filter(which).map(\.identifier)
        if !gone.isEmpty { await notices.remove(gone) }
    }

    private func sweep() async {
        await remove { _ in true }
        kept.state.isStale = false
    }

    private func next(_ work: @escaping @MainActor () async -> Void) async {
        let before = last
        let task = Task {
            await before?.value
            await work()
        }
        last = task
        await task.value
    }

    private func lookNow() async {
        guard kept.isReadable else { return }
        // The app may have been ended in the middle of a sign-out.
        if kept.state.isStale { await sweep() }
        if kept.state.isSpent, store.destroy() { kept.state.isSpent = false }
        let device: String, sitting: Int
        switch people() {
        case .unknown:
            return
        case .nobody:
            // The keychain outlives an app that is deleted, the state does not.
            if kept.state.of != nil || store.read() != nil { clear() }
            return
        case .somebody(let now, let turn):
            // Also the same person anew: the server has forgotten the address with the sign-in before.
            if kept.state.of.map({ $0 != now }) ?? false || self.turn.map({ $0 != turn }) ?? false { clear() }
            self.turn = turn
            (device, sitting) = (now, turn)
        }
        let of = round, reminds = reminds(), until = reminds?.until
        /// Asked after every wait: somebody else may have signed in over the sign-in, with no sign-out.
        func isStill() -> Bool { of == round && people() == .somebody(device: device, turn: sitting) }
        // The server may take it and its answer be lost, or never hear of it: until that is known the phone reminds of whatever
        // either of the two may take for the other's.
        guard change(of, { state in state.until = state.until.flatMap { old in until.map { max(old, $0) } } }) else { return }
        var standing = await notices.standing()
        guard isStill() else { return }
        if standing == .unasked, !kept.state.isRefused, isPageUp() {
            // The page works by its cookie, and may be the sign-in's: the question comes where a token can be had.
            let isThere = await server.hasSession(turn: sitting)
            guard isStill() else { return }
            if isThere, isPageUp() {
                await notices.ask()
                standing = await notices.standing()
                guard isStill() else { return }
            }
        }
        if standing == .off { return await silence(of, turn: sitting, isStill: isStill) }
        guard standing == .on, !(kept.state.isRefused && isAnswered), let keys = keys(of: device) else { return }
        if !isAsked {
            isAsked = true
            addresses.register()
        }
        guard let address else { return }
        var body = ["kind": kind, "address": address, "key": PushKeys.text(keys.publicKey), "auth": PushKeys.text(keys.auth)]
        body["asOf"] = reminds?.asOf
        body["until"] = until.map(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format)
        let sum = SHA256.hash(data: Data(body.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n").utf8))
        let told = PushKeys.text(Data(sum))
        if isAnswered, told == kept.state.told, until == kept.state.until { return }
        // From here until the answer it is not known what the server has.
        guard change(of, { state in
            (state.told, state.isThere) = (nil, true)
            if reminds != nil { state.isAll = false }
        }) else { return }
        guard let answer = await server.send("PUT", body, turn: sitting), isStill() else { return }
        switch (answer.status, answer.error) {
        case (204, _):
            guard change(of, { state in (state.told, state.isAll, state.until, state.isRefused) = (told, reminds == nil, until, false) }) else { return }
        case (409, "provider_not_configured"):
            guard change(of, { state in state = State(of: state.of, isRefused: true) }) else { return }
        default:
            return
        }
        isAnswered = true
    }

    /// Notices are turned off in the system.
    private func silence(_ of: Int, turn: Int, isStill: () -> Bool) async {
        // Before the request: it may arrive and its answer be lost, and the server then reminds of nothing.
        guard kept.state.isThere, change(of, { state in (state.told, state.until, state.isAll) = (nil, nil, false) }),
              await server.send("DELETE", nil, turn: turn)?.status == 204, isStill() else { return }
        _ = change(of) { state in state.isThere = false }
    }

    /// False: somebody has left meanwhile.
    private func change(_ of: Int, _ change: (inout State) -> Void) -> Bool {
        guard of == round else { return false }
        let before = kept.state, limit = until
        var after = before
        change(&after)
        if after != before { kept.state = after }
        if limit != until { leaves() }
        return true
    }

    /// Made at the first use of a sign-in. Nil: they cannot be kept.
    private func keys(of device: String) -> PushKeys? {
        if !kept.state.isSpent, kept.state.of == device, let keys = store.read() {
            isUnkept = false
            return keys
        }
        let keys = PushKeys.make()
        isUnkept = (try? store.write(keys)) == nil
        guard !isUnkept else { return nil }
        // What the server was told is of other keys.
        (kept.state.of, kept.state.told, kept.state.isSpent) = (device, nil, false)
        return keys
    }
}

/// The state, beside the lists of the reminders and in no backup as they are.
final class PushFile: PushKept {
    static let standard = URL.applicationSupportDirectory.appending(path: "Push", directoryHint: .isDirectory)
    private let folder: URL
    /// Nil: not read yet, as before the first unlock, when the system does not let it be.
    private var held: Pushing.State?

    init(folder: URL = PushFile.standard) { self.folder = folder }

    var isReadable: Bool {
        if held == nil { held = read() }
        return held != nil
    }

    private func read() -> Pushing.State? {
        do {
            let data = try Data(contentsOf: folder.appending(path: "state.json"))
            // One that is not whole says nothing, now or later.
            return (try? JSONDecoder().decode(Pushing.State.self, from: data)) ?? .init()
        } catch CocoaError.fileReadNoSuchFile {
            return .init()
        } catch {
            return nil
        }
    }

    var state: Pushing.State {
        get { isReadable ? held ?? .init() : .init() }
        set {
            held = newValue
            guard let folder = try? EngineFolder.prepare(folder), let data = try? JSONEncoder().encode(newValue) else { return }
            try? data.write(to: folder.appending(path: "state.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

/// `/api/app/push`, with the access token of the device.
@MainActor struct AccountPushServer: PushServer {
    let server: AppServer
    let account: Account

    func hasSession(turn: Int) async -> Bool {
        guard account.turn == turn, (try? await account.token()) != nil else { return false }
        return account.turn == turn
    }

    func send(_ method: String, _ body: [String: String]?, turn: Int) async -> AppServer.Answer? {
        var refused: String?
        for _ in 0..<2 {
            guard account.turn == turn else { return nil }
            guard let token = try? await account.token(after: refused), account.turn == turn,
                  let answer = try? await server.request(method, "/api/app/push", json: body, headers: ["Authorization": "Bearer \(token)"]),
                  account.turn == turn else { return nil }
            guard answer.status == 401, answer.error?.hasPrefix("token_") == true else { return answer }
            refused = token
        }
        return nil
    }
}

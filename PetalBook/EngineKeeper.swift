import Foundation
import OSLog
import UIKit

/// Has the engine of whoever is signed in: one at a time, from the start of the app on, without waiting for a network. It is
/// told of every sign-in, and of the end of one.
@MainActor final class EngineKeeper {
    enum Refusal: Error { case unsent, canceled, failed, diskFull, newer }

    /// What a sign-out does with changes that the server does not have.
    enum Changes: String {
        case send, export, discard
        /// All of it stays on the device, and the engine is not asked: the way out where a newer version of the app made it.
        case leave
        /// From a person who was told that nothing can be shown, and only for that one call: never noted.
        case everything

        /// The person has said "delete".
        var isGivenUp: Bool { self == .discard || self == .everything }
    }

    /// What is kept of whoever is signed in was saved by a newer version of the app.
    let newer = NewerData()
    /// Whose that is. It is not opened again while the app runs: only an update of the app could.
    private var newerPerson: String?
    /// Whether this build keeps spaces: `ENGINE_WRITES` in `Config`.
    nonisolated static let isOn = Bundle.main.object(forInfoDictionaryKey: "PBEngineWrites") as? String == "YES"

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "engine")

    private let account: Account
    private let origin: String
    private let folder: URL
    /// Where files wait until the person has said where they are to go.
    private let out: URL
    /// Where what the engine wrote as it deleted an account waits until it was saved. It is nowhere else, so it outlives
    /// the app.
    private let left: URL
    /// The ids of who chose to delete what is here, were signed out, and whose data could not be deleted yet.
    private let givenUp: URL
    /// The ids of who signed out and left all of it here (`leave`). No sign-in of somebody else deletes it.
    private let stays: URL
    private var offering: Task<Void, Never>?
    /// Whether the engine is still at something that the page had it write.
    var isWriting: () -> Bool = { false }
    var token: @MainActor (_ person: String, _ fresh: Bool) async -> Engine.Token = { _, _ in .none }
    var saver: (any FolderSaver)?
    /// How a folder is made for what a sign-out or an export writes. A test has it fail.
    var prepare: (URL) throws -> URL = { try EngineFolder.prepare($0) }
    /// How an account is deleted with and without its open engine. A test has them fail.
    var signOutEngine: (Engine, Engine.Leaving, URL?) async throws -> Void = { try await $0.signOut($1, to: $2) }
    var forgetAccount: (Engine.Account, URL, Engine.Leaving) async throws -> Void = { try await Engine.forget($0, in: $1, $2) }
    /// To the page: `copies.changed`.
    var changed: (_ space: String, _ state: String) -> Void = { _, _ in }

    private var engine: Engine?
    private var life: EngineLife?
    /// Whose the engine is, and the account's turn it knows of.
    private var person: String?
    private var turn = 0
    /// It was told that the sign-in is over.
    private var isEnded = false
    /// One after the other.
    private var last: Task<Void, Never>?
    /// The folder under `EngineLeft` that a sign-out is writing into: what is offered from there, or cleared away as empty,
    /// is never it.
    private var filling: String?
    /// A sign-out is under way: nothing is written any more, as it might be in no file.
    private(set) var isLeaving = false
    private var told: [Engine.State.Space]?
    private var isToTell = false

    init(account: Account, origin: String, folder: URL = EngineFolder.standard, out: URL = .applicationSupportDirectory.appending(path: "EngineOut"),
         left: URL = .applicationSupportDirectory.appending(path: "EngineLeft"),
         givenUp: URL = .applicationSupportDirectory.appending(path: "EngineGivenUp.json")) {
        self.account = account
        self.origin = origin
        self.folder = folder
        self.out = out
        self.left = left
        self.givenUp = givenUp
        stays = givenUp.deletingLastPathComponent().appending(path: "EngineStays.json")
        try? FileManager.default.removeItem(at: out)
        // What a sign-out writes is in no backup, as the engine's folder is: said at every start.
        for place in [out, left] { _ = try? prepare(place) }
        // The app ended before the person had said where it goes.
        if !Self.waiting(in: left, but: nil).isEmpty { offerLeft() }
        EngineNetwork.shared.whenChanged { [weak self] isMetered, isBack in
            Task { @MainActor in
                guard let engine = self?.engine else { return }
                engine.metered(isMetered)
                if isBack { engine.event(.networkBack) }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    // MARK: Whose it is

    /// Whoever is signed in may be another one now, or the same once more.
    func follow() {
        let before = last
        last = Task {
            await before?.value
            await followOnce()
        }
    }

    private func settled() async {
        while let now = last {
            await now.value
            if last == now { return }
        }
    }

    private func followOnce() async {
        guard !isLeaving, let device = try? account.kept.device() else { return }
        // Of a sign-in whose person the server has not said yet nothing is concluded.
        if device.user == nil, device.refresh != nil { return }
        let wanted = device.refresh != nil || device.ended != nil ? device.user : nil
        // Of who signed out and left it here nothing is said, also where the server had ended their sign-in.
        let isLeft = device.refresh == nil && wanted.map { ids(in: stays).contains($0) } == true
        newer.isSo = wanted != nil && wanted == newerPerson && !isLeft
        if let engine, let person, person == wanted {
            guard account.turn != turn || isEnded && device.refresh != nil else { return }
            (turn, isEnded) = (account.turn, false)
            return engine.event(.signedInAgain)
        }
        if let engine {
            // Somebody else: what the server has goes. What it does not have stays until that person is here again.
            let isAnother = wanted != nil
            gone()
            do {
                if isAnother { try await engine.signOut() } else { try await engine.close() }
            } catch {
                Self.report("the engine of the person before", error)
                try? await engine.close()
            }
        }
        await forgetGivenUp()
        // What was noted of them is of the sign-in that they left. It says nothing of this one, whether or not the engine opens.
        if let wanted, device.refresh != nil { note(false, wanted, in: stays) }
        // Signed out, also where the server had ended the sign-in before: what they left is not opened to hear of that.
        guard let wanted, wanted != newerPerson, !isLeft else { return }
        do {
            let folder = try EngineFolder.prepare(folder)
            if let other = device.leftover, other != wanted, !ids(in: stays).contains(other) { try? await forgetAccount(.init(origin: origin, person: other, name: ""), folder, .notAsked) }
            let new = try await Engine.open(
                .init(origin: origin, person: wanted, name: device.userName ?? ""), in: folder, device: device.name, writes: Self.isOn, metered: EngineNetwork.shared.isMetered,
                token: { [weak self] fresh in await self?.answer(wanted, fresh) ?? .none },
                changed: { [weak self] in Task { @MainActor in self?.tell() } })
            (engine, person, turn, isEnded, told) = (new, wanted, account.turn, false, nil)
            life = EngineLife(new)
            // They are back, and what they write from now on was not given up.
            keep(givenUp: false, wanted)
            // It may have changed while the engine opened.
            new.metered(EngineNetwork.shared.isMetered)
            tell()
        } catch {
            if (error as? Engine.Failure)?.code == .newer { (newerPerson, newer.isSo) = (wanted, true) }
            Self.report("the engine does not open", error)
        }
    }

    private func gone() { (engine, life, person, told) = (nil, nil, nil, nil) }

    private func answer(_ person: String, _ fresh: Bool) async -> Engine.Token {
        let answer = await token(person, fresh)
        if case .ended = answer, person == self.person { isEnded = true }
        return answer
    }

    /// The code alone: what an error says may name files.
    private static func report(_ what: StaticString, _ error: any Error) {
        log.error("\(String(describing: what), privacy: .public): \((error as? Engine.Failure)?.code.rawValue ?? "another error", privacy: .public)")
    }

    /// The engine of the person whose the page is.
    func ready() async -> Engine? {
        await settled()
        return person == account.user ? engine : nil
    }

    // MARK: What is said of the copies

    private func tell() {
        guard !isToTell else { return }
        isToTell = true
        Task {
            // Several changes at once are one.
            try? await Task.sleep(for: .milliseconds(50))
            isToTell = false
            guard let engine, let now = engine.state?.spaces, now != told else { return }
            let before = told ?? []
            told = now
            let news = now.filter { space in !before.contains(space) }.map { ($0.space, $0.state) }
                + before.filter { old in !now.contains { $0.id == old.id } }.map { ($0.space, "removed") }
            // Also when there is none: the page asks for the list again.
            for (space, state) in news.isEmpty ? [("", "")] : news { changed(space, state) }
        }
    }

    // MARK: What the page asks for

    /// `copies.set`.
    func set(_ space: String, keep: Bool, sure: Bool) async throws {
        guard !isLeaving, let engine = await ready() else { throw Refusal.failed }
        do {
            if keep {
                _ = try await engine.keep(space)
            } else if let id = engine.state?.spaces.first(where: { $0.space == space })?.id {
                try await engine.drop(id, sure: sure)
            }
        } catch let failure as Engine.Failure where failure.code == .unsent {
            throw Refusal.unsent
        } catch let failure as Engine.Failure where failure.code == .diskFull {
            throw Refusal.diskFull
        } catch let failure as Engine.Failure where failure.code == .noCopy && !keep {
        } catch {
            Self.report("a copy was not set", error)
            throw Refusal.failed
        }
        tell()
    }

    /// `copies.export`.
    func export(_ space: String) async throws {
        guard !isLeaving, let engine = await ready(), let copy = engine.state?.spaces.first(where: { $0.space == space }) else { throw Refusal.failed }
        let place: URL
        do { place = try newFolder(in: out) } catch {
            Self.report("a copy was not exported", error)
            throw Refusal.failed
        }
        defer { try? FileManager.default.removeItem(at: place) }
        do { try await write([copy], of: engine, to: place) } catch {
            Self.report("a copy was not exported", error)
            throw Refusal.failed
        }
        try await save(place)
    }

    /// The one way a folder is made for what a sign-out or an export writes, under `EngineOut` or `EngineLeft`: both are
    /// in no backup and protected before anything is in them, whether or not that could be done at the start. Else it
    /// throws, and nothing is written.
    private func newFolder(in place: URL) throws -> URL {
        _ = try prepare(place)
        let new = place.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do { return try prepare(new) } catch {
            // It may be there without its marks.
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    /// One folder for each space, with a name that can be read, in a folder of `newFolder`.
    private func write(_ copies: [Engine.State.Space], of engine: Engine, to place: URL) async throws {
        var names: Set<String> = []
        let stamp = Self.stamp(.now)
        for copy in copies {
            let plain = "\(Self.name(copy.name)) \(stamp)"
            var name = plain, n = 2
            while !names.insert(name.lowercased()).inserted { (name, n) = ("\(plain) \(n)", n + 1) }
            let to = place.appending(path: name, directoryHint: .isDirectory)
            do { try await engine.export(copy.id, to: to) } catch let failure as Engine.Failure where failure.code == .noCopy { continue }
            if Saved.files(in: to).isEmpty { try? FileManager.default.removeItem(at: to) }
        }
    }

    static func name(_ space: String) -> String {
        let plain = space.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return plain.isEmpty ? "PetalBook" : String(plain.prefix(60))
    }

    /// In the name of every folder that is offered: one saved where another one is would take its place, and that one may
    /// be all there is of what an earlier sign-out left.
    static func stamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format.string(from: date)
    }

    private func save(_ place: URL) async throws {
        let folders = try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)
        guard !folders.isEmpty else { return }
        guard let saver else { throw Refusal.failed }
        switch await saver.save(folders) {
        case .saved: return
        case .canceled: throw Refusal.canceled
        case .failed: throw Refusal.failed
        }
    }

    // MARK: Signing out

    /// The first step of a sign-out: deletes what is kept of the person. After an error everything is as it was.
    func leave(_ changes: Changes?) async throws {
        guard !isLeaving else { throw Refusal.failed }
        await settled()
        isLeaving = true
        defer {
            isLeaving = false
            follow()
        }
        let user: String?
        do { user = try account.kept.device()?.user } catch {
            // It cannot be said now who is signed in: not "nobody". Whose the copies are is not known without an engine, and the
            // sign-in could not be ended after they were deleted. So nothing is, whatever was chosen.
            guard engine != nil || holdsAnything else { return }
            throw changes?.isGivenUp != true && changes != .export && changes != .leave && mayHoldUnsent ? Refusal.unsent : .failed
        }
        guard let user else { return }
        if changes == .leave { return try await leaveThere(user) }
        guard let engine, person == user else { return try await forget(user, changes) }
        do {
            switch changes {
            case nil: try await signOutEngine(engine, .notAsked, nil)
            case .send: try await signOutEngine(engine, .send, nil)
            case .discard: try await signOutEngine(engine, .discard, nil)
            case .everything: try await signOutEngine(engine, .everything, nil)
            case .export: try await exportAll(engine)
            case .leave: break // Above.
            }
            gone()
        } catch let refusal as Refusal {
            throw refusal
        } catch let failure as Engine.Failure where failure.code == .left {
            // The account is gone, and the next engine that opens deletes the rest.
            gone()
        } catch {
            Self.report("the engine did not sign out", error)
            let refusal = Self.refusal(leaving: changes, after: error, holdsUnsent: engine.state?.spaces.contains { $0.unsent > 0 || $0.aside > 0 } == true)
            guard changes?.isGivenUp == true, Self.mayStillGo(after: error) else { throw refusal }
            // Whatever is wrong with the engine does not hold a person who has chosen to delete: perhaps it goes without that
            // engine. This the app tries by itself, so never as `everything`.
            try? await engine.close()
            gone()
            try await forget(user, .discard)
        }
    }

    /// What they had chosen to delete and is not deleted yet stays with the rest: they have chosen anew.
    private func leaveThere(_ user: String) async throws {
        // Else the next start would still delete, or the sign-in of somebody else.
        guard note(true, user, in: stays), keep(givenUp: false, user) else { throw Refusal.failed }
        try? await engine?.close()
        gone()
    }

    /// What the page hears where the engine did not sign out. The engine's `unsent` as it is, also where the person had said
    /// to delete: more may have come since they saw the list. Without it, a failure is taken for unsent only where they have
    /// not said yet what becomes of that: without a connection it cannot be sent, and they are asked.
    static func refusal(leaving changes: Changes?, after error: any Error, holdsUnsent: Bool) -> Refusal {
        switch (error as? Engine.Failure)?.code {
        case .unsent: return .unsent
        // Also where something is unsent: nothing can be done with it before the app is updated.
        case .newer: return .newer
        default: break
        }
        return holdsUnsent && (changes == nil || changes == .send) ? .unsent : .failed
    }

    /// Not where there is something they were not shown, which asks them again, nor where they closed a window, nor where a
    /// newer version of the app made it, which they can only leave on the device.
    private static func mayStillGo(after error: any Error) -> Bool {
        let code = (error as? Engine.Failure)?.code
        return code != .unsent && code != .cancelled && code != .newer
    }

    /// Whether an account may have something in the folder. One that cannot be looked into may.
    private var holdsAnything: Bool {
        let path = folder.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty != true
    }

    /// Also where only an engine could say it, and none is open.
    private var mayHoldUnsent: Bool { engine?.state?.spaces.contains { $0.unsent > 0 || $0.aside > 0 } ?? true }

    private func exportAll(_ engine: Engine) async throws {
        // What the page had the engine write is all in it first, so that it is in the files.
        for _ in 0..<1500 where isWriting() { try? await Task.sleep(for: .milliseconds(20)) }
        // No sign-out deletes what a newer version wrote, so nobody is asked where to save the rest.
        if await holdsNewer(engine) { throw Engine.Failure(.newer) }
        // Both before anything is written: where one cannot be had, nobody is offered a file.
        let first = try newFolder(in: out)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try newFolder(in: left)
        filling = second.lastPathComponent
        defer { filling = nil }
        // Nothing stays of one that nothing came to be in.
        defer { if Saved.files(in: second).isEmpty { try? FileManager.default.removeItem(at: second) } }
        try await write(engine.state?.spaces ?? [], of: engine, to: first)
        try await save(first)
        // The engine writes by itself what it deletes: also what came since, or what is of a space on no list.
        var isGone = false
        do { try await engine.signOut(.export, to: second) } catch let failure as Engine.Failure where failure.code == .left {
            isGone = true
        } catch {
            // Nothing was deleted.
            try? FileManager.default.removeItem(at: second)
            throw error
        }
        Self.drop(from: second, whatIsIn: first)
        // The engine names these.
        let stamp = Self.stamp(.now)
        for folder in Self.folders(in: second) {
            try? FileManager.default.moveItem(at: folder, to: second.appending(path: "\(folder.lastPathComponent) \(stamp)", directoryHint: .isDirectory))
        }
        filling = nil
        await offerLeft().value
        if isGone { throw Engine.Failure(.left) }
    }

    /// Whether a newer version of the app wrote some of what is not sent, as the list the page reads says it. The engine
    /// has no other way to ask that deletes nothing where the answer is no. Where the list cannot be read, the sign-out
    /// itself still refuses.
    private func holdsNewer(_ engine: Engine) async -> Bool {
        struct List: Decodable {
            struct Item: Decodable { var kind: String }
            var items: [Item]
        }
        for copy in engine.state?.spaces ?? [] {
            guard let answer = try? await engine.handle(.init(path: "/device/api/copies/\(copy.space)/unsent")),
                  let body = try? await answer.body.all(), let list = try? JSONDecoder().decode(List.self, from: body) else { continue }
            if list.items.contains(where: { $0.kind == "newer" }) { return true }
        }
        return false
    }

    private static func folders(in place: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []).filter(\.hasDirectoryPath)
    }

    /// Removes the files that the person has already: each folder goes with the one of `saved` that it has most in common
    /// with, a saved one for one folder only, and loses what is there too, at the same place in it and with the same
    /// content. A file that is like one somewhere else stays.
    static func drop(from place: URL, whatIsIn saved: URL) {
        let had = folders(in: saved).map { Saved.files(in: $0) }, now = folders(in: place).map { ($0, Saved.files(in: $0)) }
        var pairs: [(folder: Int, saved: Int, same: [String])] = []
        for (n, (_, files)) in now.enumerated() {
            for (m, found) in had.enumerated() {
                let same = files.filter { found[$0] == $1 }.map(\.key)
                if !same.isEmpty { pairs.append((n, m, same)) }
            }
        }
        var done: Set<Int> = [], taken: Set<Int> = []
        for pair in pairs.sorted(by: { $0.same.count > $1.same.count }) where !done.contains(pair.folder) && !taken.contains(pair.saved) {
            done.insert(pair.folder)
            taken.insert(pair.saved)
            for file in pair.same { try? FileManager.default.removeItem(at: now[pair.folder].0.appending(path: file)) }
        }
        for (folder, _) in now where Saved.files(in: folder).isEmpty { try? FileManager.default.removeItem(at: folder) }
    }

    /// The folders that wait to be saved, of every sign-out.
    private static func waiting(in left: URL, but filling: String?) -> [URL] {
        folders(in: left).filter { $0.lastPathComponent != filling }.flatMap { batch in
            let full = folders(in: batch).filter { !Saved.files(in: $0).isEmpty }
            if full.isEmpty { try? FileManager.default.removeItem(at: batch) }
            return full
        }
    }

    /// Offers what waits until it is saved: it is in no engine and on no server, so a window that is closed is no answer,
    /// and it comes again.
    @discardableResult private func offerLeft() -> Task<Void, Never> {
        if let offering { return offering }
        let task = Task { [weak self] in
            while true {
                guard let self else { return }
                let folders = Self.waiting(in: left, but: filling)
                if folders.isEmpty {
                    offering = nil
                    return
                }
                if let saver, await saver.save(folders) == .saved {
                    for folder in folders { try? FileManager.default.removeItem(at: folder) }
                } else {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        offering = task
        return task
    }

    /// The engine did not open.
    private func forget(_ user: String, _ changes: Changes?) async throws {
        guard let content = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), !content.isEmpty else { return }
        let account = Engine.Account(origin: origin, person: user, name: ""), place = out.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        // What cannot be read cannot be offered before it is deleted: it stays, and the person can choose otherwise.
        let how: Engine.Leaving = switch changes {
        case .discard: .discard
        case .everything: .everything
        case .send, .export, .leave, nil: .notAsked
        }
        do { try await forgetAccount(account, folder, how) } catch let failure as Engine.Failure where failure.code == .unsent && changes != .export {
            throw Refusal.unsent
        } catch let failure as Engine.Failure where failure.code == .newer {
            throw Refusal.newer
        } catch {
            Self.report("an account was not deleted", error)
            guard changes?.isGivenUp == true, Self.mayStillGo(after: error) else { throw Refusal.failed }
            // They are let out, and the app goes on trying. Where that cannot be noted, as on a full disk, nothing ever would.
            guard keep(givenUp: true, user) else { throw Refusal.failed }
        }
    }

    // MARK: What is still to be deleted

    private var toForget: [String] { ids(in: givenUp) }

    private func ids(in file: URL) -> [String] { (try? JSONDecoder().decode([String].self, from: Data(contentsOf: file))) ?? [] }

    /// False: it was not noted.
    @discardableResult private func keep(givenUp isSo: Bool, _ user: String) -> Bool { note(isSo, user, in: givenUp) }

    @discardableResult private func note(_ isSo: Bool, _ user: String, in file: URL) -> Bool {
        var all = ids(in: file)
        guard all.contains(user) != isSo else { return true }
        if isSo { all.append(user) } else { all.removeAll { $0 == user } }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(all).write(to: file, options: [.atomic, .noFileProtection])
            return true
        } catch {
            Self.report("what becomes of an account's data was not noted", error)
            return false
        }
    }

    /// As what the person was shown, never as everything: that was said once. Something they were not shown stays, and they
    /// are asked about it when they are here again. What a newer version of the app has made meanwhile stays for good: the
    /// note goes. Anything else is tried the next time.
    private func forgetGivenUp() async {
        for user in toForget {
            do {
                try await forgetAccount(.init(origin: origin, person: user, name: ""), EngineFolder.prepare(folder), .discard)
            } catch let failure as Engine.Failure where failure.code == .unsent || failure.code == .newer {} catch {
                Self.report("an account was still not deleted", error)
                continue
            }
            keep(givenUp: false, user)
        }
    }
}

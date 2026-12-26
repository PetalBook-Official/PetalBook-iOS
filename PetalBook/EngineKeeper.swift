import Foundation
import OSLog
import UIKit

/// Has the engine of whoever is signed in: one at a time, from the start of the app on, without waiting for a network. It is
/// told of every sign-in, and of the end of one.
@MainActor final class EngineKeeper {
    enum Refusal: Error { case unsent, canceled, failed }

    /// What a sign-out does with changes that the server does not have.
    enum Changes: String { case send, export, discard }

    /// Whether this build keeps spaces: `ENGINE_WRITES` in `Config`.
    nonisolated static let isOn = Bundle.main.object(forInfoDictionaryKey: "PBEngineWrites") as? String == "YES"

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "engine")

    private let account: Account
    private let origin: String
    private let folder: URL
    /// Where files wait until the person has said where they are to go.
    private let out: URL
    var token: @MainActor (_ person: String, _ fresh: Bool) async -> Engine.Token = { _, _ in .none }
    var saver: (any FolderSaver)?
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
    /// A sign-out is under way: nothing is written any more, as it might be in no file.
    private(set) var isLeaving = false
    private var told: [Engine.State.Space]?
    private var isToTell = false

    init(account: Account, origin: String, folder: URL = EngineFolder.standard, out: URL = .applicationSupportDirectory.appending(path: "EngineOut")) {
        self.account = account
        self.origin = origin
        self.folder = folder
        self.out = out
        try? FileManager.default.removeItem(at: out)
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
        guard let wanted else { return }
        do {
            let folder = try EngineFolder.prepare(folder)
            if let other = device.leftover, other != wanted { try? await Engine.forget(.init(origin: origin, person: other, name: ""), in: folder) }
            let new = try await Engine.open(
                .init(origin: origin, person: wanted, name: device.userName ?? ""), in: folder, device: device.name, writes: Self.isOn, metered: EngineNetwork.shared.isMetered,
                token: { [weak self] fresh in await self?.answer(wanted, fresh) ?? .none },
                changed: { [weak self] in Task { @MainActor in self?.tell() } })
            (engine, person, turn, isEnded, told) = (new, wanted, account.turn, false, nil)
            life = EngineLife(new)
            // It may have changed while the engine opened.
            new.metered(EngineNetwork.shared.isMetered)
            tell()
        } catch { Self.report("the engine does not open", error) }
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
        let place = out.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        do { try await write([copy], of: engine, to: place) } catch {
            Self.report("a copy was not exported", error)
            throw Refusal.failed
        }
        try await save(place)
    }

    /// One folder for each space, with a name that can be read.
    private func write(_ copies: [Engine.State.Space], of engine: Engine, to place: URL) async throws {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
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
        guard let user = account.user else { return }
        guard let engine, person == user else { return try await forget(user, changes) }
        do {
            switch changes {
            case nil: try await engine.signOut()
            case .send: try await engine.signOut(.send)
            case .discard: try await engine.signOut(.discard)
            case .export: try await exportAll(engine)
            }
            gone()
        } catch let refusal as Refusal {
            throw refusal
        } catch let failure as Engine.Failure where failure.code == .left {
            // The account is gone, and the next engine that opens deletes the rest.
            gone()
        } catch {
            Self.report("the engine did not sign out", error)
            // Without a connection it cannot send: the person is asked what to do with it.
            let isUnsent = (error as? Engine.Failure)?.code == .unsent || engine.state?.spaces.contains { $0.unsent > 0 || $0.aside > 0 } == true
            throw isUnsent && changes != .discard && changes != .export ? Refusal.unsent : .failed
        }
    }

    private func exportAll(_ engine: Engine) async throws {
        let first = out.appending(path: UUID().uuidString), second = out.appending(path: UUID().uuidString)
        defer { for place in [first, second] { try? FileManager.default.removeItem(at: place) } }
        try await write(engine.state?.spaces ?? [], of: engine, to: first)
        try await save(first)
        let saved = Set(Saved.files(in: first).values)
        // The engine writes by itself what it deletes: also what came since, or what is of a space on no list.
        var isGone = false
        do { try await engine.signOut(.export, to: second) } catch let failure as Engine.Failure where failure.code == .left { isGone = true }
        for (file, content) in Saved.files(in: second) where saved.contains(content) { try? FileManager.default.removeItem(at: second.appending(path: file)) }
        // The engine names these.
        let stamp = Self.stamp(.now)
        for folder in (try? FileManager.default.contentsOfDirectory(at: second, includingPropertiesForKeys: nil)) ?? [] {
            if Saved.files(in: folder).isEmpty { try? FileManager.default.removeItem(at: folder) }
            else { try? FileManager.default.moveItem(at: folder, to: second.appending(path: "\(folder.lastPathComponent) \(stamp)", directoryHint: .isDirectory)) }
        }
        while !Saved.files(in: second).isEmpty, let saver {
            // It is nowhere else any more, so it is offered until it was saved, or the person said no.
            if await saver.save((try? FileManager.default.contentsOfDirectory(at: second, includingPropertiesForKeys: nil)) ?? []) != .failed { break }
            try? await Task.sleep(for: .seconds(1))
        }
        if isGone { throw Engine.Failure(.left) }
    }

    /// The engine did not open.
    private func forget(_ user: String, _ changes: Changes?) async throws {
        guard let content = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), !content.isEmpty else { return }
        let account = Engine.Account(origin: origin, person: user, name: ""), place = out.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        do {
            // What cannot be read cannot be offered before it is deleted: it stays, and the person can choose otherwise.
            if changes == .export { try await Engine.forget(account, in: folder) }
            else { try await Engine.forget(account, in: folder, changes == .discard ? .discard : .notAsked) }
        } catch let failure as Engine.Failure where failure.code == .unsent && changes != .export {
            throw Refusal.unsent
        } catch {
            Self.report("an account was not deleted", error)
            throw Refusal.failed
        }
    }
}

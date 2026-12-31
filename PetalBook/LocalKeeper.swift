import Foundation
import OSLog

/// Has the engine of the pages of this device without an account: from the first time they are opened, or read for the
/// account, until the app ends. Who is signed in is nothing to it, and no sign-out reaches it.
@MainActor final class LocalKeeper {
    /// Whether this build has these pages at all: where it has an engine.
    nonisolated static var isOn: Bool { EngineKeeper.isOn }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "engine")

    private let folder: URL
    private let language: @MainActor () -> String
    /// These pages were saved by a newer version of the app.
    let newer = NewerData()
    /// Whether the engine is still at something that the page had it write.
    var isWriting: () -> Bool = { false }

    private var engine: Engine?
    private var life: EngineLife?
    private var opening: Task<Engine, any Error>?
    var isOpening: Bool { opening != nil }
    /// What was typed is on its way to the files, one after the other.
    private var settling: Task<Void, Never>?
    private var isSettled = false
    private var isClosed = false

    init(folder: URL = LocalFolder.standard, language: @escaping @MainActor () -> String = { UserDefaults.standard.string(forKey: Words.key) ?? Words.localization() }) {
        self.folder = folder
        self.language = language
    }

    /// They were opened before. Until then nothing of them is on the device.
    var isUsed: Bool { engine != nil || LocalFolder.isUsed(folder) }

    /// The engine, opened if it is not. One that did not open is tried again the next time, but not one of a newer version.
    func ready() async throws -> Engine {
        if isClosed { throw Engine.Failure(.closed) }
        if let engine { return engine }
        if let opening { return try await opening.value }
        if newer.isSo { throw Engine.Failure(.newer) }
        let task: Task<Engine, any Error> = Task {
            defer { opening = nil }
            do {
                let place = try LocalFolder.prepare(folder)
                let new = try await Engine.openLocal(in: place, language: language())
                engine = new
                // The engine may have made `state` anew, now or later. The system backs up while the app is not in front.
                let mark = { [folder] in _ = try? LocalFolder.prepare(folder) }
                mark()
                life = EngineLife(new, leaves: mark)
                return new
            } catch {
                if (error as? Engine.Failure)?.code == .newer { newer.isSo = true }
                // The code alone: what an error says may name files.
                Self.log.error("the pages of this device do not open: \((error as? Engine.Failure)?.code.rawValue ?? "another error", privacy: .public)")
                throw error
            }
        }
        opening = task
        return try await task.value
    }

    /// The page of these pages goes: what was typed in it is brought to the files, for whoever reads them next.
    func settle() {
        guard let engine else { return }
        isSettled = false
        let before = settling
        settling = Task {
            await before?.value
            // The last words of the page.
            for _ in 0..<200 where isWriting() { try? await Task.sleep(for: .milliseconds(20)) }
            // The app that comes to the front cuts it short.
            for _ in 0..<3 where !isSettled {
                do {
                    try await engine.pause()
                    isSettled = true
                } catch is CancellationError {
                    continue
                } catch {
                    Self.log.error("not all that was typed is in the files: \((error as? Engine.Failure)?.code.rawValue ?? "another error", privacy: .public)")
                    break
                }
            }
            if life?.isAway != true { engine.resume() }
        }
    }

    /// The engine for the account's page, which reads the latest text. Nil where these pages were never opened: nothing is made
    /// for it.
    func forAccount() async -> Engine? {
        guard isUsed, let engine = try? await ready() else { return nil }
        if !isSettled, settling == nil { settle() }
        await settling?.value
        return engine
    }

    /// Closes the engine, for good. For tests: the app keeps it to its end. A page of theirs may still ask for something.
    func close() async {
        isClosed = true
        // One that is still opening is closed like the rest.
        _ = try? await opening?.value
        await settling?.value
        try? await engine?.close()
        (engine, life, settling, isSettled) = (nil, nil, nil, false)
    }
}

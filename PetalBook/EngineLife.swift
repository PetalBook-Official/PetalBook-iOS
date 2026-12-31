import UIKit

/// Where the engine keeps its copies: one folder for all accounts, in which each has its own.
enum EngineFolder {
    static let standard = URL.applicationSupportDirectory.appending(path: "Engine", directoryHint: .isDirectory)

    /// Makes the folder, and says at every start that it is in no backup and that it can be read from the first unlock on,
    /// also while the device is locked. What is made in it is protected like it.
    static func prepare(_ folder: URL = standard) throws -> URL {
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        try FileManager.default.setAttributes(protection, ofItemAtPath: folder.path(percentEncoded: false))
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder
    }
}

/// Where the pages of this device without an account are: beside the folder of the accounts and never in it, as those are
/// deleted at a sign-out.
enum LocalFolder {
    static let standard = URL.applicationSupportDirectory.appending(path: "Pages", directoryHint: .isDirectory)

    /// Makes the folder, and says each time that it is in the device's own backup, as its pages are nowhere else. Only
    /// `state` is not: the engine makes it again from the files. A folder that is made anew does not know that
    /// any more. Both can be read from the first unlock on.
    static func prepare(_ folder: URL = standard) throws -> URL {
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        let state = folder.appending(path: "state", directoryHint: .isDirectory)
        for (place, isExcluded) in [(folder, false), (state, true)] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: protection)
            try FileManager.default.setAttributes(protection, ofItemAtPath: place.path(percentEncoded: false))
            var marked = place, values = URLResourceValues()
            values.isExcludedFromBackup = isExcluded
            try marked.setResourceValues(values)
        }
        return folder
    }

    /// Whether they were opened before, on this device or on the one whose backup is here. Nothing is made for the answer.
    static func isUsed(_ folder: URL = standard) -> Bool {
        ["local.db", "spaces"].contains { FileManager.default.fileExists(atPath: folder.appending(path: $0).path(percentEncoded: false)) }
    }
}

/// Time the system gives for what must not be cut off when the app is left.
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Tells an engine what becomes of the app: it is paused in the background, before the system stops the app, and goes on in
/// front.
@MainActor final class EngineLife: NSObject {
    private let engine: Engine
    private let leaves: () -> Void
    private(set) var pausing: Task<Void, Never>?
    /// The app is in the background, where the engine stays paused.
    private(set) var isAway = false
    private var time = UIBackgroundTaskIdentifier.invalid

    /// `leaves`: what else is to be done as the app is left.
    init(_ engine: Engine, leaves: @escaping () -> Void = {}) {
        self.engine = engine
        self.leaves = leaves
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(came), name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        // The app may have been left while the engine was opened, or was started in the background.
        if UIApplication.shared.applicationState == .background { left() }
    }

    @objc private func left() {
        isAway = true
        // One of an earlier time must not end the time of this one.
        pausing?.cancel()
        endTime()
        // At once: a task may begin only when the app is in front again.
        engine.event(.inBackground)
        leaves()
        let pausing = Task { [engine] in
            try? await engine.quiet()
            if !Task.isCancelled { endTime() }
        }
        self.pausing = pausing
        // Until the work under way has ended, or the system's time is up.
        time = UIApplication.shared.beginBackgroundTask(withName: "engine") { [weak self] in
            pausing.cancel()
            self?.endTime()
        }
    }

    private func endTime() {
        guard time != .invalid else { return }
        UIApplication.shared.endBackgroundTask(time)
        time = .invalid
    }

    @objc private func came() {
        isAway = false
        engine.event(.inFront)
    }
    @objc private func unlocked() { engine.event(.unlocked) }
}

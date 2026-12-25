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
    private(set) var pausing: Task<Void, Never>?
    private var time = UIBackgroundTaskIdentifier.invalid

    init(_ engine: Engine) {
        self.engine = engine
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(came), name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        // The app may have been left while the engine was opened, or was started in the background.
        if UIApplication.shared.applicationState == .background { left() }
    }

    @objc private func left() {
        // One of an earlier time must not end the time of this one.
        pausing?.cancel()
        endTime()
        // At once: a task may begin only when the app is in front again.
        engine.event(.inBackground)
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

    @objc private func came() { engine.event(.inFront) }
    @objc private func unlocked() { engine.event(.unlocked) }
}

import CryptoKit
import Foundation

/// The version of an app or an interface: numbers with points between them.
struct Version: Comparable, Hashable, Sendable {
    let text: String
    private let numbers: [Int]

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 4, parts.allSatisfy({ (1...9).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        self.text = text
        var numbers = parts.compactMap { Int($0) }
        while numbers.last == 0 { numbers.removeLast() }
        self.numbers = numbers
    }

    static func == (a: Self, b: Self) -> Bool { a.numbers == b.numbers }
    static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }
    func hash(into hasher: inout Hasher) { hasher.combine(numbers) }
}

/// How files get to the disk. The tests let it be full.
struct Disk: Sendable {
    /// A part of a file that is fetched or unpacked.
    var write: @Sendable (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    /// Makes an unpacked file safe from a loss of power.
    var sync: @Sendable (FileHandle) throws -> Void = { try $0.synchronize() }
    /// `state.json`, as a whole or not at all.
    var save: @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
}

/// How far a page is. `failed`: it cannot be loaded, or its process ends again and again.
enum PageProgress { case waiting, begun, failed }

/// Which interface the app shows: its own, or a newer one that was fetched (`docs/interface-updates.md`).
/// It is chosen once at the start and changes under the page only when a new one does not start.
@MainActor final class Interfaces {
    struct State: Codable, Equatable {
        /// The key that vouched for everything below: the first or the reserve. Empty while no list was accepted.
        var key: String
        /// The version and build of the app that fetched the interfaces.
        var app: String
        /// Of the last list that was accepted.
        var serial = 0
        /// The last one that started well.
        var good: String?
        /// Fetched, to be tried at a next start.
        var next: String?
        /// `next` was started, and it did not become known whether it is good.
        var isOpen = false
        /// So many starts showed `next` for at least 12 seconds without `app.ready`, also those that were given up.
        var tries = 0
        /// Did not start, and is not tried again.
        var failed: [String] = []
    }

    let app: Version
    /// The version of the interface in the package: not the app's, and it may be ahead of it.
    private let own: Version
    private let packaged: URL
    private let disk: Disk
    /// Nil when nothing may be fetched: updates are off, or what is known of them cannot be read.
    private(set) var folder: URL?
    private(set) var state: State
    /// As it is on the disk.
    private var saved: State?
    private var saving: Task<Void, Never>?
    /// Nil for the app's own.
    private(set) var running: Version?
    private(set) var isOnTrial = false
    /// The reserve key took over in this start. Until the next one nothing more is fetched, and nothing of what was
    /// running is written down again.
    private(set) var hasChangedKeys = false
    private static let mostTries = 3

    static func current(_ source: UpdateSource?, folder: URL) -> Interfaces {
        let info = Bundle.main.infoDictionary ?? [:], own = Self.own
        return Interfaces(app: (info["CFBundleShortVersionString"] as? String).flatMap(Version.init) ?? Version("0")!,
                          build: info["CFBundleVersion"] as? String ?? "",
                          own: own ?? Version("0")!, packaged: package,
                          folder: folder, keys: own == nil ? nil : source?.keys)
    }

    private static let package = Bundle.main.bundleURL.appending(path: "vendor-web")
    /// Written by `scripts/web.sh`. Without it nothing can be called newer, so there are no updates.
    private static var own: Version? {
        (try? String(contentsOf: package.appending(path: "version.txt"), encoding: .utf8)).flatMap { Version($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Without keys updates are off.
    init(app: Version, build: String, own: Version, packaged: URL, folder: URL, keys: InterfaceKeys?, disk: Disk = Disk()) {
        self.app = app
        self.own = own
        self.packaged = packaged
        self.disk = disk
        let new = State(key: "", app: "\(app.text) (\(build))")
        state = new
        // The state stays: `serial` and `failed` count again when updates are turned on again.
        guard let keys else {
            Self.clear(folder, but: [])
            return
        }
        do {
            saved = try JSONDecoder().decode(State.self, from: Data(contentsOf: folder.appending(path: "state.json")))
        } catch CocoaError.fileReadNoSuchFile {
            // The first start.
        } catch {
            // For example before the first unlock of the phone. Nothing is changed that a later start could need.
            return
        }
        self.folder = folder
        // What another key than these two vouched for is nothing to them.
        if let saved, [keys.first, keys.reserve].map(Self.name).contains(saved.key) { state = saved }
        // A new app has a newer interface of its own, and the ones fetched were for the app before.
        if state.app != new.app { (state.app, state.good, state.next, state.isOpen, state.tries) = (new.app, nil, nil, false, 0) }
        if state.tries >= Self.mostTries, let next = state.next { (state.failed, state.next, state.isOpen, state.tries) = (state.failed + [next], nil, false, 0) }
        let next = usable(state.next)
        running = usable(state.good)
        (state.good, state.next) = (running?.text, next?.text)
        // After a start that was cut short comes one with the last good one: an interface that ends the app is not to
        // do so for ever, and one that is well is only late.
        state.isOpen = next != nil && !state.isOpen
        // Written down first, or not tried.
        if (try? save()) == nil { state.isOpen = false }
        if state.isOpen { (running, isOnTrial) = (next, true) }
        Self.clear(folder, but: [state.good, state.next])
    }

    deinit { saving?.cancel() }

    /// The files to show.
    var files: URL { running.flatMap { version in folder?.appending(path: version.text) } ?? packaged }

    /// The newest that is there: only something newer is worth fetching.
    var newest: Version { max(running ?? own, state.next.flatMap(Version.init) ?? own) }

    // MARK: The state

    /// All or nothing.
    func change(_ edit: (inout State) -> Void) throws {
        let old = state
        edit(&state)
        do { try save() } catch {
            state = old
            throw error
        }
    }

    private static func name(_ key: Curve25519.Signing.PublicKey) -> String { key.rawRepresentation.base64EncodedString() }

    func isVouched(by key: Curve25519.Signing.PublicKey) -> Bool { state.key == Self.name(key) }

    /// The keys a list may be signed with: once one of the reserve was accepted, never the first again.
    func trusted(_ keys: InterfaceKeys) -> [Curve25519.Signing.PublicKey] {
        isVouched(by: keys.reserve) ? [keys.reserve] : [keys.first, keys.reserve]
    }

    /// Remembers its `serial` and its key. What waits for its first good start and is no longer on offer goes at once:
    /// so a bad version is withdrawn.
    func accept(_ list: InterfaceList, by key: Curve25519.Signing.PublicKey) throws {
        // The reserve takes over: whoever had the first key may have signed anything, also the largest numbers.
        if !state.key.isEmpty, !isVouched(by: key) {
            try change { $0 = State(key: Self.name(key), app: $0.app, serial: list.serial) }
            hasChangedKeys = true
            // What is under the open page stays until the next start.
            if let folder { Self.clear(folder, but: [running?.text]) }
            return
        }
        let gone = isOnTrial ? nil : state.next.flatMap(Version.init).flatMap { list.offers($0, for: app) ? nil : $0 }
        try change {
            ($0.key, $0.serial) = (Self.name(key), list.serial)
            if gone != nil { ($0.next, $0.isOpen, $0.tries) = (nil, false, 0) }
        }
        if let gone, let folder { try? FileManager.default.removeItem(at: folder.appending(path: gone.text)) }
    }

    /// The archive of this version has a fault of its own, and would have it again.
    func refuse(_ version: Version) { settle { $0.failed.append(version.text) } }

    /// Holds at once, and is written down as soon as the disk takes it.
    private func settle(_ edit: (inout State) -> Void) {
        edit(&state)
        saving?.cancel()
        guard (try? save()) == nil else { return }
        saving = Task { [weak self] in
            repeat { try? await Task.sleep(for: .seconds(2)) } while !Task.isCancelled && self != nil && (try? self?.save()) == nil
        }
    }

    private func save() throws {
        guard let folder, state != saved else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try disk.save(JSONEncoder().encode(state), folder.appending(path: "state.json"))
        saved = state
    }

    // MARK: The trial of a new one

    /// The interface says that its first screen is there: `app.ready`.
    func ready() {
        guard isOnTrial else { return }
        isOnTrial = false
        guard !hasChangedKeys else { return }
        settle { ($0.good, $0.next, $0.isOpen, $0.tries) = (running?.text, nil, false, 0) }
    }

    /// Waits for `ready`, only as long as the app is in front, as iOS stops an app in the background, and once the page has
    /// begun to load: its process may take long to start.
    /// Without it the last good one comes back. That is a miss, also when the start ends before, once the interface was in
    /// front for 12 seconds, long enough for a good one to report. The third miss is a failure; a page that fails is one at once.
    /// A page that has not begun after `patience` is given up too, which says nothing of the interface.
    func watch(seconds: Int = 20, patience: Int = 60, tick: Duration = .seconds(1), isActive: () -> Bool, page: () -> PageProgress = { .begun },
               goBack: (URL) -> Void) async {
        var seen = 0, waited = 0, hasFailed = false
        while isOnTrial, seen < seconds, waited < patience, !hasFailed {
            try? await Task.sleep(for: tick)
            guard !Task.isCancelled else { return }
            guard isActive(), isOnTrial else { continue }
            let progress = page()
            hasFailed = progress == .failed
            if progress == .waiting { waited += 1 }
            guard progress == .begun, isOnTrial else { continue }
            seen += 1
            if seen == 12, !hasChangedKeys { settle { $0.tries += 1 } }
        }
        guard isOnTrial else { return }
        isOnTrial = false
        running = usable(state.good)
        // After the change of keys there is no good one, and nothing to note.
        if !hasChangedKeys {
            settle {
                // The next start tries it again.
                $0.isOpen = false
                guard hasFailed || $0.tries >= Self.mostTries else { return }
                ($0.failed, $0.next, $0.tries) = ($0.failed + [$0.next].compactMap(\.self), nil, 0)
            }
        }
        goBack(files)
    }

    // MARK: On the disk

    private func usable(_ text: String?) -> Version? {
        guard let folder, let version = text.flatMap(Version.init), version > own,
              FileManager.default.fileExists(atPath: folder.appending(path: "\(version.text)/index.html").path(percentEncoded: false)) else { return nil }
        return version
    }

    private static func clear(_ folder: URL, but kept: [String?]) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [] where name != "state.json" && !kept.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}

extension Interfaces.State {
    /// A field that is not there yet has its first value: another app may have written this.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        key = try values.decodeIfPresent(String.self, forKey: .key) ?? ""
        app = try values.decodeIfPresent(String.self, forKey: .app) ?? ""
        serial = try values.decodeIfPresent(Int.self, forKey: .serial) ?? 0
        good = try values.decodeIfPresent(String.self, forKey: .good)
        next = try values.decodeIfPresent(String.self, forKey: .next)
        isOpen = try values.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
        tries = try values.decodeIfPresent(Int.self, forKey: .tries) ?? 0
        failed = try values.decodeIfPresent([String].self, forKey: .failed) ?? []
    }
}

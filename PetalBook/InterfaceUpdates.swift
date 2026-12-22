import CryptoKit
import Foundation
import os

/// The two keys that may sign a list. Once a list of the reserve was accepted, the first one is refused for good.
struct InterfaceKeys: Sendable {
    let first: Curve25519.Signing.PublicKey, reserve: Curve25519.Signing.PublicKey
}

/// Where updates of the interface come from, and the keys they are signed with. Nil: the app does without them.
struct UpdateSource: Sendable {
    let server: URL
    let keys: InterfaceKeys
    /// The list's `serial` has to be above this: older lists are from before this app.
    let lowest: Int

    init(server: URL, keys: InterfaceKeys, lowest: Int = 0) {
        self.server = server
        self.keys = keys
        self.lowest = lowest
    }

    /// From the settings of the build: `INTERFACE_UPDATES`, `INTERFACE_KEY`, `INTERFACE_RESERVE_KEY` and
    /// `INTERFACE_LOWEST_SERIAL` in `Config/`.
    init?(setting: String?, key: String?, reserve: String?, lowest: String?, server: URL) {
        func read(_ text: String?) -> Curve25519.Signing.PublicKey? {
            guard let digits = text?.utf8, digits.count == 64 else { return nil }
            let bytes = stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(decoding: digits.dropFirst($0).prefix(2), as: UTF8.self), radix: 16) }
            return bytes.count == 32 ? try? Curve25519.Signing.PublicKey(rawRepresentation: bytes) : nil
        }
        guard setting == "YES", let first = read(key), let second = read(reserve), first.rawRepresentation != second.rawRepresentation,
              let lowest = lowest.flatMap({ Int($0) }), lowest >= 0 else { return nil }
        self.init(server: server, keys: InterfaceKeys(first: first, reserve: second), lowest: lowest)
    }

    static var current: UpdateSource? {
        let info = Bundle.main.infoDictionary ?? [:]
        var key = info["PBInterfaceKey"] as? String, reserve = info["PBInterfaceReserveKey"] as? String
        #if DEBUG
        // The keys of the test server, which makes new ones at every start unless it is told to keep them.
        key = UserDefaults.standard.string(forKey: "PBInterfaceKey") ?? key
        reserve = UserDefaults.standard.string(forKey: "PBInterfaceReserveKey") ?? reserve
        #endif
        return UpdateSource(setting: info["PBInterfaceUpdates"] as? String, key: key, reserve: reserve,
                            lowest: info["PBInterfaceLowestSerial"] as? String, server: Origin.current.url)
    }
}

/// The signed list of interfaces on offer: Core's `docs/design/apps.md` §10.
struct InterfaceList: Decodable {
    struct Offer: Decodable {
        struct Apps: Decodable { let from: String, before: String? }
        let version: String, app: Apps, engine: Int?, url: String, size: Int, sha256: String

        func isFor(_ version: Version) -> Bool {
            guard let from = Version(app.from), version >= from else { return false }
            // The phone has no engine yet, so nothing that needs one.
            guard engine ?? 0 <= 0 else { return false }
            guard let text = app.before else { return true }
            guard let before = Version(text) else { return false }
            return version < before
        }
    }

    let platform: String, serial: Int, interfaces: [Offer]

    func offers(_ version: Version, for app: Version) -> Bool { interfaces.contains { $0.isFor(app) && Version($0.version) == version } }

    /// The newest that is for this version of the app.
    func choose(for app: Version) -> (version: Version, offer: Offer)? {
        interfaces.filter { $0.isFor(app) }.compactMap { offer in Version(offer.version).map { ($0, offer) } }.max { $0.0 < $1.0 }
    }
}

/// Asks the server for a newer interface and puts it beside the present one, for the next start.
@MainActor final class InterfaceUpdates {
    enum Refusal: Error, Equatable { case answer(Int), signature, platform, serial, address, size, hash, content }

    private nonisolated static let most = (list: 1_000_000, archive: 100_000_000, unpacked: 300_000_000)
    private let source: UpdateSource
    private let interfaces: Interfaces
    private let disk: Disk
    private var loop: Task<Void, Never>?

    init(source: UpdateSource, interfaces: Interfaces, disk: Disk = Disk()) {
        self.source = source
        self.interfaces = interfaces
        self.disk = disk
    }

    deinit { loop?.cancel() }

    var hasBegun: Bool { loop != nil }

    /// An interface that never says `app.ready` has to get its correction too: after so many seconds in front.
    func begin(afterSeen seconds: Int = 25, tick: Duration = .seconds(1), isActive: () -> Bool) async {
        var left = seconds
        while !hasBegun, left > 0, !Task.isCancelled {
            try? await Task.sleep(for: tick)
            if isActive() { left -= 1 }
        }
        begin()
    }

    /// Now, and then every 6 hours.
    func begin() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "interface")
            while !Task.isCancelled {
                do {
                    let new = try await self?.check()
                    log.notice("checked: \(new?.text ?? "nothing newer", privacy: .public)")
                } catch {
                    log.error("not updated: \(String(describing: error), privacy: .public)")
                }
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    /// The version that is there for the next start, if there is a new one.
    func check() async throws -> Version? {
        guard let folder = interfaces.folder, !interfaces.hasChangedKeys else { return nil }
        let work = folder.appending(path: "work-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var kept = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? kept.setResourceValues(values)

        let (list, key) = try await list(in: work)
        try interfaces.accept(list, by: key)
        guard !interfaces.hasChangedKeys, let (version, offer) = list.choose(for: interfaces.app), version > interfaces.newest,
              !interfaces.state.failed.contains(where: { Version($0) == version }) else { return nil }

        let archive = work.appending(path: "archive"), files = work.appending(path: "files")
        let address = try address(of: offer)
        guard (1...Self.most.archive).contains(offer.size) else { throw Refusal.size }
        let (size, hash) = try await fetch(address, to: archive, atMost: offer.size, isArchive: true)
        guard size == offer.size else { throw Refusal.size }
        guard hash == offer.sha256.lowercased() else { throw Refusal.hash }
        do { try await Self.unpack(archive, to: files, disk) } catch {
            // Signed like this, so not to be fetched again. A full disk is another matter.
            if error is ZipArchive.Fault || error as? Refusal == .content { interfaces.refuse(version) }
            throw error
        }

        let place = folder.appending(path: version.text)
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: files, to: place)
        do { try interfaces.change { ($0.next, $0.isOpen, $0.tries) = (version.text, false, 0) } } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        return version
    }

    /// The list and the key that signed it. One file: the signature's line, then every byte that it signs.
    private func list(in work: URL) async throws -> (InterfaceList, Curve25519.Signing.PublicKey) {
        let file = work.appending(path: "list")
        _ = try await fetch(source.server.appending(path: "/app/ui/ios.list"), to: file, atMost: Self.most.list)
        let data = try Data(contentsOf: file), line = data.prefix(88), signed = data.dropFirst(89)
        // Before anything in it is read. The line is the Base64 of the 64 bytes and nothing else.
        guard let signature = Data(base64Encoded: line), signature.count == 64, signature.base64EncodedData() == line,
              data.dropFirst(88).first == UInt8(ascii: "\n"),
              let key = interfaces.trusted(source.keys).first(where: { $0.isValidSignature(signature, for: signed) }) else { throw Refusal.signature }
        let list = try JSONDecoder().decode(InterfaceList.self, from: signed)
        guard list.platform == "ios" else { throw Refusal.platform }
        // Each key's `serial` is counted apart.
        guard list.serial > source.lowest, !interfaces.isVouched(by: key) || list.serial >= interfaces.state.serial else { throw Refusal.serial }
        return (list, key)
    }

    /// Only below `/app/ui/` of the same server.
    private func address(of offer: InterfaceList.Offer) throws -> URL {
        guard let url = URL(string: offer.url, relativeTo: source.server)?.absoluteURL else { throw Refusal.address }
        let path = url.path(percentEncoded: false)
        guard offer.url.hasPrefix("/app/ui/"), path.hasPrefix("/app/ui/"), !path.split(separator: "/").contains(".."),
              Origin(source.server.absoluteString)?.classify(url) == .inside else { throw Refusal.address }
        return url
    }

    private nonisolated static func unpack(_ archive: URL, to files: URL, _ disk: Disk) async throws {
        try ZipArchive.unpack(archive, to: files, limit: most.unpacked, disk: disk)
        guard FileManager.default.fileExists(atPath: files.appending(path: "index.html").path(percentEncoded: false)) else { throw Refusal.content }
    }

    private func fetch(_ url: URL, to file: URL, atMost limit: Int, isArchive: Bool = false) async throws -> (size: Int, hash: String) {
        try await Fetch.run(Self.request(url, app: interfaces.app, isArchive: isArchive), to: file, atMost: limit, disk)
    }

    static func request(_ url: URL, app: Version, isArchive: Bool) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("ios/\(app.text) (bridge 1)", forHTTPHeaderField: "PetalBook-Client")
        // In Low Data Mode the large part waits for another network.
        request.allowsConstrainedNetworkAccess = !isArchive
        return request
    }
}

/// One answer of the server, written to a file as it comes. No cookies and no redirects.
private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Used on the session's own queue only, which takes one thing at a time.
    private let file: FileHandle
    private let limit: Int
    private let disk: Disk
    private var hasher = SHA256(), size = 0
    private var fault: (any Error)?
    private var done: CheckedContinuation<(size: Int, hash: String), any Error>?

    private init(_ file: FileHandle, _ limit: Int, _ disk: Disk) {
        self.file = file
        self.limit = limit
        self.disk = disk
    }

    static func run(_ request: URLRequest, to file: URL, atMost limit: Int, _ disk: Disk) async throws -> (size: Int, hash: String) {
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 60 * 60
        let fetch = Fetch(handle, limit, disk)
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation {
            fetch.done = $0
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { fault = InterfaceUpdates.Refusal.answer(status) }
        completionHandler(status == 200 ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard fault == nil else { return }
        do {
            size += data.count
            guard size <= limit else { throw InterfaceUpdates.Refusal.size }
            hasher.update(data: data)
            try disk.write(file, data)
        } catch {
            fault = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error = fault ?? error { done?.resume(throwing: error) } else {
            done?.resume(returning: (size, hasher.finalize().map { String(format: "%02x", $0) }.joined()))
        }
        done = nil
    }
}

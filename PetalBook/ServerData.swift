import CryptoKit
import WebKit

/// What the app keeps belongs to one server: the sign-in, all that the web stores, and the interfaces fetched. Two builds
/// can have two servers, such as a test build and the app from the App Store in its place. The web keeps its data by the
/// address of its page, which is the same for both, so each server has a store of its own. Nothing is deleted: with the
/// first server again, everything is there again.
@MainActor struct ServerData {
    /// Always the same for one server, however its address is written.
    let id: UUID

    init(server: URL) {
        let scheme = server.scheme?.lowercased() ?? ""
        let name = "\(scheme)://\(server.host()?.lowercased() ?? ""):\(server.port ?? (scheme == "https" ? 443 : 80))"
        var bytes = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        // As RFC 9562 has it for an identifier made from something else (version 8).
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        id = bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    var web: WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: id) }

    /// Says that what the web keeps of this server is in no backup. WebKit does not say where it keeps a store, so both ways
    /// it lays one out are looked at: below `WebKit`, with the app's name in the path in a process that the system does not
    /// confine, as in the simulator, and without it. A store that is not there yet is left for the next start.
    func keepWebOutOfBackups(library: URL = .libraryDirectory) {
        let name = id.uuidString.lowercased()
        for place in ["WebKit/WebsiteDataStore", "WebKit/\(Bundle.main.bundleIdentifier ?? "")/WebsiteDataStore"] {
            var folder = library.appending(path: "\(place)/\(name)", directoryHint: .isDirectory), values = URLResourceValues()
            values.isExcludedFromBackup = true
            // It fails for a folder that is not there.
            try? folder.setResourceValues(values)
        }
    }
    var interfaces: URL { URL.applicationSupportDirectory.appending(path: "Interfaces/\(id.uuidString)") }
    /// See `Clearing`.
    var signingOut: URL { URL.applicationSupportDirectory.appending(path: "SignIn/\(id.uuidString).out") }
    var credentials: Credentials {
        Credentials(secrets: Keychain(), name: id.uuidString, marker: URL.applicationSupportDirectory.appending(path: "SignIn/\(id.uuidString)"))
    }
}

/// The cookies of the app's own requests. They are kept in the web's store of the server; a session can only use a storage
/// of the system's, so it has one in memory with the same cookies.
@MainActor final class ServerCookies {
    let storage = URLSessionConfiguration.ephemeral.httpCookieStorage!
    private let kept: WKHTTPCookieStore
    private var known: Set<HTTPCookie> = []
    private var last: Task<Void, Never>?
    /// The kept ones are in `storage`: before that a request would be one of somebody who is not signed in.
    private(set) var isReady = false

    /// None of the kept ones is used any more, as a sign-out was cut off. To be said before `ready`.
    var isToBeEmptied = false

    init(_ store: WKWebsiteDataStore) { kept = store.httpCookieStore }

    func ready() async {
        guard !isReady else { return }
        let all = await kept.allCookies()
        guard !isReady else { return }
        if !isToBeEmptied { all.forEach(storage.setCookie) }
        known = isToBeEmptied ? Set(all) : Set(storage.cookies ?? [])
        isReady = true
        if isToBeEmptied { keep() }
    }

    /// After an answer that sets cookies. One after the other: the last change is the one that stays.
    func keep() {
        let now = Set(storage.cookies ?? []), new = now.subtracting(known)
        // A new one takes the place of the one before it. To delete that first would sign out who ends the app just then.
        let gone = known.subtracting(now).filter { old in !new.contains { ($0.name, $0.domain, $0.path) == (old.name, old.domain, old.path) } }
        guard !gone.isEmpty || !new.isEmpty else { return }
        known = now
        last = Task { [last, kept] in
            await last?.value
            for cookie in gone { await kept.deleteCookie(cookie) }
            for cookie in new { await kept.setCookie(cookie) }
        }
    }

    /// The page's session.
    var session: HTTPCookie? { storage.cookies?.first(where: Account.isSession) }

    /// In place of the one the page has.
    func replaceSession(_ new: HTTPCookie) async {
        await ready()
        for old in storage.cookies ?? [] where Account.isSession(old) { storage.deleteCookie(old) }
        storage.setCookie(new)
        keep()
        await isKept()
    }

    func removeSession() async { await remove(where: Account.isSession) }
    func removeAll() async { await remove { _ in true } }

    private func remove(where isGone: (HTTPCookie) -> Bool) async {
        await ready()
        for cookie in storage.cookies ?? [] where isGone(cookie) { storage.deleteCookie(cookie) }
        keep()
        await isKept()
    }

    func isKept() async { await last?.value }
}

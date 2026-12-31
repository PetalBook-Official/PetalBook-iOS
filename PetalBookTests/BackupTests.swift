import Foundation
import Testing
import WebKit
@testable import PetalBook

/// What is in no backup of the device.
@MainActor struct BackupTests {
    /// Read anew: a `URL` keeps what it has read once.
    private func isOut(_ folder: URL) throws -> Bool {
        try URL(filePath: folder.path(percentEncoded: false)).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    /// A sign-out's files are in no engine and on no server, and hold what the engine's folder held.
    @Test func whatASignOutWritesIsInNoBackup() throws {
        let root = URL.temporaryDirectory.appending(path: "backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appending(path: "out", directoryHint: .isDirectory), left = root.appending(path: "left", directoryHint: .isDirectory)
        let kept = Credentials(secrets: FakeSecrets(), name: "one", marker: root.appending(path: "marker"))
        let account = Account(server: AppServer(URL(string: "http://127.0.0.1:9")!), kept: kept)
        func start() -> EngineKeeper {
            EngineKeeper(account: account, origin: "http://127.0.0.1:9", folder: root.appending(path: "engine"), out: out, left: left)
        }
        _ = start()
        #expect(try isOut(out) && isOut(left))
        // Folders of an earlier version of the app: said again at every start.
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        var there = left
        try there.setResourceValues(values)
        #expect(try !isOut(left))
        _ = start()
        #expect(try isOut(out) && isOut(left))
    }

    /// Where WebKit really puts the store of a server, and what becomes of the word as the store is used and cleared.
    @Test func theAccountsWebStorageIsInNoBackup() async throws {
        let server = URL(string: "https://backup-\(UUID().uuidString.lowercased()).example")!
        let data = ServerData(server: server)
        let named = data.id.uuidString.lowercased()
        /// The folders of that name below `Library/WebKit`, as WebKit made them.
        func folders() -> [URL] {
            let webKit = URL.libraryDirectory.appending(path: "WebKit")
            let all = FileManager.default.enumerator(at: webKit, includingPropertiesForKeys: nil)
            return (all?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent == named }
        }
        // Nothing there yet: nothing is made for it.
        data.keepWebOutOfBackups()
        #expect(folders().isEmpty)
        do {
            let store = data.web
            let cookie = try #require(HTTPCookie(properties: [.name: "kept", .value: "1", .domain: "backup.example", .path: "/", .expires: Date(timeIntervalSinceNow: 3600)]))
            await store.httpCookieStore.setCookie(cookie)
            try await eventually("WebKit has made the store's folder") { !folders().isEmpty }
            let folder = try #require(folders().first)
            #expect(try !isOut(folder))
            // As at a start of the app.
            _ = AccountPlace(server: server, interface: StartInterface(server: server))
            #expect(try isOut(folder))
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            await store.httpCookieStore.setCookie(cookie)
            // Time for WebKit to write the store anew, which must not take the word from the folder.
            try await Task.sleep(for: .seconds(1))
            #expect(try isOut(folder))
        }
        // Not left behind on the device of the tests.
        try? await WKWebsiteDataStore.remove(forIdentifier: data.id)
    }

    /// With the app's name in the path, as in the simulator, and without.
    @Test func bothLayoutsOfTheStoreAreFoundAndTheDevicesOwnIsLeft() throws {
        let data = ServerData(server: URL(string: "https://backup.example")!)
        let library = URL.temporaryDirectory.appending(path: "library-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: library) }
        let folders = ["WebKit/WebsiteDataStore", "WebKit/\(Bundle.main.bundleIdentifier!)/WebsiteDataStore"].map {
            library.appending(path: "\($0)/\(data.id.uuidString.lowercased())", directoryHint: .isDirectory)
        }
        let local = library.appending(path: "WebKit/WebsiteDataStore/\(LocalPlace.storage.uuidString.lowercased())", directoryHint: .isDirectory)
        for folder in folders + [local] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        data.keepWebOutOfBackups(library: library)
        for folder in folders { #expect(try isOut(folder)) }
        // The pages of the device without an account have no other copy.
        #expect(try !isOut(local))
    }
}

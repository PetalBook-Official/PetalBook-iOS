import Foundation
import Testing
import WebKit
@testable import PetalBook

/// Two builds on one phone can have two servers: a test build, and the app from the App Store in its place.
@MainActor @Suite(.serialized) struct ServerDataTests {
    @Test func aServerHasOneNameHoweverItIsWritten() {
        let id = ServerData(server: URL(string: "https://one.example.com")!).id
        // Never another one: people would be signed out, and their drafts out of sight.
        #expect(id.uuidString == "FDB18C46-4D1C-845D-A7FC-9329E6766163")
        for same in ["https://ONE.example.com", "https://one.example.com/", "https://one.example.com:443", "HTTPS://one.example.com"] {
            #expect(ServerData(server: URL(string: same)!).id == id, "\(same)")
        }
        for other in ["https://two.example.com", "https://one.example.com:8443", "http://one.example.com"] {
            let data = ServerData(server: URL(string: other)!)
            #expect(data.id != id && data.interfaces != ServerData(server: URL(string: "https://one.example.com")!).interfaces, "\(other)")
        }
    }

    /// The app itself, with one server, another, and the first again. Both are on one host, for which the system would
    /// share the cookies.
    @Test func eachServerFindsOnlyItsOwn() async throws {
        func shared() -> [HTTPCookie] { HTTPCookieStorage.shared.cookies ?? [] }
        let others = shared()
        let first = try await TestServer(cookie: "session=one; Path=/; Max-Age=9999; HttpOnly")
        let second = try await TestServer(cookie: "session=two; Path=/; Max-Age=9999; HttpOnly")
        #expect(try await visit(first, "localStorage.setItem('typed', 'text'); " + Self.write) == "text, kept")
        #expect(try await visit(second, Self.read) == "null, ", "nothing of the first")
        #expect(second.heads.first?.contains("session=") == false && !second.heads.joined().contains("session=one"))
        let before = first.heads.count
        #expect(try await visit(first, Self.read) == "text, kept", "all of it again")
        let again = first.heads.dropFirst(before)
        #expect(!again.isEmpty && again.allSatisfy { $0.contains("session=one") }, "signed in from the first request on")
        #expect(Set(shared()) == Set(others), "not where every server would find them")
        for server in [first, second] { try? await WKWebsiteDataStore.remove(forIdentifier: ServerData(server: server.url).id) }
    }

    private static let read = "return localStorage.getItem('typed') + ', ' + (await indexedDB.databases()).map((d) => d.name).filter((n) => n === 'kept').join()"
    private static let write = """
        await new Promise((done, failed) => {
            const open = indexedDB.open('kept', 1)
            open.onupgradeneeded = () => open.result.createObjectStore('things').put('text', 'x')
            open.onsuccess = () => { open.result.close(); done() }
            open.onerror = () => failed(open.error)
        });
        """ + read

    /// A start of the app: its page asks the server something, and then the script runs.
    private func visit(_ server: TestServer, _ script: String) async throws -> String? {
        let shell = Shell.make(server: server.url), web = shell.page.webView
        try await pageLoaded(web)
        _ = try await web.callAsyncJavaScript("await fetch('/api/hello')", contentWorld: .page)
        let answer = try await web.callAsyncJavaScript(script, contentWorld: .page) as? String
        // The next start of this server is signed in only once the web's store has the cookie.
        let store = ServerData(server: server.url).web.httpCookieStore
        try await eventually("the cookie is kept") { await store.allCookies().contains { $0.name == "session" } }
        return answer
    }

    /// At its start the app clears what is of no use from the folder of its interfaces: only from that of its server.
    @Test func fetchedInterfacesAreOfOneServer() throws {
        let mine = URL(string: "http://127.0.0.1:1")!, other = URL(string: "http://127.0.0.1:2")!
        let folders = [mine, other].map { ServerData(server: $0).interfaces }
        defer { folders.forEach { try? FileManager.default.removeItem(at: $0) } }
        for folder in folders { try FileManager.default.createDirectory(at: folder.appending(path: "0.0.1"), withIntermediateDirectories: true) }
        _ = Shell.make(server: mine)
        #expect(folders.map { FileManager.default.fileExists(atPath: $0.appending(path: "0.0.1").path(percentEncoded: false)) } == [false, true])
    }

    @Test func aCookieThatWentIsNotKept() async throws {
        let store = WKWebsiteDataStore.nonPersistent()
        func cookie(_ name: String, _ value: String = "secret") throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.domain: "one.example.com", .path: "/", .name: name, .value: value, .maximumAge: "9999", .version: "1"]))
        }
        let cookies = ServerCookies(store)
        await cookies.ready()
        cookies.storage.setCookie(try cookie("session"))
        cookies.storage.setCookie(try cookie("other"))
        cookies.keep()
        cookies.storage.deleteCookie(try cookie("session"))
        cookies.keep()
        cookies.storage.setCookie(try cookie("other", "renewed"))
        cookies.keep()
        await cookies.isKept()
        let next = ServerCookies(store)
        #expect(!next.isReady && next.storage.cookies == [])
        await next.ready()
        #expect(next.isReady && next.storage.cookies?.map { "\($0.name)=\($0.value)" } == ["other=renewed"])
    }
}

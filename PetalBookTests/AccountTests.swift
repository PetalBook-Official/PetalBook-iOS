import Foundation
import Testing
@testable import PetalBook

/// A keychain in memory that can fail.
final class FakeSecrets: Secrets {
    var items: [String: Data] = [:]
    var isLocked = false
    var refusesWrites = false
    struct Locked: Error {}

    func read(_ name: String) throws -> Data? { if isLocked { throw Locked() }; return items[name] }
    func write(_ name: String, _ data: Data) throws { if isLocked || refusesWrites { throw Locked() }; items[name] = data }
    func delete(_ name: String) throws { if isLocked || refusesWrites { throw Locked() }; items[name] = nil }
}

@MainActor struct AccountTests {
    private let secrets = FakeSecrets()
    private let marker = URL.temporaryDirectory.appending(path: "sign-in-\(UUID().uuidString)/marker")
    private var kept: Credentials { Credentials(secrets: secrets, name: "one", marker: marker) }

    /// A start of the app where `refresh` is what the last one left.
    private func account(_ server: TestServer, refresh: String? = "r1", timeout: TimeInterval = 60) throws -> Account {
        _ = try kept.device()
        if let refresh { try kept.save(.init(id: "d1", name: "iPhone", refresh: refresh)) }
        return Account(server: AppServer(server.url, timeout: timeout), kept: kept)
    }

    private func tokens(_ n: Int, for seconds: Int = 600) -> String {
        #"{"access_token":"a\#(n)","token_type":"Bearer","expires_in":\#(seconds),"refresh_token":"r\#(n)"}"#
    }

    private func refused(_ reason: String?) -> String {
        reason.map { #"{"error":"invalid_grant","petalbook_reason":"\#($0)","copies":"keep"}"# } ?? #"{"error":"invalid_grant"}"#
    }

    private func trouble(_ work: () async throws -> some Any) async -> Account.Trouble? {
        do { _ = try await work(); return nil } catch { return error as? Account.Trouble }
    }

    // MARK: The refresh

    @Test func oneRefreshForAllWhoAsk() async throws {
        let server = try await TestServer(), account = try account(server), body = tokens(2)
        server.set("/oauth/token", .made { _ in (200, "", body) })
        async let one = account.token(), two = account.token(), three = account.token()
        #expect(try await [one, two, three] == ["a2", "a2", "a2"])
        #expect(try await account.token() == "a2")
        #expect(server.asked.filter { $0 == "/oauth/token" }.count == 1)
        let sent = try #require(server.heads.first)
        #expect(sent.hasSuffix("grant_type=refresh_token&refresh_token=r1&client_id=http%3A%2F%2F127.0.0.1%3A\(server.url.port!)%2Foauth%2Fclients%2Fios"))
        #expect(!sent.lowercased().contains("cookie:"))
        #expect(try kept.device()?.refresh == "r2")
    }

    /// Whose it is, and that something was cleared, is said while the server is asked.
    @Test(arguments: [true, false]) func aRefreshChangesTheTokenAlone(_ isTaken: Bool) async throws {
        let server = try await TestServer(), account = try account(server), body = tokens(2), over = refused("expired"), gate = DispatchSemaphore(value: 0)
        try kept.save(.init(id: "d1", name: "iPhone", refresh: "r1", leftover: "u0"))
        server.set("/oauth/token", .late(gate, isTaken ? body : over, isTaken ? 200 : 400))
        let asked = Task { await trouble { try await account.token() } }
        try await eventually("the server is asked") { !server.heads.isEmpty }
        account.cleared("u0")
        account.identify("u1")
        gate.signal()
        #expect(await asked.value == (isTaken ? nil : .ended("expired")))
        #expect(try kept.device() == .init(id: "d1", name: "iPhone", user: "u1", refresh: isTaken ? "r2" : nil, ended: isTaken ? nil : .init(code: "expired", copies: "keep")))
    }

    @Test func aTokenThatIsOldOrRefusedIsRenewed() async throws {
        let server = try await TestServer(), account = try account(server), old = tokens(2, for: 20), new = tokens(3)
        server.set("/oauth/token", .made { $0.contains("refresh_token=r1&") ? (200, "", old) : (200, "", new) })
        #expect(try await account.token() == "a2")
        #expect(try await account.token() == "a3")
        #expect(try await account.token(after: "a2") == "a3")
        #expect(server.asked.count == 2)
    }

    /// The one before is good until the new one is used: so nothing is used that is not kept.
    @Test func aNewTokenThatCannotBeKeptIsNotUsed() async throws {
        let server = try await TestServer(), account = try account(server), body = tokens(2)
        server.set("/oauth/token", .made { _ in (200, "", body) })
        secrets.refusesWrites = true
        #expect(await trouble { try await account.token() } == .offline)
        secrets.refusesWrites = false
        #expect(try kept.device()?.refresh == "r1")
        #expect(try await account.token() == "a2")
    }

    @Test(arguments: ["device_signed_out", "expired", "reuse_detected", "replaced", "account_deleted"])
    func anEndIsTheEnd(_ reason: String) async throws {
        let server = try await TestServer(), account = try account(server), body = refused(reason)
        server.set("/oauth/token", .made { _ in (400, "", body) })
        #expect(await trouble { try await account.token() } == .ended(reason))
        #expect(await trouble { try await account.token() } == .ended(nil))
        #expect(server.asked.count == 1)
        #expect(try kept.device() == .init(id: "d1", name: "iPhone", ended: .init(code: reason, copies: "keep")))
        #expect(try kept.toRevoke().isEmpty)
    }

    /// It works again when the account does, or the app is let in.
    @Test(arguments: ["account_disabled", "app_refused", "something_new"])
    func aRefusalThatMayPassKeepsTheToken(_ reason: String) async throws {
        let server = try await TestServer(), account = try account(server), no = refused(reason), yes = tokens(2)
        server.set("/oauth/token", .made { _ in (400, "", no) })
        #expect(await trouble { try await account.token() } == .ended(reason))
        #expect(try kept.device()?.refresh == "r1")
        server.set("/oauth/token", .made { _ in (200, "", yes) })
        #expect(try await account.token() == "a2")
    }

    /// The server may have been put back to an older state: nothing is deleted for it, and it is asked once in a run of the app.
    @Test func aTokenTheServerDoesNotKnowIsKept() async throws {
        let server = try await TestServer(), account = try account(server), body = refused(nil)
        server.set("/oauth/token", .made { _ in (400, "", body) })
        #expect(await trouble { try await account.token() } == .ended(nil))
        #expect(await trouble { try await account.token() } == .ended(nil))
        #expect(server.asked.count == 1)
        #expect(try kept.device()?.refresh == "r1")
    }

    @Test(arguments: [(500, "{}"), (502, "<html>"), (503, #"{"error":"temporarily_unavailable"}"#), (429, #"{"error":"temporarily_unavailable"}"#),
                      (400, "<html>"), (400, #"{"error":"invalid_request"}"#), (404, #"{"error":"not_found"}"#), (401, "{}"), (302, ""),
                      (200, "<html>Sign in to this network"), (200, #"{"access_token":"a","expires_in":600,"refresh_token":""}"#)])
    func whatSaysNothingOfTheSignInSignsNobodyOut(_ status: Int, _ body: String) async throws {
        let server = try await TestServer(), account = try account(server)
        server.set("/oauth/token", .made { _ in (status, "Location: /elsewhere\r\n", body) })
        #expect(await trouble { try await account.token() } == .offline)
        #expect(server.asked == ["/oauth/token"])
        #expect(try kept.device()?.refresh == "r1")
    }

    @Test(arguments: [true, false]) func noAnswerSignsNobodyOut(_ isLate: Bool) async throws {
        // Where no answer comes, the time it is waited for is short.
        let server = try await TestServer(), account = try account(server, timeout: isLate ? 5 : 60), body = tokens(2)
        server.set("/oauth/token", isLate ? .never : .dropped)
        #expect(await trouble { try await account.token() } == .offline)
        server.set("/oauth/token", .made { _ in (200, "", body) })
        guard isLate else { return #expect(try await account.token() == "a2") }
        // On a busy machine the short time can be over before the answer is there: only then once more.
        try await eventually("the next try gets through") {
            do { return try await account.token() == "a2" } catch Account.Trouble.offline { return false }
        }
    }

    @Test func aLockedKeychainIsNotNobody() async throws {
        let server = try await TestServer(), account = try account(server)
        secrets.isLocked = true
        #expect(await trouble { try await account.token() } == .offline)
        #expect(server.asked.isEmpty)
    }

    @Test func nobody() async throws {
        let server = try await TestServer(), account = try account(server, refresh: nil)
        #expect(await trouble { try await account.token() } == .ended(nil))
        #expect(server.asked.isEmpty)
    }

    // MARK: The page's session

    private static let cookie = "petalbook_session=s1; Path=/; HttpOnly; SameSite=Lax"

    @Test func thePageGetsASession() async throws {
        let server = try await TestServer(cookie: Self.cookie), account = try account(server), body = tokens(2)
        server.set("/oauth/token", .made { _ in (200, "", body) })
        server.set("/api/app/session", .made { $0.contains("Authorization: Bearer a2\r\n") && $0.contains("Content-Type: application/json\r\n") ? (204, "", "") : (400, "", "{}") })
        let cookie = try await account.session()
        #expect(cookie.value == "s1" && cookie.isHTTPOnly)
    }

    @Test func aRefusedAccessTokenIsRenewedOnce() async throws {
        let server = try await TestServer(cookie: Self.cookie), account = try account(server), first = tokens(2), second = tokens(3)
        server.set("/oauth/token", .made { $0.contains("refresh_token=r1&") ? (200, "", first) : (200, "", second) })
        server.set("/api/app/session", .made { $0.contains("Bearer a3") ? (204, "", "") : (401, "", #"{"error":"token_expired"}"#) })
        #expect(try await account.session().value == "s1")
        server.set("/api/app/session", .made { _ in (401, "", #"{"error":"token_expired"}"#) })
        #expect(await trouble { try await account.session() } == .offline)
        #expect(try kept.device()?.refresh == "r3")
    }

    @Test(arguments: [(403, #"{"error":"app_refused"}"#, Account.Trouble.ended("app_refused")), (403, "<html>", .offline), (401, "<html>", .offline),
                      (429, #"{"error":"rate_limited"}"#, .offline), (500, "", .offline), (200, "{}", .offline)])
    func noSession(_ status: Int, _ body: String, _ trouble: Account.Trouble) async throws {
        let server = try await TestServer(cookie: Self.cookie), account = try account(server), good = tokens(2)
        server.set("/oauth/token", .made { _ in (200, "", good) })
        server.set("/api/app/session", .made { _ in (status, "", body) })
        #expect(await self.trouble { try await account.session() } == trouble)
        #expect(try kept.device()?.refresh == "r2")
    }

    // MARK: Signing out, and somebody else

    @Test func signingOutWithoutAConnectionRevokesLater() async throws {
        let server = try await TestServer(), first = try account(server)
        server.set("/oauth/revoke", .dropped)
        try first.signOut()
        await first.revokeWaiting()
        #expect(await trouble { try await first.token() } == .ended(nil))
        #expect(first.device == "d1")
        #expect(try kept.toRevoke() == ["r1"])
        // The next start of the app.
        let next = Account(server: AppServer(server.url, timeout: 60), kept: kept)
        for (status, body) in [(500, "{}"), (429, "{}"), (200, "<html>")] {
            server.set("/oauth/revoke", .made { _ in (status, "", body) })
            await next.revokeWaiting()
            #expect(try kept.toRevoke() == ["r1"])
        }
        server.set("/oauth/revoke", .made { $0.contains("token=r1&") ? (200, "", "{}") : (400, "", "{}") })
        await next.revokeWaiting()
        #expect(try kept.toRevoke().isEmpty)
    }

    @Test func aRefreshThatComesTooLateSignsNobodyIn() async throws {
        let server = try await TestServer(), account = try account(server), body = tokens(2)
        let gate = DispatchSemaphore(value: 0)
        let (came, comes) = AsyncStream.makeStream(of: Void.self)
        server.set("/oauth/token", .made { _ in comes.yield(); gate.wait(); return (200, "", body) })
        async let late = trouble { try await account.token() }
        for await _ in came { break }
        try account.signOut()
        gate.signal()
        #expect(await late == .offline)
        #expect(try kept.device() == .init(id: "d1", name: "iPhone"))
        #expect(try kept.toRevoke() == ["r1"])
    }

    @Test func whoSignsInAgainIsNotTouchedByWhatIsStillToBeRevoked() async throws {
        let server = try await TestServer(), account = try account(server)
        try account.signOut()
        try account.adopt(id: "d1", name: "iPhone", .init(access_token: "b1", refresh_token: "n1", expires_in: 600))
        #expect(try kept.toRevoke() == ["r1"])
        #expect(try await account.token() == "b1")
        server.set("/oauth/revoke", .made { _ in (200, "", "{}") })
        await account.revokeWaiting()
        await account.revokeWaiting()
        #expect(try kept.toRevoke().isEmpty)
        #expect(try kept.device()?.refresh == "n1")
        #expect(server.heads.allSatisfy { !$0.contains("token=n1") })
    }

    @Test func anotherDeviceEndsTheOneBefore() async throws {
        let server = try await TestServer(), account = try account(server)
        try account.adopt(id: "d2", name: "iPhone", .init(access_token: "b1", refresh_token: "n1", expires_in: 600))
        #expect(try kept.device() == .init(id: "d2", name: "iPhone", refresh: "n1", leftover: "d1"))
        #expect(try kept.toRevoke() == ["r1"])
    }

    @Test func whoseDataIsStillHere() async throws {
        let server = try await TestServer(), account = try account(server)
        let tokens = Account.Tokens(access_token: "b1", refresh_token: "n1", expires_in: 600)
        account.identify("u1")
        try account.adopt(id: "d2", name: "", tokens)
        #expect(account.leftover == "u1" && account.user == nil)
        // The same person, as another device.
        account.identify("u1")
        #expect(account.leftover == nil)
        try account.adopt(id: "d3", name: "", tokens)
        account.identify("u2")
        // Not cleared yet when the next one comes.
        try account.adopt(id: "d4", name: "", tokens)
        #expect(account.leftover == "u1")
        account.cleared("u2")
        #expect(account.leftover == "u1")
        account.cleared("u1")
        #expect(account.leftover == nil)
    }

    @Test func theSameDeviceAgainEndsNothing() async throws {
        let server = try await TestServer(), account = try account(server)
        try account.adopt(id: "d1", name: "iPhone", .init(access_token: "b1", refresh_token: "n1", expires_in: 600))
        #expect(try kept.toRevoke().isEmpty)
    }

    // MARK: What is kept

    /// The app was ended between two writes.
    @Test func whatWasCutOffIsFinished() throws {
        _ = try kept.device()
        secrets.items["one.device"] = try JSONEncoder().encode(Credentials.Device(id: "d2", name: "", refresh: "n1", former: "r1"))
        #expect(try kept.device() == .init(id: "d2", name: "", refresh: "n1"))
        #expect(try kept.toRevoke() == ["r1"])
        secrets.items["one.revoke"] = try JSONEncoder().encode(["r1", "n1"])
        #expect(try kept.device() == .init(id: "d2", name: ""))
    }

    /// The keychain outlives an app that is deleted.
    @Test func anAppInstalledAgainStartsSignedOut() throws {
        _ = try kept.device()
        try kept.save(.init(id: "d1", name: "iPhone", refresh: "r1"))
        try FileManager.default.removeItem(at: marker)
        secrets.isLocked = true
        #expect(throws: (any Error).self) { try kept.device() }
        #expect(!FileManager.default.fileExists(atPath: marker.path()))
        secrets.isLocked = false
        #expect(try kept.toRevoke() == ["r1"])
        #expect(try kept.device() == nil)
        #expect(FileManager.default.fileExists(atPath: marker.path()))
    }

    /// The folder came along from a backup, the keychain did not.
    @Test func aNewDeviceFromABackupHasNobody() throws {
        _ = try kept.device()
        secrets.items = [:]
        #expect(try kept.device() == nil)
        #expect(try kept.toRevoke().isEmpty)
    }

    @Test func eachServerHasItsOwn() throws {
        let other = Credentials(secrets: secrets, name: "two", marker: marker)
        _ = try kept.device()
        try kept.save(.init(id: "d1", name: "", refresh: "r1"))
        try kept.signOut()
        #expect(try other.device() == nil)
        #expect(try other.toRevoke().isEmpty)
    }

    @Test func theKeychain() throws {
        let keychain = Keychain(service: "test.\(UUID().uuidString)")
        defer { try? keychain.delete("a") }
        #expect(try keychain.read("a") == nil)
        try keychain.write("a", Data("1".utf8))
        try keychain.write("a", Data("2".utf8))
        #expect(try keychain.read("a") == Data("2".utf8))
        #expect(try keychain.read("b") == nil)
        var found: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychain.service, kSecReturnAttributes: true]
        #expect(SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess)
        let item = try #require(found as? [CFString: Any])
        #expect(item[kSecAttrAccessible] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        try keychain.delete("a")
        try keychain.delete("a")
        #expect(try keychain.read("a") == nil)
    }
}

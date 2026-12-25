import Foundation
import Synchronization
import Testing
import UIKit
@testable import PetalBook

/// The engine in the app. What needs a server runs with `tools/engine/server.mjs` and its address in `ENGINE_SERVER`.
@MainActor @Suite(.serialized) struct EngineTests {
    private static let server = ProcessInfo.processInfo.environment["ENGINE_SERVER"].flatMap(URL.init(string:))
    nonisolated private static var isServed: Bool { ProcessInfo.processInfo.environment["ENGINE_SERVER"] != nil }

    /// A folder of its own, and an account in it. No server listens on port 1.
    @MainActor private final class Place {
        let folder: URL
        var account = Engine.Account(origin: "http://127.0.0.1:1", person: "bo", name: "Bo")
        init() throws { folder = try EngineFolder.prepare(.temporaryDirectory.appending(path: "engine-\(UUID().uuidString)", directoryHint: .isDirectory)) }
        deinit { try? FileManager.default.removeItem(at: folder) }
        var content: [String] { get throws { try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) } }

        func open(changed: @escaping @Sendable () -> Void = {}, token: @escaping @Sendable (Bool) async -> Engine.Token = { _ in .none }) async throws -> Engine {
            try await Engine.open(account, in: folder, device: "A test", token: token, changed: changed)
        }
    }

    /// Something that a test and the engine's threads share.
    private final class Says<Value: Sendable>: Sendable {
        private let value: Mutex<Value>
        init(_ value: Value) { self.value = Mutex(value) }
        var now: Value {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
    }

    /// What `tools/engine/server.mjs` says.
    private struct Sample: Decodable {
        var origin, person, name, space, page, word: String
        var times: Int

        static func get() async throws -> Sample { try JSONDecoder().decode(Sample.self, from: await ask("test")) }
        @discardableResult static func ask(_ path: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: URL(string: path, relativeTo: #require(server))!)
            try #require((response as? HTTPURLResponse)?.statusCode == 200)
            return data
        }
        static func network(_ on: Bool) async throws { try await ask("test/network?on=\(on ? 1 : 0)") }
        /// The app's half of a sign-in.
        static let token: @Sendable (Bool) async -> Engine.Token = { fresh in
            struct Answer: Decodable { var token: String }
            guard let data = try? await ask(fresh ? "test/token?fresh=1" : "test/token"),
                let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return .none }
            return .token(answer.token)
        }
    }

    private func until(_ what: Comment, _ isSo: () throws -> Bool) async throws {
        for _ in 0..<3000 where try !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(try isSo(), what)
    }

    /// Every engine, call and body is gone again.
    private func nothingHeld() async throws { try await until("\(Engine.held) things are held") { Engine.held == 0 } }

    private func failure(_ code: Engine.Failure.Code, _ body: @MainActor () async throws -> Void) async {
        do {
            try await body()
            Issue.record("no failure, not \(code)")
        } catch { #expect((error as? Engine.Failure)?.code == code, "\(error)") }
    }

    @Test func theFolderIsInNoBackup() throws {
        let place = try Place()
        #expect(try place.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // Again, as at every start.
        #expect(try EngineFolder.prepare(place.folder).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func oneEngineForAnAccount() async throws {
        let place = try Place(), engine = try await place.open()
        await failure(.open) { _ = try await place.open() }
        #expect(engine.state == .init(reason: "", spaces: []))
        try await engine.close()
        try await engine.close()
        #expect(engine.state == nil)
        await failure(.closed) { _ = try await engine.handle(.init(path: "/device/api/spaces")) }
        try await place.open().close()
        place.account.origin = "http://example.org"
        await failure(.failed) { _ = try await place.open() }
        try await nothingHeld()
    }

    @Test func requestsAreAnsweredFromTheDevice() async throws {
        let place = try Place(), engine = try await place.open()
        let session = try await engine.handle(.init(path: "/device/api/session", header: ["Accept": "*/*"]))
        #expect(session.status == 200)
        #expect(session.header["Content-Type"]?.hasPrefix("application/json") == true)
        #expect(String(decoding: try await session.body.all(), as: UTF8.self).contains("user"))
        #expect(try await engine.handle(.init(path: "/api/session")).status == 404)
        #expect(try await engine.handle(.init(method: "POST", path: "/device/api/spaces")).status == 403)
        try await engine.close()
        try await nothingHeld()
    }

    @Test func whoIsLetGoHoldsNothing() async throws {
        let place = try Place()
        do {
            let engine = try await place.open()
            // Neither read nor closed.
            _ = try await engine.handle(.init(path: "/device/api/session"))
            let answer = try await engine.handle(.init(path: "/device/api/session"))
            _ = try await answer.body.read(atMost: 1)
            #expect(Engine.held > 0)
        }
        try await nothingHeld()
        try await place.open().close()
        try await nothingHeld()
    }

    @Test func whatTheAppSaysOfItsToken() async throws {
        let place = try Place(), says = Says(Engine.Token.none), changes = Says(0)
        defer { withExtendedLifetime(place) {} }
        let engine = try await place.open(changed: { changes.now += 1 }, token: { _ in says.now })
        await failure(.offline) { _ = try await engine.spaces() }
        says.now = .notNow
        await failure(.notNow) { _ = try await engine.spaces() }
        try await until("locked") { engine.state?.reason == "locked" }
        try await until("told of it") { changes.now > 0 }
        says.now = .ended(.init(code: "token_revoked"))
        do { _ = try await engine.spaces() } catch let failure as Engine.Failure {
            #expect((failure.code, failure.server) == (.ended, "token_revoked"))
        }
        try await engine.close()
        try await nothingHeld()
    }

    @Test func aCallIsCancelled() async throws {
        let place = try Place()
        let engine = try await place.open(token: { _ in
            try? await Task.sleep(for: .seconds(30))
            return .none
        })
        let asking = Task { try await engine.spaces() }
        try await Task.sleep(for: .milliseconds(50))
        // Not only when the token comes.
        let start = ContinuousClock.now
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        // Before it begins, too.
        let late = Task { @MainActor in try await engine.spaces() }
        late.cancel()
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(ContinuousClock.now - start < .seconds(10))
        try await engine.close()
        try await nothingHeld()
    }

    @Test func pausedInTheBackground() async throws {
        let place = try Place(), engine = try await place.open(), center = NotificationCenter.default
        let life = EngineLife(engine)
        for _ in 0..<50 {
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            #expect(engine.state?.reason == "paused")
            #expect(try await engine.handle(.init(path: "/device/api/session")).status == 200)
            await life.pausing?.value
            #expect(engine.state?.reason == "paused")
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            #expect(engine.state?.reason == "")
            // Back before the pause was done.
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            await life.pausing?.value
            #expect(engine.state?.reason == "")
        }
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        try await engine.close()
        try await nothingHeld()
    }

    @Test(.enabled(if: isServed)) func aSpaceIsReadWithoutANetworkAndGoesWithTheSignOut() async throws {
        let sample = try await Sample.get(), place = try Place()
        place.account = .init(origin: sample.origin, person: sample.person, name: sample.name)
        try await Sample.network(true)
        var engine = try await place.open(token: Sample.token)
        let offer = try #require(try await engine.spaces().first { $0.space == sample.space })
        #expect(offer.name == "Garden" && offer.kept.isEmpty && !offer.personal)
        let id = try await engine.keep(sample.space)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        try await engine.syncNow()
        #expect(try await engine.spaces().first { $0.space == sample.space }?.kept == id)

        try await Sample.network(false)
        await failure(.offline) { _ = try await engine.spaces() }
        let page = Engine.Request(path: "/device/api/spaces/\(id)/pages/\(sample.page)")
        func isRead() async throws {
            let answer = try await engine.handle(page)
            #expect(answer.status == 200)
            let text = String(decoding: try await answer.body.all(), as: UTF8.self)
            #expect(text.components(separatedBy: sample.word).count > sample.times)
        }
        try await isRead()
        // A start without a network.
        try await engine.close()
        engine = try await place.open(token: Sample.token)
        try await isRead()

        // Reading is broken off in the middle.
        let answer = try await engine.handle(page), (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let reading = Task.detached {
            while try await answer.body.read(atMost: 10) != nil { begin.yield() }
        }
        for await _ in begun { break }
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        await failure(.closed) { _ = try await answer.body.read() }
        let request = Task { try await engine.handle(page) }
        request.cancel()
        // It may have been there already: then its body goes with it.
        if case .failure(let error) = await request.result { #expect(error is CancellationError) }

        #expect(try !place.content.isEmpty)
        try await engine.signOut()
        #expect(try place.content.isEmpty)
        await failure(.closed) { _ = try await engine.spaces() }
        try await Sample.network(true)
        try await nothingHeld()
    }

    @Test(.enabled(if: isServed)) func whatIsLeftOfAnAccountIsForgotten() async throws {
        let sample = try await Sample.get(), place = try Place()
        place.account = .init(origin: sample.origin, person: sample.person, name: sample.name)
        let says = Says<Engine.Token?>(nil)
        defer { withExtendedLifetime(place) {} }
        let engine = try await place.open(token: { fresh in
            if let answer = says.now { return answer }
            return await Sample.token(fresh)
        })
        let id = try await engine.keep(sample.space)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        await failure(.open) { try await Engine.forget(place.account, in: place.folder) }
        try await engine.drop(id)
        try await until("dropped") { engine.state?.spaces.isEmpty == true }
        _ = try await engine.keep(sample.space)
        try await until("a whole copy") { engine.state?.spaces.first?.state == "ok" }
        // The server has the copies removed with the sign-in.
        says.now = .ended(.init(code: "token_revoked", copies: "remove"))
        try? await engine.syncNow()
        try await until("removed") { engine.state?.spaces.isEmpty == true }
        try await engine.close()
        try await Engine.forget(place.account, in: place.folder)
        #expect(try place.content.isEmpty)
        try await nothingHeld()
    }
}

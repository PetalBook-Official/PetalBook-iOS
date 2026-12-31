import Foundation
import PetalBookEngine
import Synchronization

/// Core's engine for one signed-in person of one server: spaces that are kept on this device, to be read without a
/// network. `openLocal` gives one without an account, for the pages that are on this device alone. What each call does is
/// said where it is made, in Core's `client/phone`; `engine/` makes a C library of it.
///
/// An engine that nobody holds any more closes itself. `close` is for who has to know when that is done.
final class Engine: Sendable {
    struct Account: Sendable {
        /// The server's address, the id of the person there, and what they are called.
        var origin, person, name: String
    }

    /// What the app says when the engine asks for a token.
    enum Token: Sendable {
        case token(String)
        /// It cannot be read before the first unlock after a start of the device. Nothing is concluded from that.
        case notNow
        /// The server refused the sign-in for good. What it said of the copies is acted on, so nothing else may be
        /// passed on as this.
        case ended(End)
        /// There is none now, for any other reason. It is asked for again later.
        case none
    }

    struct End: Sendable, Codable, Equatable {
        var code = "", message = ""
        /// What the server's answer says of the copies, as it stands there. Nothing is the same as "keep".
        var copies = "", remove: [String] = []
    }

    /// A space of the server that may be kept.
    struct Offer: Sendable, Decodable, Equatable {
        var space, name, role: String
        var personal: Bool
        /// About how many bytes the copy takes, without attachments. 0: not known.
        var size: Int64
        /// The id of the copy there is, or "".
        var kept: String
    }

    struct State: Sendable, Decodable, Equatable {
        /// Why nothing is asked of the server: "other_person", "locked", "paused" or "".
        var reason: String
        var spaces: [Space]

        struct Space: Sendable, Decodable, Equatable, Identifiable {
            /// `id` is the space's on this device, `space` the one on the server.
            var id, space, name: String
            var personal: Bool
            /// "making", "ok" or "readonly", and why, or what it waits for. `error` is for a log.
            var state, reason, error: String
            /// So many files of so many are here of a first copy. 0 of 0: not known yet.
            var files, of, unsent: Int
            /// Of those that are not sent, the ones the server does not take; the pages of which both versions were kept; and
            /// the texts kept beside the space that the person was not told of yet.
            var held = 0, conflicts = 0, aside = 0
            /// Milliseconds since 1970, or 0.
            var synced, keptUntil, next: Int64
        }
    }

    enum Event: Int32, Sendable { case inFront, inBackground, networkBack, unlocked, signedInAgain }

    struct Request: Sendable, Encodable {
        var method = "GET"
        /// With the query: `/device/api/…`.
        var path: String
        var header: [String: String] = [:]
    }

    struct Response: Sendable {
        var status: Int
        var header: [String: String]
        var body: Body
    }

    /// The content of an answer, as a stream. One that nobody holds any more is closed.
    final class Body: Sendable {
        private let number: Int64
        fileprivate init(_ number: Int64) { self.number = number }
        deinit { close() }

        /// The next bytes, or nil at the end, which closes the body. So does a task that is cancelled.
        func read(atMost most: Int = 64 << 10) async throws -> Data? {
            let data = try await Library.call { PBRead($0, number, Int64(most)) }
            guard data.isEmpty else { return data }
            close()
            return nil
        }

        func all() async throws -> Data {
            var all = Data()
            while let part = try await read() { all += part }
            return all
        }

        func close() { PBCloseBody(number) }
    }

    struct Failure: Error, Decodable, Equatable {
        enum Code: String, Sendable {
            case notNow = "not_now", otherPerson = "other_person"
            /// There is one engine for an account at a time.
            case open
            /// The engine, or the body, is closed.
            case closed
            case paused, unsent
            /// Signed out, but not every file is deleted yet.
            case left
            case noCopy = "no_copy", diskFull = "disk_full"
            /// The server ended the sign-in, or refused this one thing. `server` is its own code.
            case ended, refused
            /// A newer version of the app saved what is on the device.
            case offline, cancelled, newer, failed
        }

        var code: Code
        /// For a log, never for a person: it may name files and addresses.
        var message: String
        var server: String?

        init(_ code: Code, _ message: String = "") { (self.code, self.message) = (code, message) }

        private enum Key: CodingKey { case code, message, server }
        init(from decoder: any Decoder) throws {
            let from = try decoder.container(keyedBy: Key.self)
            code = Code(rawValue: try from.decode(String.self, forKey: .code)) ?? .failed
            message = try from.decode(String.self, forKey: .message)
            server = try from.decodeIfPresent(String.self, forKey: .server)
        }
    }

    private let number: Int64
    private let isOver = Atomic(false)

    private init(_ number: Int64) { self.number = number }

    deinit {
        guard !isOver.load(ordering: .relaxed) else { return }
        Task.detached { [number] in try? await Self.close(number) }
    }

    private struct Options: Encodable {
        var dir, origin, person, name, device, version, os: String
        var bridge = 1
        var writes, metered: Bool
    }

    /// Opens the account in a folder of `EngineFolder`. No server is asked.
    ///
    /// Both closures are called from any thread, also before this returns, and are held until the engine is closed: they
    /// must not hold the engine. `changed` may be called once more after `close` returned.
    static func open(
        _ account: Account, in folder: URL, device: String, writes: Bool = false, metered: Bool = false,
        token: @escaping @Sendable (_ fresh: Bool) async -> Token, changed: @escaping @Sendable () -> Void = {}
    ) async throws -> Engine {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let options = Options(
            dir: folder.path(percentEncoded: false), origin: account.origin, person: account.person, name: account.name, device: device,
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            os: "\(system.majorVersion).\(system.minorVersion)", writes: writes, metered: metered)
        let number = Library.host(.init(token: token, changed: changed))
        do {
            try await Library.call { PBOpen($0, number, Library.text(options)) }
        } catch {
            Library.leave(number)
            throw error
        }
        return Engine(number)
    }

    /// Opens the pages of this device without an account, or makes them, in a folder of `LocalFolder`. It knows of no server.
    /// Requests, `event`, `pause`, `resume` and `close` are as with an account; it has no `state`, and all else fails.
    ///
    /// `language`: a tag, for the names of the first space and its inbox.
    static func openLocal(in folder: URL, language: String) async throws -> Engine {
        struct LocalOptions: Encodable { var dir, lang: String }
        let options = LocalOptions(dir: folder.path(percentEncoded: false), lang: language)
        let number = Library.host(.init(token: { _ in .none }, changed: {}))
        do {
            try await Library.call { PBOpenLocal($0, number, Library.text(options)) }
        } catch {
            Library.leave(number)
            throw error
        }
        return Engine(number)
    }

    /// Ends all work and closes the files. The next `open` goes on. A second one waits with the first.
    func close() async throws {
        isOver.store(true, ordering: .relaxed)
        try await Self.close(number)
    }

    private static func close(_ number: Int64) async throws {
        defer { Library.leave(number) }
        do {
            try await Library.call(mayStop: false) { PBClose($0, number) }
        } catch let failure as Failure where failure.code == .closed {}
    }

    /// Deletes everything that is kept of the account, and closes the engine. It needs no network, but tells the server when
    /// that answers soon, so `token` still answers meanwhile. After `left` the rest is deleted by the next `open` of any
    /// account, or by `forget`. After any other error nothing was deleted, and the engine goes on.
    ///
    /// `place`: a new folder for `Leaving.export`, outside of the engine's.
    func signOut(_ how: Leaving = .notAsked, to place: URL? = nil) async throws {
        do {
            try await Library.call(mayStop: false) { PBSignOut($0, number, how.rawValue, place?.path(percentEncoded: false) ?? "") }
        } catch let failure as Failure where failure.code != .left { throw failure } catch {
            over()
            throw error
        }
        over()
    }

    private func over() {
        isOver.store(true, ordering: .relaxed)
        Library.leave(number)
    }

    /// What the person wants done with what the server does not have. `notAsked` and `send` fail with `unsent` when there is
    /// some left.
    enum Leaving: String { case notAsked = "", send, export, discard, everything }

    /// `signOut` for an account that is not open.
    static func forget(_ account: Account, in folder: URL, _ how: Leaving = .notAsked, to place: URL? = nil) async throws {
        try await Library.call(mayStop: false) { PBForget($0, folder.path(percentEncoded: false), account.origin, account.person, how.rawValue, place?.path(percentEncoded: false) ?? "") }
    }

    /// The spaces that may be kept. The server is asked.
    func spaces() async throws -> [Offer] { try Library.read(await Library.call { PBSpaces($0, number) }) }

    /// Keeps a space of the server from now on, and answers with its id here. `state` says how far the copy is.
    func keep(_ space: String) async throws -> String {
        String(decoding: try await Library.call { PBKeep($0, number, space) }, as: UTF8.self)
    }

    /// Deletes a copy. `unsent`: it may be the last one of its space, and goes only when `sure` says that the person knows.
    func drop(_ id: String, sure: Bool = false) async throws { try await Library.call { PBDrop($0, number, id, sure ? 1 : 0) } }

    /// Writes what is only on this device of a copy to a new folder outside of the engine's, as files. Nothing is deleted.
    func export(_ id: String, to place: URL) async throws { try await Library.call { PBExport($0, number, id, place.path(percentEncoded: false)) } }

    /// Brings all copies in step now, and returns when that is done.
    func syncNow() async throws { try await Library.call { PBSyncNow($0, number) } }

    /// How things are, from memory; nil once the engine is closed, and without an account.
    var state: State? {
        guard let text = PBState(number) else { return nil }
        defer { PBFree(text) }
        return try? Library.read(Data(bytes: text, count: strlen(text)))
    }

    func event(_ event: Event) { PBEvent(number, event.rawValue) }

    /// Whether the network costs by the byte, as mobile data does: said whenever that changes, and before the `networkBack`
    /// of the same change. The engine decides what waits for it; every request is sent all the same.
    func metered(_ on: Bool) { PBMetered(number, on ? 1 : 0) }

    /// Nothing is asked of the server or written from now on, until `resume`. It returns when what was under way has ended:
    /// then the system may stop the app. What is here can be read meanwhile.
    func pause() async throws {
        event(.inBackground)
        try await quiet()
    }

    /// The second half of `pause`, for who has sent `inBackground`, which holds at once. Cancelled when the engine goes on.
    func quiet() async throws { try await Library.call { PBQuiet($0, number) } }

    /// Goes on. A `pause` that still waits is cancelled.
    func resume() { PBResume(number) }

    /// Answers a request of the web app from what is on the device. `body`: that of the request, as it came.
    func handle(_ request: Request, _ body: Data? = nil) async throws -> Response {
        struct Answer: Decodable { var status: Int, header: [String: String], body: Int64 }
        let answer: Answer = try Library.read(await Library.call { call in
            guard let body else { return PBHandle(call, number, Library.text(request), nil, 0) }
            // One that is empty is a body too.
            var bytes = body.isEmpty ? Data([0]) : body
            bytes.withUnsafeMutableBytes { PBHandle(call, number, Library.text(request), $0.baseAddress, Int64(body.count)) }
        })
        return Response(status: answer.status, header: answer.header, body: Body(answer.body))
    }

    /// How much the library holds for the app: engines, calls, bodies. For tests.
    static var held: Int { Int(PBHeld()) + Library.held }
}

/// The C functions of `engine/lib`, and what waits for their answers. Engines and calls are numbers there, so an answer or a
/// change that comes late finds nobody, and never something that is gone.
private enum Library {
    struct Host: Sendable {
        var token: @Sendable (Bool) async -> Engine.Token
        var changed: @Sendable () -> Void
    }

    private struct Waiting {
        var last: Int64 = 0
        var calls: [Int64: CheckedContinuation<Data, any Error>] = [:]
        var hosts: [Int64: Host] = [:]
    }

    private static let waiting = Mutex(Waiting())

    private static let start: Void = PBStart(
        { call, fault, answer, size in
            // Both are gone when this returns.
            let result: Result<Data, any Error>
            if let fault {
                result = .failure(failure(Data(bytes: fault, count: strlen(fault))))
            } else {
                result = .success(answer.map { Data(bytes: $0, count: Int(size)) } ?? Data())
            }
            waiting.withLock { $0.calls.removeValue(forKey: call) }?.resume(with: result)
        },
        { engine, request, fresh in
            let host = waiting.withLock { $0.hosts[engine] }
            Task.detached { PBTokenAnswer(request, text(TokenAnswer(await host?.token(fresh != 0) ?? .none))) }
        },
        { engine in waiting.withLock { $0.hosts[engine] }?.changed() },
        { request, head in if let head { EngineNetwork.shared.send(request, Data(bytes: head, count: strlen(head))) } },
        { request in EngineNetwork.shared.stop(request) },
        { request in EngineNetwork.shared.more(request) },
        { isError, line in if let line { EngineLog.write(isError != 0, String(cString: line)) } })

    private struct TokenAnswer: Encodable {
        var token: String?, notNow: Bool?, ended: Engine.End?
        init(_ answer: Engine.Token) {
            switch answer {
            case .token(let token): self.token = token
            case .notNow: notNow = true
            case .ended(let end): ended = end
            case .none: break
            }
        }
    }

    static func host(_ host: Host) -> Int64 {
        waiting.withLock {
            $0.last += 1
            $0.hosts[$0.last] = host
            return $0.last
        }
    }

    static func leave(_ engine: Int64) { _ = waiting.withLock { $0.hosts.removeValue(forKey: engine) } }

    static var held: Int { waiting.withLock { $0.calls.count + $0.hosts.count } }

    /// Makes a call and waits for its answer. `mayStop`: it ends early when the task is cancelled.
    @discardableResult
    static func call(mayStop: Bool = true, _ begin: (Int64) -> Void) async throws -> Data {
        _ = start
        let number = waiting.withLock {
            $0.last += 1
            return $0.last
        }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiting.withLock { $0.calls[number] = continuation }
                    begin(number)
                    // The handler below may have run before there was a call to cancel.
                    if mayStop, Task.isCancelled { PBCancel(number) }
                }
            } onCancel: {
                if mayStop { PBCancel(number) }
            }
        } catch let failure as Engine.Failure where failure.code == .cancelled || mayStop && Task.isCancelled {
            throw CancellationError()
        }
    }

    static func text(_ value: some Encodable) -> String {
        // Strings, numbers and lists of them always can be written.
        String(decoding: try! JSONEncoder().encode(value), as: UTF8.self)
    }

    private static func failure(_ data: Data) -> Engine.Failure {
        (try? JSONDecoder().decode(Engine.Failure.self, from: data)) ?? .init(.failed, "an error that cannot be read")
    }

    private struct Name: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Reads what Go writes: its names begin with a capital.
    static func read<Value: Decodable>(_ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom {
            let name = $0.last!.stringValue
            return Name(stringValue: name == "ID" ? "id" : name.prefix(1).lowercased() + name.dropFirst())
        }
        return try decoder.decode(Value.self, from: data)
    }
}

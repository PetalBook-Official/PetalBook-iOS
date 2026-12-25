import UIKit
import WebKit

/// The sign-in between the page, which draws it, and the server: Core's `docs/design/apps.md` §7.2, "Signing in". The page is
/// told what became of what it asked, and never a credential.
@MainActor final class SignIn {
    enum Answer: String { case ok, ended, offline }
    typealias Reply = [String: String]

    /// A sign-in the server has begun.
    private struct Begun {
        let secret, id: String
        let until: ContinuousClock.Instant
        /// The server's answer to its end was stored, and only the page's session is missing.
        var isAdopted = false
        /// Whose sign-in it takes the place of.
        var isOther = false
    }
    private struct Started: Decodable { let secret, attempt: String }
    private struct Finished: Decodable {
        struct Device: Decodable { let id, name: String }
        let device: Device
    }
    private struct Whose: Decodable {
        struct User: Decodable { let id: String }
        let user: User?
    }

    private let server: AppServer
    let account: Account
    private let scheme: AppScheme
    private let sheet: any SignInSheet
    let clearing: Clearing
    /// To the page: `account.changed`.
    var changed: (_ user: String?) -> Void = { _ in }
    /// Texts that are on this device alone, as the page last said. They stay through a sign-out.
    var unsent = 0

    /// The page's. `scheme.attempt` is of the same one.
    private var begun: Begun?
    private var beginning: Task<Result<Begun, Failure>, Never>?
    private var renewing: Task<Answer, Never>?
    private var finishing: Task<Reply, Never>?
    private var leaving: Task<Void, any Error>?
    private var going: Task<Reply, Never>?
    private var wait: Task<Void, Never>?
    /// Why the server let no sign-in begin.
    private var refusal: String?
    /// The server has no sign-in for apps: the page's own session is all there is.
    private var isPlain = false

    struct Failure: Error, Equatable {
        /// The server's word. Nil: it did not answer.
        let code: String?
    }

    init(server: AppServer, account: Account, scheme: AppScheme, sheet: any SignInSheet, clearing: Clearing) {
        self.server = server
        self.account = account
        self.scheme = scheme
        self.sheet = sheet
        self.clearing = clearing
    }

    /// Before the first page of a start: a sign-out that was cut off goes on. Whoever signed in since is not touched.
    func goOn(_ content: WKUserContentController) {
        guard clearing.isUnderWay else { return }
        clearing.prepare(content)
        clearing.clearFiles()
        let isHalf = !clearing.isSignedOut
        if isHalf {
            // The mark stays when the keychain cannot be read yet, and the next start tries again.
            guard (try? account.signOut()) != nil else { return }
            scheme.cookies.isToBeEmptied = true
        }
        Task {
            await scheme.cookies.ready()
            await scheme.cookies.isKept()
            if isHalf { clearing.signedOut() }
            await clearing.clearStored(keepsTab: false)
            clearing.end()
        }
    }

    /// At the start of the app, and whenever it comes to the front.
    func wake() {
        Task {
            await account.revokeWaiting()
            await scheme.cookies.ready()
            planRenewal()
        }
    }

    // MARK: Beginning

    /// `account.signIn`. `again`: the server no longer knows the one that is open.
    func begin(again: Bool = false) async -> Answer {
        if again { drop() }
        switch await open() {
        case .success: return .ok
        case .failure(let failure): return failure.code == nil ? .offline : .ended
        }
    }

    private func drop() {
        begun = nil
        scheme.attempt = nil
    }

    private func open() async -> Result<Begun, Failure> {
        // The server forgot it, and the page's requests said so.
        if begun != nil, scheme.attempt == nil { begun = nil }
        if let begun, begun.until > .now, !begun.isAdopted { return .success(begun) }
        if beginning == nil {
            beginning = Task {
                defer { beginning = nil }
                let result = await start([:], token: nil)
                refusal = nil
                isPlain = false
                switch result {
                case .success(let new):
                    begun = new
                    scheme.attempt = .init(secret: new.secret)
                case .failure(let failure):
                    refusal = failure.code
                    isPlain = failure.code == "not_found"
                }
                return result
            }
        }
        return await beginning!.value
    }

    private func start(_ more: [String: String], token: String?) async -> Result<Begun, Failure> {
        var body = ["client": "ios", "os": "ios", "deviceName": String(UIDevice.current.name.prefix(80))].merging(more) { $1 }
        if token == nil, let device = account.device { body["device"] = device }
        // The server gives it 30 minutes. One that ends while the person types is of no use.
        let until = ContinuousClock.now + .seconds(25 * 60)
        guard let answer = try? await server.post("/api/app/signin", json: body, headers: Self.bearer(token)) else { return .failure(.init(code: nil)) }
        if answer.status == 200, let started = answer.read(Started.self) { return .success(.init(secret: started.secret, id: started.attempt, until: until)) }
        return .failure(Self.failure(answer))
    }

    private static func bearer(_ token: String?) -> [String: String] { token.map { ["Authorization": "Bearer \($0)"] } ?? [:] }

    /// Only a refusal that will stay one has a code.
    private static func failure(_ answer: AppServer.Answer) -> Failure {
        .init(code: (400..<500).contains(answer.status) && answer.status != 429 ? answer.error : nil)
    }

    // MARK: The end of it

    /// `signin.finish`.
    func finish() async -> Reply {
        if let finishing { return await finishing.value }
        let task = Task {
            defer { finishing = nil }
            return await finishOnce()
        }
        finishing = task
        return await task.value
    }

    private func finishOnce() async -> Reply {
        guard var now = begun, let session = scheme.cookies.session, now.isAdopted || scheme.attempt?.session == session.value else {
            if isPlain, scheme.cookies.session != nil { return ["result": "done"] }
            return Self.failed(refusal ?? "signin_expired")
        }
        if !now.isAdopted {
            let end = await take(now, session)
            guard case .success(let isOther) = end else {
                if case .failure(let no) = end { return no.reply }
                return Self.failed(nil)
            }
            guard begun?.secret == now.secret else { return Self.failed("signin_expired") }
            now.isAdopted = true
            now.isOther = isOther
            begun = now
        }
        // Asked for again when this fails: the page keeps the session of the sign-in until it has the other.
        guard let cookie = try? await account.session(), begun?.secret == now.secret else { return Self.failed(nil) }
        await scheme.cookies.replaceSession(cookie)
        drop()
        if now.isOther { await clearing.clearStored(keepsTab: true) }
        planRenewal()
        tell(account.user)
        return ["result": "done"]
    }

    private struct Unfinished: Error { let reply: Reply }

    /// Has the server end the sign-in, and stores what it gives. Whether somebody else was signed in here before.
    private func take(_ of: Begun, _ session: HTTPCookie) async -> Result<Bool, Unfinished> {
        let headers = [AppScheme.signInHeader: of.secret, "Cookie": "\(session.name)=\(session.value)"]
        var answer = try? await server.post("/api/app/signin/finish", headers: headers)
        // It says the same again within a minute, so an answer that was lost is asked for once more.
        if answer == nil || answer!.status >= 500 { answer = try? await server.post("/api/app/signin/finish", headers: headers) }
        guard let answer else { return .failure(.init(reply: Self.failed(nil))) }
        if answer.status == 200, let device = answer.read(Finished.self)?.device, let tokens = answer.read(Account.Tokens.self) {
            let whose = try? await server.get("/api/session", headers: Self.bearer(tokens.access_token))
            let user = whose?.status == 200 ? whose?.read(Whose.self)?.user?.id : nil
            do { return .success(try account.adopt(id: device.id, name: device.name, user: user, tokens)) } catch { return .failure(.init(reply: Self.failed(nil))) }
        }
        if answer.status == 409, answer.error == "signin_unfinished",
           let told = try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any], let needs = told["needs"] as? String {
            // Only what is named: the rest is not for the page.
            var reply: Reply = ["needs": needs]
            for name in ["layer", "termsUrl", "privacyUrl", "version"] { reply[name] = told[name] as? String }
            return .failure(.init(reply: reply))
        }
        let code = Self.failure(answer).code
        return .failure(.init(reply: Self.failed(code == "forbidden" ? "different_account" : code)))
    }

    private static func failed(_ code: String?) -> Reply { code.map { ["result": "failed", "code": $0] } ?? ["result": "failed"] }

    // MARK: Renewing

    /// `account.renew`.
    func renew() async -> Answer {
        if let renewing { return await renewing.value }
        let task = Task {
            defer { renewing = nil }
            return await renewOnce()
        }
        renewing = task
        return await task.value
    }

    /// The page is in a sign-in that is not finished: what is in its cookies is not this account's.
    private var isBetween: Bool { scheme.attempt?.session != nil }

    private func renewOnce() async -> Answer {
        guard !isBetween, leaving == nil else { return .ended }
        do {
            let cookie = try await account.session()
            guard !isBetween, leaving == nil else { return .ended }
            await scheme.cookies.replaceSession(cookie)
            planRenewal()
            return .ok
        } catch {
            guard case .ended = error as? Account.Trouble else { return .offline }
            return .ended
        }
    }

    /// Pictures and streams of events do not ask for a renewal, so the session never gets as old as it may.
    private func planRenewal(after pause: Duration? = nil) {
        wait?.cancel()
        guard account.isSignedIn, let end = scheme.cookies.session?.expiresDate else { return }
        let left = max(0, end.timeIntervalSinceNow), hours = 3600.0
        let due = pause ?? .seconds(left > 8 * hours ? left - 4 * hours : left / 2)
        wait = Task { [weak self] in
            // Counts while the device sleeps.
            try? await Task.sleep(for: max(due, .seconds(60)), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            if isBetween { return planRenewal(after: .seconds(300)) }
            switch await renew() {
            case .ok: break
            case .offline: planRenewal(after: .seconds(300))
            case .ended: tell(nil)
            }
        }
    }

    private func tell(_ user: String?) { Task { changed(user) } }

    // MARK: Signing out

    /// `account.signOut`. In a sign-in that is not finished it ends that alone.
    func signOut() async throws {
        if let leaving { return try await leaving.value }
        going?.cancel()
        sheet.close()
        let task = Task {
            defer { leaving = nil }
            if isBetween, begun?.isAdopted != true { await leaveSignIn() } else { try await leave() }
        }
        leaving = task
        try await task.value
    }

    private func leaveSignIn() async {
        await endPagesSession()
        drop()
        await scheme.cookies.removeSession()
    }

    private func leave() async throws {
        // First what makes it final: from here on a start of the app goes on with it.
        try clearing.begin()
        let hadDevice = account.isSignedIn
        do { try account.signOut() } catch {
            clearing.giveUp()
            throw error
        }
        wait?.cancel()
        // Without a connection the server is told later.
        await Self.atMost(.seconds(5)) { [account] in
            if hadDevice { await account.revokeWaiting() } else { await self.endPagesSession() }
        }
        drop()
        await scheme.cookies.removeAll()
        clearing.signedOut()
        await clearing.clearStored(keepsTab: false)
        clearing.clearFiles()
        clearing.end()
        unsent = 0
        tell(nil)
    }

    /// A session that is not of the device: the server ends it when it is asked with it.
    private func endPagesSession() async {
        guard let session = scheme.cookies.session else { return }
        var headers = ["Cookie": "\(session.name)=\(session.value)", "Origin": server.origin]
        if let secret = scheme.attempt?.secret { headers[AppScheme.signInHeader] = secret }
        await Self.atMost(.seconds(5)) { [server] in _ = try? await server.post("/api/logout", headers: headers) }
    }

    /// The work goes on when the time is over, and nobody waits for it.
    private static func atMost(_ time: Duration, _ work: @escaping @MainActor () async -> Void) async {
        let (ends, end) = AsyncStream.makeStream(of: Void.self)
        Task { await work(); end.finish() }
        let limit = Task { try? await Task.sleep(for: time); end.finish() }
        for await _ in ends {}
        limit.cancel()
    }

    // MARK: A provider, in the system's sheet

    struct Way: Equatable {
        var provider: String
        var address, invite, link, tenant: String?
        /// The person who is signed in proves who they are.
        var isAgain = false
    }

    /// `signin.external` and `account.reauthenticate`. A new one ends the one before.
    func go(_ way: Way) async -> Reply {
        let before = going
        before?.cancel()
        sheet.close()
        let task = Task { () -> Reply in
            _ = await before?.value
            return Task.isCancelled ? Self.canceled : await goOnce(way)
        }
        going = task
        let reply = await task.value
        if going == task { going = nil }
        return reply
    }

    private static let canceled: Reply = ["result": "canceled"]
    private struct Failed: Decodable { let code: String }
    var openLimit = Duration.seconds(5), sheetLimit = Duration.seconds(600)

    private func goOnce(_ way: Way) async -> Reply {
        let ofDevice = way.isAgain || way.link != nil
        var first: Result<Begun, Failure>?
        await Self.atMost(openLimit) {
            let result: Result<Begun, Failure>
            if ofDevice {
                do {
                    let token = try await self.account.token()
                    let more = ["tenant": way.tenant, "link": way.link].compactMapValues { $0 }
                    result = await self.start(more, token: token)
                } catch { result = .failure(.init(code: (error as? Account.Trouble) == .offline ? nil : "unauthenticated")) }
            } else { result = await self.open() }
            first = result
        }
        if Task.isCancelled { return Self.canceled }
        guard case .success(let attempt) = first else {
            if case .failure(let failure) = first { return Self.failed(failure.code) }
            return Self.failed(nil)
        }
        let request = ProviderRequest(server: server, attempt: attempt.id, provider: way.provider, address: way.address, invite: way.invite)
        guard let address = request.url else { return Self.failed(nil) }
        let end = await sheet.show(address, callback: request.callback, for: sheetLimit)
        if Task.isCancelled { return Self.canceled }
        let code: String
        switch end {
        case .closed: return Self.canceled
        case .notOpened: return Self.failed(nil)
        case .late: return Self.failed("expired")
        case .back(let url):
            switch request.read(url) {
            case .failure(let failure): return Self.failed(failure.code)
            case .success(let given): code = given
            }
        }
        // Another one began meanwhile, or the person signed out.
        guard ofDevice || begun?.secret == attempt.secret else { return Self.failed("expired") }
        guard let answer = try? await server.post("/api/app/signin/code", json: ["code": code, "verifier": request.verifier],
                                                  headers: [AppScheme.signInHeader: attempt.secret]) else { return Task.isCancelled ? Self.canceled : Self.failed(nil) }
        guard leaving == nil, !Task.isCancelled else { return Self.canceled }
        guard answer.status == 204 else {
            let code = answer.error == "signin_failed" ? answer.read(Failed.self)?.code : Self.failure(answer).code
            return Self.failed(code == "signin_expired" ? "expired" : code)
        }
        if way.link != nil || way.tenant != nil { return ["result": "signedIn"] }
        guard let cookie = answer.cookies.first(where: Account.isSession) else { return Self.failed(nil) }
        return way.isAgain ? await proved(attempt, cookie) : await entered(attempt, cookie)
    }

    private func entered(_ attempt: Begun, _ cookie: HTTPCookie) async -> Reply {
        guard begun?.secret == attempt.secret else { return Self.failed("expired") }
        scheme.attempt = .init(secret: attempt.secret, session: cookie.value)
        await scheme.cookies.replaceSession(cookie)
        return ["result": "signedIn"]
    }

    /// The same person on the same device. The page keeps its session until there is the new one.
    private func proved(_ attempt: Begun, _ cookie: HTTPCookie) async -> Reply {
        if case .failure(let no) = await take(attempt, cookie) { return Self.failed(no.reply["code"] ?? (no.reply["needs"] != nil ? "signin_unfinished" : nil)) }
        guard let session = try? await account.session(), leaving == nil else { return Self.failed(nil) }
        await scheme.cookies.replaceSession(session)
        planRenewal()
        return ["result": "signedIn"]
    }
}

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
        /// Who came in through Apple's own sheet, and with which session. Another session is of another way in.
        var apple: (session: String, who: Credentials.Apple)?
    }
    /// The server is asked to end a sign-in, and then knows the credential before it no more.
    private struct Ending {
        let of: Begun
        let session: HTTPCookie
        let apple: Credentials.Apple?
        /// Not one in which the person who is signed in proves who they are.
        let isPages: Bool
        /// The account's: a sign-out since is not undone.
        let turn: Int
        /// It says the same again within a minute.
        let until = ContinuousClock.now + .seconds(55)
    }
    private struct Started: Decodable { let secret, attempt: String }
    private struct Finished: Decodable {
        struct Device: Decodable { let id, name: String }
        let device: Device
    }
    private struct Links: Decodable {
        struct Link: Decodable { let id, slug: String; let signin: Bool }
        let links: [Link]
    }
    private struct Whose: Decodable {
        struct User: Decodable {
            let id: String
            let name: String?
        }
        let user: User?
    }

    private let server: AppServer
    let account: Account
    private let scheme: AppScheme
    private let sheet: any SignInSheet
    private let apple: any AppleSheet
    let clearing: Clearing
    /// Of the spaces that are kept on this device. Nil where none are.
    var keeper: EngineKeeper?
    /// The device's sign-in was ended by a sign-out. Also of one that was cut off, at the next start.
    var signedOut: () -> Void = {}
    /// To the page: `account.changed`.
    var changed: (_ user: String?) -> Void = { _ in }
    /// Texts that are on this device alone, as the page last said. They stay through a sign-out.
    var unsent = 0

    /// The page's. `scheme.attempt` is of the same one.
    private var begun: Begun?
    private var beginning: Task<Result<Begun, Failure>, Never>?
    private var renewing: Task<Answer, Never>?
    private var finishing: Task<Reply, Never>?
    private var taking: Task<Result<Void, Unfinished>, Never>?
    /// Its answer did not come. What was stored before may be of no use by now, so this is asked for first.
    private var lost: Ending?
    /// The account's turn for which the data of somebody else was cleared.
    private var clearedTurn: Int?
    private var signingOut: Task<Void, any Error>?
    /// From when on nothing of the person before is taken any more. Before that a sign-out can still be refused.
    private var isLeaving = false
    private var isAskingApple = false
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

    init(server: AppServer, account: Account, scheme: AppScheme, sheet: any SignInSheet, apple: any AppleSheet, clearing: Clearing) {
        self.server = server
        self.account = account
        self.scheme = scheme
        self.sheet = sheet
        self.apple = apple
        self.clearing = clearing
    }

    /// Before the account's page is made: a sign-out that was cut off goes on. Whoever signed in since is not touched, and does
    /// not get what somebody else has left. Without a page, as the pages without an account are shown: all but what only a
    /// page can clear, which waits for the next one.
    func goOn(_ content: WKUserContentController?) {
        guard clearing.isUnderWay else {
            guard let content, let other = account.leftover else { return }
            let prepared = clearing.prepare(content)
            // Nor the files of the one before, also those still on their way.
            if clearedTurn != account.turn {
                scheme.person += 1
                clearing.clearFiles()
            }
            clearedTurn = account.turn
            Task {
                _ = await clearing.clearStored(keepsTab: false)
                guard await clearing.isDone(prepared) else { return }
                clearing.whenWritten { [account] in account.cleared(other) }
            }
            return
        }
        let isHalf = !clearing.isSignedOut, turn = clearing.turn
        // The mark stays when the keychain cannot be read or written yet, and the next start tries again. The person is still
        // signed in until then, and what they type meanwhile is not to go with the rest: nothing is cleared now, and no text
        // that the server does not have is cleared then.
        if isHalf, (try? account.signOut()) == nil { return clearing.spareText() }
        // Whoever signed in since may have typed something.
        let stored = clearing.stored == .everything && !isHalf && !account.isSurelySignedOut ? .butUnsent : clearing.stored
        let prepared = content.flatMap { clearing.prepare($0, stored) }
        clearing.clearFiles()
        if isHalf {
            signedOut()
            scheme.cookies.isToBeEmptied = true
        }
        Task {
            await scheme.cookies.ready()
            await scheme.cookies.isKept()
            if isHalf { clearing.signedOut() }
            _ = await clearing.clearStored(stored, keepsTab: false)
            if content != nil, await clearing.isDone(prepared) { clearing.end(of: turn) }
        }
    }

    /// A sign-out that is under way is over, also one that failed.
    func hasLeft() async { if let signingOut { _ = try? await signingOut.value } }

    /// At the start of the app, and whenever it comes to the front.
    func wake() {
        Task {
            await account.revokeWaiting()
            _ = await settled()
            keeper?.follow()
            await scheme.cookies.ready()
            planRenewal()
            await askApple()
        }
    }

    // MARK: Beginning

    /// `account.signIn`. `again`: the server no longer knows the one that is open.
    /// `refused`: the page stops there, as a session without the app's sign-in could not be finished. A server that has no sign-in
    /// for apps is no refusal: the page goes on by itself.
    func begin(again: Bool = false) async -> Reply {
        if again { drop() }
        switch await open() {
        case .success: return ["result": Answer.ok.rawValue]
        case .failure(let failure):
            guard let code = failure.code else { return ["result": Answer.offline.rawValue] }
            return isPlain ? ["result": Answer.ended.rawValue] : ["result": "refused", "code": code]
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
        guard await settled() else { return Self.failed(nil) }
        guard let now = begun, now.isAdopted || (scheme.cookies.session != nil && scheme.attempt?.session == scheme.cookies.session?.value) else {
            if isPlain, scheme.cookies.session != nil { return ["result": "done"] }
            return Self.failed(refusal ?? "signin_expired")
        }
        if !now.isAdopted, let session = scheme.cookies.session,
           case .failure(let no) = await take(.init(of: now, session: session, apple: now.apple?.session == session.value ? now.apple?.who : nil,
                                                   isPages: true, turn: account.turn)) { return no.reply }
        guard begun?.secret == now.secret else { return Self.failed("signin_expired") }
        // Asked for again when this fails: the page keeps the session of the sign-in until it has the other.
        let turn = account.turn
        guard let cookie = try? await account.session(), begun?.secret == now.secret else { return Self.failed(nil) }
        await show(cookie)
        guard account.turn == turn else { return Self.failed("signin_expired") }
        if begun?.secret == now.secret { drop() }
        if let user = account.user { tell(user) }
        return ["result": "done"]
    }

    /// The page goes on with a session of the account's, and with nothing of somebody else.
    private func show(_ session: HTTPCookie) async {
        // What is still being fetched is for the person before.
        if clearedTurn != account.turn, account.leftover != nil { scheme.person += 1 }
        await scheme.cookies.replaceSession(session)
        let turn = account.turn
        if account.user == nil || keeper != nil && (try? account.kept.device())?.userName == nil, let token = try? await account.token(),
           let answer = try? await server.get("/api/session", headers: Self.bearer(token)), answer.status == 200,
           let user = answer.read(Whose.self)?.user, account.turn == turn { account.identify(user.id, user.name) }
        if account.turn == turn, clearedTurn != turn, let other = account.leftover {
            clearedTurn = turn
            clearing.clearFiles()
            // Else the next start clears it.
            if await clearing.clearStored(keepsTab: true) { clearing.whenWritten { [account] in account.cleared(other) } }
        }
        keeper?.follow()
        planRenewal()
        noteLink()
    }

    /// Asked for once, after a sign-in in Apple's sheet. Nobody waits for it: without it any link to Apple counts.
    private func noteLink() {
        guard !isAskingApple, let mine = account.apple, mine.link == nil else { return }
        let turn = account.turn
        Task {
            guard let link = await links()?.first(where: { $0.slug == mine.provider && $0.signin }) else { return }
            account.note(link: link.id, of: mine, turn: turn)
        }
    }

    /// For the engine: never with a credential that may be of no use by now, as its refusal would look like the end of the
    /// sign-in, and that is acted on.
    func tokenForEngine(of person: String, fresh: Bool) async -> Engine.Token {
        guard await settled() else { return .none }
        let answer = await account.tokenForEngine(of: person, after: fresh ? given : nil)
        if case .token(let token) = answer { given = token }
        if case .ended = answer, taking != nil || lost != nil { return .none }
        return answer
    }
    private var given: String?

    private struct Unfinished: Error { let reply: Reply }

    /// One after the other, and to the end: whoever asked may go, but the server's answer is there only once.
    private func take(_ ending: Ending) async -> Result<Void, Unfinished> {
        while let taking { _ = await taking.value }
        let task = Task {
            defer { taking = nil }
            return await takeOnce(ending)
        }
        taking = task
        return await task.value
    }

    /// Nothing is under way that makes the stored credential useless. Else it must not be tried: its refusal would look like the
    /// end of the sign-in.
    private func settled() async -> Bool {
        while let taking { _ = await taking.value }
        guard let ending = lost else { return true }
        if ending.until > .now { _ = await take(ending) } else { lost = nil }
        return lost == nil
    }

    /// Has the server end the sign-in, and stores what it gives before anything else.
    private func takeOnce(_ ending: Ending) async -> Result<Void, Unfinished> {
        let headers = [AppScheme.signInHeader: ending.of.secret, "Cookie": "\(ending.session.name)=\(ending.session.value)"]
        func ask() async -> AppServer.Answer? {
            guard let answer = try? await server.post("/api/app/signin/finish", headers: headers) else { return nil }
            // Anything but these is of something on the way, or will be another one later.
            let isSaid = answer.status == 200 ? answer.read(Finished.self) != nil : Self.failure(answer).code != nil
            return isSaid ? answer : nil
        }
        var answer = await ask()
        if answer == nil { answer = await ask() }
        lost = nil
        guard let answer else {
            lost = ending
            return .failure(.init(reply: Self.failed(nil)))
        }
        if answer.status == 200, let device = answer.read(Finished.self)?.device, let tokens = answer.read(Account.Tokens.self) {
            let isWanted = !ending.isPages || begun?.secret == ending.of.secret
            // Of the device that is signed in, these are the only tokens that are still good.
            guard account.turn == ending.turn, isWanted || (account.isSignedIn && device.id == account.device) else {
                account.refuse(tokens)
                return .failure(.init(reply: Self.failed("signin_expired")))
            }
            do { try account.adopt(id: device.id, name: device.name, tokens, apple: ending.apple) } catch {
                lost = ending
                return .failure(.init(reply: Self.failed(nil)))
            }
            if ending.isPages, isWanted {
                begun?.isAdopted = true
                scheme.attempt = nil
                scheme.signInSession = nil
            }
            return .success(())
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

    /// No sign-in is being finished: the page is not in the middle of one.
    var isFinished: Bool { finishing == nil && !isBetween }

    /// The page is in a sign-in that is not finished: what is in its cookies is not this account's. Also when the server has
    /// forgotten the sign-in, until the page has another session.
    var isBetween: Bool { scheme.signInSession != nil && scheme.signInSession == scheme.cookies.session?.value }
    /// And the sign-in can still go on.
    private var isEntering: Bool { isBetween && scheme.attempt?.session == scheme.signInSession }

    private func renewOnce() async -> Answer {
        for _ in 0..<2 {
            guard await settled() else { return .offline }
            guard !isEntering, !isLeaving else { return .ended }
            let turn = account.turn
            var trouble = Account.Trouble.offline
            do {
                let cookie = try await account.session()
                guard !isEntering, !isLeaving else { return .ended }
                if account.turn == turn {
                    await show(cookie)
                    return account.turn == turn ? .ok : .ended
                }
            } catch { trouble = error }
            // The person signed in again meanwhile, and what was refused is the credential before it.
            if taking != nil || lost != nil || account.turn != turn { continue }
            if case .ended = trouble { return .ended }
            return .offline
        }
        return .offline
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

    /// `account.signOut`. In a sign-in that is not finished it ends that alone, and takes nothing of what is stored.
    /// `keep`: text stays that no server has, and the page's storage with it. Without it none is there, or none is wanted.
    /// A page that does not say has not asked.
    /// `changes`: what becomes of those in the kept spaces that the server does not have. It is refused while there are some
    /// that nobody was asked about, and nothing has happened then.
    func signOut(keep: Bool? = nil, changes: EngineKeeper.Changes? = nil) async throws {
        if let signingOut { return try await signingOut.value }
        going?.cancel()
        closeSheets()
        let task = Task {
            defer {
                signingOut = nil
                isLeaving = false
            }
            if isBetween {
                isLeaving = true
                return await leaveSignIn()
            }
            let turn = account.turn
            try await keeper?.leave(changes)
            guard account.turn == turn else { throw EngineKeeper.Refusal.failed }
            isLeaving = true
            try await leave(keep.map { $0 ? .nothing : .everything } ?? .butUnsent)
        }
        signingOut = task
        try await task.value
    }

    /// The system's notice.
    func appleTells() { Task { await askApple() } }

    /// Apple says that the person allows the app no more, as they said in the settings of their Apple Account. The device is then
    /// signed out as by the person, but text that no server has stays. Asked when Apple tells it, and whenever the app comes to
    /// the front: it is not told while it does not run.
    func askApple() async {
        guard !isAskingApple, isAtRest, let mine = account.apple else { return }
        isAskingApple = true
        defer { isAskingApple = false }
        // Its link may be noted meanwhile.
        func isStill() -> Bool { isAtRest && account.apple?.user == mine.user && account.apple?.provider == mine.provider }
        guard await apple.isRevoked(mine.user), isStill() else { return }
        // The server may know it by now, and have ended the sign-in. Without its answer it is asked the next time.
        let answer = await renew()
        guard answer != .offline, isStill() else { return }
        if answer == .ok {
            guard let all = await links(), isStill() else { return }
            let link = account.apple?.link
            let isThere = all.contains { $0.slug == mine.provider && $0.signin && (link == nil || $0.id == link) }
            // The person removed Apple in PetalBook, whose server then told Apple. They sign in some other way now, which may
            // be another Apple Account.
            guard isThere else { return account.forgetApple() }
        }
        try? await signOut()
    }

    /// No sign-in or sign-out is under way.
    private var isAtRest: Bool {
        going == nil && signingOut == nil && finishing == nil && taking == nil && !isBetween && (begun.map { $0.until <= .now } ?? true)
    }

    /// Nil: the server did not say.
    private func links() async -> [Links.Link]? {
        guard let session = scheme.cookies.session,
              let answer = try? await server.get("/api/account/links", headers: ["Cookie": "\(session.name)=\(session.value)"]), answer.status == 200 else { return nil }
        return answer.read(Links.self)?.links
    }

    private func leaveSignIn() async {
        let end = endOfPagesSession()
        // First, so that an end of it that is under way is not taken.
        drop()
        await scheme.cookies.removeSession()
        await Self.atMost(.seconds(2)) { await end() }
        Task { _ = await settled() }
    }

    private func leave(_ stored: Clearing.Stored) async throws {
        // First what makes it final: from here on a start of the app goes on with it.
        try clearing.begin(stored)
        let end = account.isSignedIn ? account.revokeWaiting : endOfPagesSession()
        do { try account.signOut() } catch {
            clearing.giveUp()
            throw error
        }
        signedOut()
        wait?.cancel()
        drop()
        scheme.person += 1
        // Asked for before anything is cleared, but this device does not wait for the server.
        let told = Task { await end() }
        await scheme.cookies.removeAll()
        clearing.signedOut()
        let isCleared = await clearing.clearStored(stored, keepsTab: false)
        clearing.clearFiles()
        // Else the mark stays, and the next start clears it.
        if isCleared { clearing.end() }
        unsent = 0
        await Self.atMost(.seconds(2)) { await told.value }
        tell(nil)
        // A sign-in whose end the server did not get to say is one too many now.
        Task { _ = await settled() }
    }

    /// A session that is not of the device: the server ends it when it is asked with it.
    private func endOfPagesSession() -> @MainActor () async -> Void {
        guard let session = scheme.cookies.session else { return {} }
        var headers = ["Cookie": "\(session.name)=\(session.value)", "Origin": server.origin]
        if let secret = scheme.attempt?.secret { headers[AppScheme.signInHeader] = secret }
        return { [server, headers] in _ = try? await server.post("/api/logout", headers: headers) }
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
        /// The server takes the answer of Apple's own sheet for it.
        var isNative = false
    }

    private func closeSheets() {
        sheet.close()
        apple.close()
    }

    /// `signin.external` and `account.reauthenticate`. A new one ends the one before.
    func go(_ way: Way) async -> Reply {
        let before = going
        before?.cancel()
        closeSheets()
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
        var turn = account.turn
        var first: Result<Begun, Failure>?
        await Self.atMost(openLimit) {
            let result: Result<Begun, Failure>
            if ofDevice {
                do {
                    guard await self.settled() else { throw Account.Trouble.offline }
                    let token = try await self.account.token()
                    // Only now: a sign-in whose answer was lost may just have been stored.
                    turn = self.account.turn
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
        // The server may have forgotten the attempt, and what it shows then looks like any page the person closes. The next
        // way in begins another, unless somebody is already in this one.
        func giveUp(evenEntered: Bool = false) {
            if !ofDevice, begun?.secret == attempt.secret, evenEntered || scheme.attempt?.session == nil { drop() }
        }
        var given: AppleAnswer?
        if way.isNative, way.tenant == nil {
            let end = await apple.show(nonce: AppleAnswer.nonce(attempt.secret), for: sheetLimit)
            if Task.isCancelled { return Self.canceled }
            switch end {
            case .closed:
                giveUp()
                return Self.canceled
            case .late:
                giveUp()
                return Self.failed("expired")
            // Nothing was sent yet: Apple's page in the other sheet asks the same.
            case .notOpened: break
            case .back(var answer):
                answer.name = account.appleName(answer.name, of: answer.user)
                given = answer
            }
        }
        let path: String, body: [String: String]
        if let given {
            path = "/api/app/signin/apple"
            body = ["provider": way.provider, "identityToken": given.token, "code": given.code, "name": given.name, "invite": way.invite].compactMapValues { $0 }
        } else {
            let request = ProviderRequest(server: server, attempt: attempt.id, provider: way.provider, address: way.address, invite: way.invite)
            guard let address = request.url else { return Self.failed(nil) }
            let end = await sheet.show(address, callback: request.callback, for: sheetLimit)
            if Task.isCancelled { return Self.canceled }
            switch end {
            case .closed:
                giveUp()
                return Self.canceled
            case .notOpened: return Self.failed(nil)
            case .late:
                giveUp()
                return Self.failed("expired")
            case .back(let url):
                switch request.read(url) {
                case .failure(let failure):
                    if failure.code == "expired" { giveUp(evenEntered: true) }
                    return Self.failed(failure.code)
                case .success(let code):
                    path = "/api/app/signin/code"
                    body = ["code": code, "verifier": request.verifier]
                }
            }
        }
        // Another one began meanwhile, or the person signed out.
        guard ofDevice || begun?.secret == attempt.secret else { return Self.failed("expired") }
        guard let answer = try? await server.post(path, json: body, headers: [AppScheme.signInHeader: attempt.secret]) else {
            return Task.isCancelled ? Self.canceled : Self.failed(nil)
        }
        guard !isLeaving, !Task.isCancelled else { return Self.canceled }
        guard answer.status == 204 else {
            let code = answer.error == "signin_failed" ? answer.read(Failed.self)?.code : Self.failure(answer).code
            guard code == "signin_expired" else { return Self.failed(code) }
            giveUp(evenEntered: true)
            return Self.failed("expired")
        }
        if let given { account.forgetAppleName(of: given.user) }
        if way.link != nil || way.tenant != nil { return ["result": "signedIn"] }
        guard let cookie = answer.cookies.first(where: Account.isSession) else { return Self.failed(nil) }
        let who = given.map { Credentials.Apple(provider: way.provider, user: $0.user) }
        return way.isAgain ? await proved(attempt, cookie, who, turn) : await entered(attempt, cookie, who)
    }

    private func entered(_ attempt: Begun, _ cookie: HTTPCookie, _ who: Credentials.Apple?) async -> Reply {
        guard begun?.secret == attempt.secret else { return Self.failed("expired") }
        begun?.apple = who.map { (session: cookie.value, who: $0) }
        scheme.attempt = .init(secret: attempt.secret, session: cookie.value)
        scheme.signInSession = cookie.value
        await scheme.cookies.replaceSession(cookie)
        return ["result": "signedIn"]
    }

    /// The same person on the same device. The page keeps its session until there is the new one.
    private func proved(_ attempt: Begun, _ cookie: HTTPCookie, _ who: Credentials.Apple?, _ turn: Int) async -> Reply {
        if case .failure(let no) = await take(.init(of: attempt, session: cookie, apple: who, isPages: false, turn: turn)) {
            return Self.failed(no.reply["code"] ?? (no.reply["needs"] != nil ? "signin_unfinished" : nil))
        }
        let turn = account.turn
        guard let session = try? await account.session(), !isLeaving, account.turn == turn else { return Task.isCancelled ? Self.canceled : Self.failed(nil) }
        await show(session)
        return ["result": "signedIn"]
    }
}

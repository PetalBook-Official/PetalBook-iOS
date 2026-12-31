import Foundation

/// Who is signed in to the server on this device: Core's `docs/api.md`, "The sign-in of an app". The page never sees any of it.
@MainActor final class Account {
    enum Trouble: Error, Equatable {
        /// No answer of the server's, or none that says anything of the sign-in. Nobody is signed out for it.
        case offline
        /// Sign in again. Without a reason the server does not know the token.
        case ended(String?)
    }

    struct Tokens: Decodable, Equatable {
        let access_token: String
        let refresh_token: String
        let expires_in: Double
    }

    /// Those after which the token is of no use. Any other keeps it: the account or the app may be let in again.
    private static let final: Set = ["device_signed_out", "expired", "reuse_detected", "replaced", "account_deleted"]

    private let server: AppServer
    let kept: Credentials
    private var access: (token: String, until: ContinuousClock.Instant)?
    private var refreshing: Task<Result<String, Trouble>, Never>?
    private var revoking: Task<Void, Never>?
    /// Another sign-in, or none: what was asked for the one before is not taken any more.
    private(set) var turn = 0
    /// Somebody else is signed in now, or nobody.
    var moved: () -> Void = {}
    /// A sign-in of another device than the one before, which was `person`'s: whose it is comes with `identified`.
    var doubted: (_ person: String) -> Void = { _ in }
    var identified: (_ user: String) -> Void = { _ in }
    /// The server does not know this one. It is kept, and tried again at the next start.
    private var unknown: String?

    init(server: AppServer, kept: Credentials) {
        self.server = server
        self.kept = kept
    }

    /// The id the server has for this device, also after its sign-in ended.
    var device: String? { try? kept.device()?.id }
    var user: String? { try? kept.device()?.user }
    /// Whose stored data is still to be cleared, as somebody else signed in.
    var leftover: String? { try? kept.device()?.leftover }
    /// Also when the server has ended the sign-in since.
    var apple: Credentials.Apple? { try? kept.device()?.apple }
    /// What whoever is signed in is called. Nil: nobody is.
    var signedInName: String? {
        guard let device = try? kept.device(), device.refresh != nil else { return nil }
        return device.userName ?? ""
    }
    var isSignedIn: Bool { (try? kept.device())?.refresh != nil }

    // MARK: The access token

    /// Good for some time yet. `refused`: one the server did not take.
    func token(after refused: String? = nil) async throws(Trouble) -> String {
        if let access, access.token != refused, access.until > .now { return access.token }
        if refreshing == nil {
            let mine = turn
            refreshing = Task {
                let result = await refresh(mine)
                if turn == mine { refreshing = nil }
                return result
            }
        }
        return try await refreshing!.value.get()
    }

    private func refresh(_ mine: Int) async -> Result<String, Trouble> {
        let found: Credentials.Device?
        // Not readable, as before the first unlock, is not "nobody".
        do { found = try kept.device() } catch { return .failure(.offline) }
        guard let refresh = found?.refresh, refresh != unknown else { return .failure(.ended(nil)) }
        let form = [("grant_type", "refresh_token"), ("refresh_token", refresh), ("client_id", server.client)]
        guard let answer = try? await server.post("/oauth/token", form: form), turn == mine else { return .failure(.offline) }
        if answer.status == 200, let tokens = answer.read(Tokens.self), !tokens.refresh_token.isEmpty, !tokens.access_token.isEmpty {
            // The new one first: the one before is good only until the new one is used.
            do { try change(to: tokens.refresh_token) } catch { return .failure(.offline) }
            take(tokens)
            Task { await revokeWaiting() }
            return .success(tokens.access_token)
        }
        guard answer.status == 400, answer.error == "invalid_grant" else { return .failure(.offline) }
        let reason = answer.read(Refusal.self)?.petalbook_reason
        access = nil
        if let reason, Self.final.contains(reason) {
            try? change(to: nil, ended: end(answer, reason))
            moved()
        } else if reason == nil {
            unknown = refresh
        }
        lastEnd = reason.map { end(answer, $0) }
        return .failure(.ended(reason))
    }

    /// What the last refusal of the token said of the copies. Nil: nothing may be concluded from it.
    private(set) var lastEnd: Engine.End?

    private func end(_ answer: AppServer.Answer, _ reason: String) -> Engine.End {
        let said = answer.read(Refusal.self)
        return .init(code: reason, copies: said?.copies ?? "", remove: said?.remove ?? [])
    }

    /// For the engine of this person. Nothing is said of a sign-in that is another one by now.
    func tokenForEngine(of person: String, after refused: String?) async -> Engine.Token {
        let device: Credentials.Device?
        do { device = try kept.device() } catch { return .notNow }
        guard let device, device.user == person else { return .none }
        guard device.refresh != nil else { return device.ended.map { .ended($0) } ?? .none }
        let mine = turn
        do {
            let token = try await token(after: refused)
            return turn == mine && user == person ? .token(token) : .none
        } catch {
            guard case .ended(.some) = error, turn == mine, let lastEnd else { return .none }
            return .ended(lastEnd)
        }
    }

    /// The token alone: whose it is, and that something was cleared, may have been noted while the server was asked.
    private func change(to refresh: String?, ended: Engine.End? = nil) throws {
        guard var device = try kept.device() else { return }
        device.refresh = refresh
        device.ended = ended
        try kept.save(device)
    }

    private struct Refusal: Decodable {
        let petalbook_reason, copies: String?
        let remove: [String]?
    }

    private func take(_ tokens: Tokens) {
        // A little less, for the way to the server.
        access = (tokens.access_token, .now + .seconds(max(0, tokens.expires_in - 30)))
    }

    // MARK: The page's session

    /// A new session for the page, for its cookies.
    func session() async throws(Trouble) -> HTTPCookie {
        var refused: String?
        for _ in 0..<2 {
            let mine = turn
            let token = try await token(after: refused)
            guard let answer = try? await server.post("/api/app/session", headers: ["Authorization": "Bearer \(token)"]), turn == mine else { throw .offline }
            if answer.status == 204, let cookie = answer.cookies.first(where: Self.isSession) { return cookie }
            if answer.status == 403, answer.error == "app_refused" {
                access = nil
                throw .ended("app_refused")
            }
            // Whether the sign-in is over is the refresh's to say.
            guard answer.status == 401, answer.error?.hasPrefix("token_") == true else { throw .offline }
            refused = token
        }
        throw .offline
    }

    static func isSession(_ cookie: HTTPCookie) -> Bool { ["petalbook_session", "__Host-petalbook_session"].contains(cookie.name) }

    // MARK: Another sign-in, or none

    /// The end of a sign-in. The one before on this device ends, unless it is the same device that signed in again: the server
    /// gives one id to one person only. Stored before anything is asked with it.
    func adopt(id: String, name: String, _ tokens: Tokens, apple: Credentials.Apple? = nil) throws {
        let before = try kept.device(), isSame = before?.id == id
        try kept.save(.init(id: id, name: name, user: isSame ? before?.user : nil, userName: isSame ? before?.userName : nil, refresh: tokens.refresh_token,
                            former: isSame ? nil : before?.refresh, leftover: before?.leftover ?? (isSame ? nil : before.map { $0.user ?? $0.id }), apple: apple))
        // Before anybody hears of the new one.
        if let before, !isSame { doubted(before.user ?? before.id) }
        changeTurn()
        take(tokens)
        Task { await revokeWaiting() }
    }

    /// Whose sign-in this is. The same person can come back as another device.
    func identify(_ user: String, _ name: String? = nil) {
        guard var device = try? kept.device() else { return }
        device.user = user
        device.userName = name ?? device.userName
        if device.leftover == user { device.leftover = nil }
        try? kept.save(device)
        identified(user)
    }

    /// Which link at the server it is of. `turn`: of the sign-in that was asked about.
    func note(link: String, of apple: Credentials.Apple, turn: Int) {
        guard turn == self.turn, var device = try? kept.device(), device.apple == apple else { return }
        device.apple?.link = link
        try? kept.save(device)
    }

    /// The name to send for who came out of Apple's sheet: the one it gave now, or one that the server did not take before.
    func appleName(_ given: String?, of user: String) -> String? {
        guard let given else { return try? kept.appleName(of: user) }
        try? kept.keep(appleName: given, of: user)
        return given
    }

    func forgetAppleName(of user: String) { try? kept.keep(appleName: nil, of: user) }

    /// The sign-in no longer hangs on Apple.
    func forgetApple() {
        guard var device = try? kept.device() else { return }
        device.apple = nil
        try? kept.save(device)
    }

    /// Nothing of `whose` is stored here any more.
    func cleared(_ whose: String) {
        guard var device = try? kept.device(), device.leftover == whose else { return }
        device.leftover = nil
        try? kept.save(device)
    }

    /// The end of a sign-in that came too late: the server is told to forget it.
    func refuse(_ tokens: Tokens) {
        try? kept.revokeLater(tokens.refresh_token)
        Task { await revokeWaiting() }
    }

    /// That nobody has signed in since the last sign-out, for sure. Not where that cannot be read, nor where a sign-in is over
    /// that the server ended.
    var isSurelySignedOut: Bool {
        do {
            let device = try kept.device()
            return device?.refresh == nil && device?.ended == nil
        } catch { return false }
    }

    /// Nobody is signed in here from now on, with a connection or without. `revokeWaiting` tells the server.
    func signOut() throws {
        try kept.signOut()
        changeTurn()
    }

    private func changeTurn() {
        turn += 1
        refreshing = nil
        access = nil
        unknown = nil
        moved()
    }

    /// Tells the server of the sign-ins that ended here. Those it was not told of stay for the next time.
    func revokeWaiting() async {
        if let revoking { return await revoking.value }
        // Over before anybody who waits goes on: who asks once more then gets another try.
        let task = Task {
            defer { revoking = nil }
            while let token = try? kept.toRevoke().first {
                let form = [("token", token), ("token_type_hint", "refresh_token"), ("client_id", server.client)]
                // It answers 200 for a token it does not know too.
                guard let answer = try? await server.post("/oauth/revoke", form: form), answer.status == 200,
                      (try? JSONSerialization.jsonObject(with: answer.body)) is [String: Any],
                      (try? kept.revoked(token)) != nil else { break }
            }
        }
        revoking = task
        await task.value
    }
}

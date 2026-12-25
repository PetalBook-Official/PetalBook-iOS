import AuthenticationServices
import CryptoKit
import UIKit

/// How the system's sheet ended.
enum SheetEnd: Equatable { case back(URL), closed, notOpened, late }

@MainActor protocol SignInSheet: AnyObject {
    func show(_ url: URL, callback: URL, for limit: Duration) async -> SheetEnd
    func close()
}

/// `ASWebAuthenticationSession`, with an https address to come back to: no other app can claim it.
@MainActor final class SystemSheet: NSObject, SignInSheet, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var end: (@MainActor @Sendable (SheetEnd) -> Void)?
    var window: () -> UIWindow? = { nil }

    func show(_ url: URL, callback: URL, for limit: Duration) async -> SheetEnd {
        close()
        guard window() != nil, let host = callback.host() else { return .notOpened }
        var late: Task<Void, Never>?
        let result = await withCheckedContinuation { (done: CheckedContinuation<SheetEnd, Never>) in
            var isOver = false
            let end: @MainActor @Sendable (SheetEnd) -> Void = { result in
                guard !isOver else { return }
                isOver = true
                done.resume(returning: result)
            }
            self.end = end
            let session = ASWebAuthenticationSession(url: url, callback: .https(host: host, path: callback.path())) { @Sendable back, error in
                let closed = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                Task { @MainActor in end(back.map(SheetEnd.back) ?? (closed ? .closed : .notOpened)) }
            }
            session.presentationContextProvider = self
            self.session = session
            guard session.start() else { return end(.notOpened) }
            late = Task {
                try? await Task.sleep(for: limit, clock: .continuous)
                guard !Task.isCancelled else { return }
                end(.late)
                session.cancel()
            }
        }
        late?.cancel()
        return result
    }

    func close() {
        end?(.closed)
        end = nil
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window() ?? ASPresentationAnchor() }
}

/// One question to a provider, and what its answer has to be: `docs/api.md`, "A provider, in an app".
struct ProviderRequest {
    let verifier = Self.random(), state = Self.random()
    let callback: URL
    let url: URL?
    private let origin: String

    @MainActor init(server: AppServer, attempt: String, provider: String, address: String?, invite: String?) {
        origin = server.origin
        let back = "\(server.origin)/app/callback/ios"
        callback = URL(string: back)!
        let challenge = Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))
        var all = [("response_type", "code"), ("client_id", server.client), ("redirect_uri", back), ("code_challenge", challenge),
                   ("code_challenge_method", "S256"), ("resource", "\(server.origin)/api/app"), ("state", state), ("attempt", attempt), ("provider", provider)]
        if let address { all.append(("login_hint", address)) }
        if let invite { all.append(("invite", invite)) }
        url = URL(string: "\(server.origin)/oauth/authorize?\(AppServer.form(all))")
    }

    /// The code, or why there is none. An answer that is not to this question has no reason.
    func read(_ answer: URL) -> Result<String, SignIn.Failure> {
        let unknown = Result<String, SignIn.Failure>.failure(.init(code: nil))
        guard let parts = URLComponents(url: answer, resolvingAgainstBaseURL: false), let asked = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == asked.scheme, parts.host == asked.host, parts.port == asked.port, parts.path == asked.path else { return unknown }
        func only(_ name: String) -> String? {
            let all = (parts.queryItems ?? []).filter { $0.name == name }
            return all.count == 1 ? all[0].value : nil
        }
        guard only("iss") == origin else { return unknown }
        let error = only("error")
        guard let given = only("state") else {
            // The server no longer knows the sign-in, and so not its state.
            return error == "expired" ? .failure(.init(code: "expired")) : unknown
        }
        // Compared as digests, so the time says nothing of the state.
        guard SHA256.hash(data: Data(given.utf8)) == SHA256.hash(data: Data(state.utf8)) else { return unknown }
        if let error { return .failure(.init(code: error)) }
        return only("code").map { .success($0) } ?? unknown
    }

    private static func random() -> String {
        base64(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}

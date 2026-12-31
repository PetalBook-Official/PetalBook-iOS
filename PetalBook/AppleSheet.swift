import AuthenticationServices
import CryptoKit
import UIKit

/// What Apple says of a person, for the server alone: `docs/apple-sign-in.md`.
struct AppleAnswer: Equatable {
    /// Apple's name for the person, always the same one.
    let user: String
    let token, code: String
    /// Only at the first time, and only when the person gives it.
    var name: String?
}

/// How Apple's sheet ended. `notOpened`: also when the device has no Apple Account, or this build may not ask.
enum AppleEnd: Equatable { case back(AppleAnswer), closed, notOpened, late }

@MainActor protocol AppleSheet: AnyObject {
    func show(nonce: String, for limit: Duration) async -> AppleEnd
    func close()
    /// The person took back what they had allowed the app. Not when Apple says nothing, or does not know the person.
    func isRevoked(_ user: String) async -> Bool
}

/// `ASAuthorizationController`, for Sign in with Apple and nothing else.
@MainActor final class SystemAppleSheet: NSObject, AppleSheet, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var controller: ASAuthorizationController?
    private var waiting: CheckedContinuation<AppleEnd, Never>?
    var window: () -> UIWindow? = { nil }

    func show(nonce: String, for limit: Duration) async -> AppleEnd {
        close()
        guard window() != nil else { return .notOpened }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = nonce
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        let late = Task {
            try? await Task.sleep(for: limit, clock: .continuous)
            guard !Task.isCancelled, controller === self.controller else { return }
            end(.late)
            controller.cancel()
        }
        let result = await withCheckedContinuation { (done: CheckedContinuation<AppleEnd, Never>) in
            waiting = done
            self.controller = controller
            controller.performRequests()
        }
        late.cancel()
        return result
    }

    func close() {
        let open = controller
        end(.closed)
        open?.cancel()
    }

    /// Once: what the system says after it, as of a sheet that was canceled here, is of none that is open.
    private func end(_ result: AppleEnd) {
        controller = nil
        waiting?.resume(returning: result)
        waiting = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard controller === self.controller else { return }
        end((authorization.credential as? ASAuthorizationAppleIDCredential).flatMap { AppleAnswer($0) }.map(AppleEnd.back) ?? .notOpened)
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        guard controller === self.controller else { return }
        end((error as? ASAuthorizationError)?.code == .canceled ? .closed : .notOpened)
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window() ?? ASPresentationAnchor() }

    func isRevoked(_ user: String) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: user) { @Sendable state, _ in done.resume(returning: state == .revoked) }
        }
    }
}

extension AppleAnswer {
    init?(_ credential: ASAuthorizationAppleIDCredential) {
        guard let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        self.init(user: credential.user, token: token, code: code, name: Self.text(credential.fullName))
    }

    /// In the order the person's language has it.
    static func text(_ name: PersonNameComponents?) -> String? {
        let text = name?.formatted().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Ties Apple's answer to one sign-in: made from its secret, which the server has too. Core's `docs/api.md`.
    static func nonce(_ secret: String) -> String {
        SHA256.hash(data: Data("petalbook-apple-nonce:\(secret)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

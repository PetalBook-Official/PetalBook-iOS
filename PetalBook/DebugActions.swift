#if DEBUG
import UIKit
import UserNotifications
import WebKit

/// Test aid of Debug builds: hold the app's icon and choose "End web process" to
/// see what is left of the page after the system reclaims its process.
@MainActor enum DebugActions {
    static weak var webView: WKWebView?

    static func start(_ application: UIApplication) {
        DebugEdgeTouch.installIfAsked()
        DebugDriver.startIfAsked()
        DebugPush.startIfAsked()
        application.shortcutItems = [UIApplicationShortcutItem(type: "end-web-process", localizedTitle: "End web process")]
    }
}

/// For `tools/push/simulator.mjs`, which pushes to the simulator. `-PBPushKeys` puts made-up keys where the extension reads
/// them and allows notices without a question; `-PBPushReport YES` prints what the system shows. The app has no pages then.
@MainActor enum DebugPush {
    static var isAsked: Bool { ["PBPushKeys", "PBPushReport"].contains { UserDefaults.standard.object(forKey: $0) != nil } }

    static func startIfAsked() {
        guard isAsked else { return }
        if let text = UserDefaults.standard.string(forKey: "PBPushKeys") {
            let kept = PushKeys.data(text).flatMap(PushKeys.init(bytes:)).map { (try? PushStore.ofBundle()?.write($0)) != nil } ?? false
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge, .provisional]) { @Sendable allowed, _ in
                print("PBPUSH keys \(kept) allowed \(allowed)")
                fflush(stdout)
            }
        }
        if UserDefaults.standard.bool(forKey: "PBPushReport") {
            UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable all in
                let list = all.map { ["title": $0.request.content.title, "body": $0.request.content.body, "category": $0.request.content.categoryIdentifier,
                                      "n": $0.request.content.userInfo["n"] as? String ?? ""] }
                print("PBPUSH shown \(String(decoding: (try? JSONSerialization.data(withJSONObject: list)) ?? Data(), as: UTF8.self))")
                fflush(stdout)
            }
        }
    }
}

/// Runs the scripts of `tools/engine/accept.mjs` in the page, one after another, and says what they gave. `-PBDriver` is the
/// address of the test server, on this Mac only.
@MainActor enum DebugDriver {
    static func startIfAsked() {
        guard let text = UserDefaults.standard.string(forKey: "PBDriver"), let url = URL(string: text), url.host() == "127.0.0.1" else { return }
        struct Asked: Decodable { let id: Int, script: String }
        struct Said: Encodable { let id: Int, value: String?, error: String? }
        Task {
            while true {
                guard let (data, _) = try? await URLSession.shared.data(from: url.appending(path: "next")),
                      let asked = try? JSONDecoder().decode(Asked.self, from: data) else {
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                while DebugActions.webView?.isLoading != false { try? await Task.sleep(for: .milliseconds(20)) }
                Task {
                    var said: Said
                    do {
                        let value = try await DebugActions.webView?.callAsyncJavaScript("return JSON.stringify(await (async () => {\(asked.script)})())", contentWorld: .page)
                        said = Said(id: asked.id, value: value as? String, error: nil)
                    } catch { said = Said(id: asked.id, value: nil, error: "\(error as NSError)") }
                    var request = URLRequest(url: url.appending(path: "said"))
                    request.httpMethod = "POST"
                    request.httpBody = try? JSONEncoder().encode(said)
                    _ = try? await URLSession.shared.data(for: request)
                }
            }
        }
    }
}

final class DebugSceneDelegate: NSObject, UIWindowSceneDelegate {
    static func endWebProcess(of webView: WKWebView) -> Bool {
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard webView.responds(to: end) else { return false }
        webView.perform(end)
        return true
    }

    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        DebugActions.webView.map(Self.endWebProcess) ?? false
    }
}
#endif

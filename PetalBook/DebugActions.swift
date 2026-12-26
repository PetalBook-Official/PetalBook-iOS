#if DEBUG
import UIKit
import WebKit

/// Test aid of Debug builds: hold the app's icon and choose "End web process" to
/// see what is left of the page after the system reclaims its process.
final class DebugActions: NSObject, UIApplicationDelegate {
    static weak var webView: WKWebView?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        DebugEdgeTouch.installIfAsked()
        DebugDriver.startIfAsked()
        application.shortcutItems = [UIApplicationShortcutItem(type: "end-web-process", localizedTitle: "End web process")]
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = DebugSceneDelegate.self
        return configuration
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

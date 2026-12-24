#if DEBUG
import UIKit
import WebKit

/// Test aid of Debug builds: hold the app's icon and choose "End web process" to
/// see what is left of the page after the system reclaims its process.
final class DebugActions: NSObject, UIApplicationDelegate {
    static weak var webView: WKWebView?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        DebugEdgeTouch.installIfAsked()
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

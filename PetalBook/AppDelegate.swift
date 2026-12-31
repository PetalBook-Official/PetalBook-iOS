import UIKit

/// What iOS says to the app that no page or scene hears: the address for pushed notices, and the silent ones.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Of the running app. Nil: no notices are pushed to it.
    @MainActor static var pushing: Pushing?
    @MainActor static var notices: any PushNotices = SystemPushNotices()
    /// The account's page is in front, past the sign-in.
    @MainActor static var isPageUp: (() -> Bool)?
    /// A push has come with the app in front. True: the account's page is up and was told, and nothing is shown.
    @MainActor static var tellsPage: (() -> Bool)?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG
        DebugActions.start(application)
        #endif
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Self.pushing?.registered(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        // 3000: the app is not signed for them.
        let error = error as NSError
        Self.pushing?.failed(isForGood: error.domain == NSCocoaErrorDomain && error.code == 3000)
    }

    /// The silent push: what was read elsewhere is taken away, also before there is a page. Called whatever it held.
    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any],
                     fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        guard let read = Pushed.read(info) else { return done(.noData) }
        nonisolated(unsafe) let done = done
        Task { @MainActor in
            await Pushing.takeAway(read, from: Self.notices)
            done(.newData)
        }
    }

    #if DEBUG
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = DebugSceneDelegate.self
        return configuration
    }
    #endif
}

import SwiftUI

@main
struct PetalBookApp: App {
    #if DEBUG
    @UIApplicationDelegateAdaptor(DebugActions.self) private var debugActions
    #endif
    @State private var page = WebPageModel(origin: Origin.current)

    var body: some Scene {
        WindowGroup {
            WebScreen(page: page)
        }
    }
}

import SwiftUI

@main
struct PetalBookApp: App {
    #if DEBUG
    @UIApplicationDelegateAdaptor(DebugActions.self) private var debugActions
    #endif
    @State private var page = WebPageModel.packaged()

    var body: some Scene {
        WindowGroup {
            WebScreen(page: page)
        }
    }
}

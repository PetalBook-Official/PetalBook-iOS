import SwiftUI

@main
struct PetalBookApp: App {
    #if DEBUG
    @UIApplicationDelegateAdaptor(DebugActions.self) private var debugActions
    #endif
    @State private var shell = Shell.make()

    var body: some Scene {
        WindowGroup {
            ShellView(page: shell.page, controller: shell)
        }
        .commands {
            CommandGroup(before: .sidebar) {
                Button("Back") { shell.page.back() }
                    .keyboardShortcut("[")
            }
        }
    }
}

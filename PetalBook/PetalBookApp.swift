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
                BackCommand(shell: shell)
            }
        }
    }
}

/// A view of its own, so that its name changes with the language.
private struct BackCommand: View {
    let shell: ShellController
    @AppStorage(Words.key) private var language: String?

    var body: some View {
        let _ = language
        Button(String(localized: "Back", bundle: Words.bundle)) { shell.goBack() }
            .keyboardShortcut("[")
    }
}

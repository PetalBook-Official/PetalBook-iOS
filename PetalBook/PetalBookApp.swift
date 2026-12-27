import SwiftUI

@main
struct PetalBookApp: App {
    #if DEBUG
    @UIApplicationDelegateAdaptor(DebugActions.self) private var debugActions
    #endif
    @State private var places = Places()

    var body: some Scene {
        WindowGroup {
            PlaceView(places: places)
        }
        .commands {
            CommandGroup(before: .sidebar) {
                BackCommand(places: places)
            }
        }
    }
}

/// The page of the place that is shown. Another place has another page, and nothing of the one before.
private struct PlaceView: View {
    let places: Places

    var body: some View {
        ShellView(page: places.shell.page, controller: places.shell).id(ObjectIdentifier(places.shell))
    }
}

/// A view of its own, so that its name changes with the language.
private struct BackCommand: View {
    let places: Places
    @AppStorage(Words.key) private var language: String?

    var body: some View {
        let _ = language
        Button(String(localized: "Back", bundle: Words.bundle)) { places.shell.goBack() }
            .keyboardShortcut("[")
    }
}

import SwiftUI
import UserNotifications

@main
struct PetalBookApp: App {
    #if DEBUG
    @UIApplicationDelegateAdaptor(DebugActions.self) private var debugActions
    #endif
    /// Made here and not in `init`: that runs before there is a `UIApplication`, and SwiftUI makes this one only once there
    /// is. What has gestures, as the web view, must not be older than the application.
    @State private var places = Places()
    /// The system does not hold it.
    private let taps: NoticeTaps
    private let tapped: TappedNotice

    init() {
        // What was fetched to be sent in an earlier run is not needed any more.
        SendFolder.sweep(.temporaryDirectory, now: nil)
        let tapped = TappedNotice(), taps = NoticeTaps { place, path in tapped.take(place, path) }
        UNUserNotificationCenter.current().delegate = taps
        self.tapped = tapped
        self.taps = taps
    }

    var body: some Scene {
        WindowGroup {
            PlaceView(places: places)
                .onAppear {
                    tapped.lead { [weak places = places] kind, path in
                        guard let places else { return }
                        Task { await places.follow(path, in: kind) }
                    }
                }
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

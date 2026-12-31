import SwiftUI
import UserNotifications

@main
struct PetalBookApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Made here and not in `init`: that runs before there is a `UIApplication`, and SwiftUI makes this one only once there
    /// is. What has gestures, as the web view, must not be older than the application.
    @State private var places = PetalBookApp.placesAtLaunch()
    /// The system does not hold it.
    private let taps: NoticeTaps
    private let tapped: TappedNotice

    init() {
        // What was fetched to be sent in an earlier run is not needed any more.
        SendFolder.sweep(.temporaryDirectory, now: nil)
        // Before anything is scheduled: a reminder has one of them.
        PushCategories.register()
        let tapped = TappedNotice()
        let taps = NoticeTaps(isTold: { AppDelegate.tellsPage?() ?? false }) { place, path in tapped.take(place, path) }
        UNUserNotificationCenter.current().delegate = taps
        self.tapped = tapped
        self.taps = taps
    }

    /// The places of the app as it starts. None where it only hosts the unit tests: the place used last would be open beside
    /// them, with what is left on the device. Only a Debug build looks.
    static func placesAtLaunch() -> Places? {
        #if DEBUG
        // Set by XCTest in the process that it puts the tests into, not in an app that a UI test drives.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return nil }
        // Nobody is signed in then, and what `DebugPush` puts in would be destroyed.
        if DebugPush.isAsked { return nil }
        #endif
        let places = Places(push: PushParts.system())
        AppDelegate.pushing = places.pushing
        AppDelegate.tellsPage = { [weak places] in places?.tellsOfNews() ?? false }
        return places
    }

    var body: some Scene {
        WindowGroup {
            if let places {
                PlaceView(places: places)
                    .onAppear {
                        tapped.lead { [weak places = places] kind, path in
                            guard let places else { return }
                            Task { await places.follow(path, in: kind) }
                        }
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
    let places: Places?
    @AppStorage(Words.key) private var language: String?

    var body: some View {
        let _ = language
        Button(String(localized: "Back", bundle: Words.bundle)) { places?.shell.goBack() }
            .keyboardShortcut("[")
    }
}

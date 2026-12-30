import SwiftUI

/// What is on this device was saved by a newer version of the app, so this one does not open it: nothing of it is changed,
/// and only an update of the app helps (Core's docs/design/apps.md, "Files of another version of the app").
@MainActor @Observable final class NewerData {
    var isSo = false
}

/// Says that in place of the page. No button tries again. The other place opens as always, so there is one that goes there.
struct NewerDataView: View {
    let controller: ShellController

    var body: some View {
        ContentUnavailableView {
            Label("A newer version of the app saved what is on this device. Update the app to open it.", systemImage: "arrow.down.app")
        } actions: {
            if let other {
                Button(other == .local ? "Open Pages on This Device" : "Go to Account") {
                    Task { try? await controller.bridge.places?.open(other, at: nil) }
                }
                .tint(Color(Look.shared.color(\.accent)))
            }
        }
        .background(Color(Look.shared.color(\.ground)))
        .environment(\.locale, Words.locale)
    }

    /// The account always opens. The pages of this device are offered once there are some.
    private var other: PlaceKind? {
        guard controller.bridge.hasPlaces, let places = controller.bridge.places else { return nil }
        if controller.bridge.place == .local { return .account }
        return places.hasLocalPages ? .local : nil
    }
}

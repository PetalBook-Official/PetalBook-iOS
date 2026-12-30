import SwiftUI

/// What is on this device was saved by a newer version of the app, so this one does not open it: nothing of it is changed,
/// and only an update of the app helps (Core's docs/design/apps.md, "Files of another version of the app").
@MainActor @Observable final class NewerData {
    var isSo = false
}

/// Says that in place of the page. No button tries again. The other place opens as always, so there is one that goes there.
struct NewerDataView: View {
    let controller: ShellController

    @State private var isOpening = false

    var body: some View {
        GeometryReader { space in
            // It scrolls where the letters are large.
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "arrow.down.app")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("A newer version of the app saved what is on this device. Update the app to open it.")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    if let other {
                        Button(other == .local ? "Open Pages on This Device" : "Go to Account") { open(other) }
                            .disabled(isOpening)
                            .tint(Color(Look.shared.color(\.accent)))
                    }
                }
                .padding(.horizontal, 32)
                // Lines that can be read in a wide window.
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
        .background(Color(Look.shared.color(\.ground)))
        .environment(\.locale, Words.locale)
    }

    /// A place that does not open is said, and the button can be pressed again.
    private func open(_ kind: PlaceKind) {
        isOpening = true
        Task {
            defer { isOpening = false }
            do { try await controller.bridge.places?.open(kind, at: nil) } catch { controller.tell(Places.notOpened(error)) }
        }
    }

    /// The account always opens. The pages of this device are offered once there are some.
    private var other: PlaceKind? {
        guard controller.bridge.hasPlaces, let places = controller.bridge.places else { return nil }
        if controller.bridge.place == .local { return .account }
        return places.hasLocalPages ? .local : nil
    }
}

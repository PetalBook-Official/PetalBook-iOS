import SwiftUI

/// What is on this device was saved by a newer version of the app, so this one does not open it: nothing of it is changed,
/// and only an update of the app helps (Core's docs/design/apps.md, "Files of another version of the app").
@MainActor @Observable final class NewerData {
    var isSo = false
}

/// Says that in place of the page. No button tries again. The other place opens as always, so there is one that goes there,
/// and who is signed in can sign out and leave it all on the device: the page, which offers that too, is covered.
struct NewerDataView: View {
    let controller: ShellController

    /// A button was pressed, and what it asked for is under way.
    @State private var isBusy = false
    @State private var isAsking = false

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
                            .disabled(isBusy)
                            .tint(Color(Look.shared.color(\.accent)))
                    }
                    // The account's page alone has a sign-in: the pages of this device have nobody to sign out.
                    if controller.bridge.signIn != nil {
                        Button("Sign out") { isAsking = true }
                            .disabled(isBusy)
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
        .alert("You can also sign out, and it stays on this device.", isPresented: $isAsking) {
            Button("Cancel", role: .cancel) {}
            Button("Keep it and sign out") { signOut() }
        }
        .environment(\.locale, Words.locale)
    }

    /// A place that does not open is said, and the button can be pressed again.
    private func open(_ kind: PlaceKind) {
        isBusy = true
        Task {
            defer { isBusy = false }
            do { try await controller.bridge.places?.open(kind, at: nil) } catch { controller.tell(Places.notOpened(error)) }
        }
    }

    /// `changes: 'leave'`. The page is covered and cannot be asked whether it has text that no server has, and a newer version
    /// may keep it where this one does not look: what the page stored stays.
    private func signOut() {
        isBusy = true
        Task {
            defer { isBusy = false }
            do { try await controller.bridge.signIn?.signOut(keep: true, changes: .leave) } catch {
                controller.tell(String(localized: "That did not work", bundle: Words.bundle))
            }
        }
    }

    /// The account always opens. The pages of this device are offered once there are some.
    private var other: PlaceKind? {
        guard controller.bridge.hasPlaces, let places = controller.bridge.places else { return nil }
        if controller.bridge.place == .local { return .account }
        return places.hasLocalPages ? .local : nil
    }
}

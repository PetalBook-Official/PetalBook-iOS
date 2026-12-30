import Foundation
import SwiftUI
import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The screen that says a newer version of the app saved what is on this device.
extension EngineTests {
    @MainActor @Suite(.serialized) struct NewerScreenTests {
        /// In the app's language, which the pages it loads may set at any time.
        private static var message: String { String(localized: "A newer version of the app saved what is on this device. Update the app to open it.", bundle: Words.bundle) }
        private static var toDevice: String { String(localized: "Open Pages on This Device", bundle: Words.bundle) }

        /// The app's places, shown as the app shows them.
        @MainActor private final class Screen {
            let folder = URL.temporaryDirectory.appending(path: "newer-\(UUID().uuidString)", directoryHint: .isDirectory)
            let name = "newer-\(UUID().uuidString)"
            let places: Places
            private var window: UIWindow?

            /// SwiftUI says nothing of its views to a screen reader that is not there. This is the switch with which the system's
            /// tools for interface tests have it say them.
            /// What it was before is answered.
            static func readsScreens(_ isOn: Int32) throws -> Int32 {
                typealias Get = @convention(c) () -> Int32
                typealias Set = @convention(c) (Int32) -> Void
                let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
                let was = unsafeBitCast(try #require(dlsym(library, "_AXSAutomationEnabled")), to: Get.self)()
                unsafeBitCast(try #require(dlsym(library, "_AXSSetAutomationEnabled")), to: Set.self)(isOn)
                return was
            }
            private var didRead: Int32 = 0

            init() throws {
                let kept = URL.temporaryDirectory.appending(path: "reminders-\(name)", directoryHint: .isDirectory)
                places = Places(server: URL(string: "http://127.0.0.1:1")!, defaults: UserDefaults(suiteName: name)!, folder: folder,
                                localStore: .nonPersistent(), reminders: Reminders(folder: kept, notices: FakeNotices()))
                didRead = try Self.readsScreens(1)
            }

            /// Shows the place there is now.
            func show() throws {
                let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
                let window = self.window ?? UIWindow(windowScene: scene)
                window.rootViewController = UIHostingController(rootView: ShellView(page: places.shell.page, controller: places.shell))
                // Not the key window: other tests wait for the keyboard in theirs.
                window.isHidden = false
                self.window = window
            }

            var alert: UIAlertController? { window?.rootViewController?.presentedViewController as? UIAlertController }

            /// What a screen reader finds, from the top.
            var elements: [NSObject] {
                var found: [NSObject] = []
                func look(_ object: NSObject) {
                    if object.accessibilityElementsHidden || (object as? UIView)?.isHidden == true { return }
                    if object.isAccessibilityElement { return found.append(object) }
                    let inside = object.accessibilityElements?.compactMap { $0 as? NSObject }
                        ?? (object.accessibilityElementCount() != NSNotFound && object.accessibilityElementCount() > 0
                            ? (0..<object.accessibilityElementCount()).compactMap { object.accessibilityElement(at: $0) as? NSObject }
                            : (object as? UIView)?.subviews ?? [])
                    inside.forEach(look)
                }
                if let window { look(window) }
                return found
            }
            var said: [String] { elements.compactMap(\.accessibilityLabel) }
            func button(_ label: String) -> NSObject? { elements.first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) } }

            func end() async {
                _ = try? Self.readsScreens(didRead)
                await places.close()
                window?.isHidden = true
                window = nil
                UserDefaults.standard.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: folder)
            }
        }

        private func until(_ what: Comment, _ isSo: () -> Bool) async throws {
            for _ in 0..<750 where !isSo() { try await Task.sleep(for: .milliseconds(20)) }
            try #require(isSo(), what)
        }

        /// With a screen of its own, which is taken down also when the test fails.
        private func withScreen(_ body: (Screen) async throws -> Void) async throws {
            let screen = try Screen()
            do { try await body(screen) } catch {
                await screen.end()
                throw error
            }
            await screen.end()
        }

        /// The pages of the device, once used and left again.
        private func use(_ screen: Screen) async throws {
            try await screen.places.open(.local)
            try await until("the pages of the device are shown") { screen.places.shown == .local }
            try await screen.places.open(.account)
            try await until("the account's page is shown") { screen.places.shown == .account }
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func itSaysOneThingAndHasNoButtonWhereThereIsNoOtherPlace() async throws {
            try await withScreen { screen in
                try screen.show()
                try #require(screen.places.shell.newer).isSo = true
                try await until("the message is read") { screen.said == [Self.message] }
            }
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func itHasTheButtonToTheOtherPlace() async throws {
            try await withScreen { screen in
                try await use(screen)
                try screen.show()
                try #require(screen.places.shell.newer).isSo = true
                try await until("the message and the button") { screen.said == [Self.message, Self.toDevice] }
                // 16 points under the message.
                let text = try #require(screen.elements.first { $0.accessibilityLabel == Self.message })
                let button = try #require(screen.button(Self.toDevice))
                #expect(abs(button.accessibilityFrame.minY - text.accessibilityFrame.maxY - 16) < 1, "\(text.accessibilityFrame) \(button.accessibilityFrame)")
                try #require(screen.button(Self.toDevice)?.accessibilityActivate() == true)
                try await until("the other place is shown") { screen.places.shown == .local }
                #expect(screen.alert == nil)
            }
        }

        /// The other place does not open: the person hears that, and can try again.
        @Test(.enabled(if: LocalKeeper.isOn)) func aButtonThatCannotOpenSaysSoAndWorksAgain() async throws {
            try await withScreen { screen in
                // What is there is taken for pages that were used, and does not open: a folder where the database is to be.
                try FileManager.default.createDirectory(at: screen.folder.appending(path: "local.db"), withIntermediateDirectories: true)
                try screen.show()
                try #require(screen.places.shell.newer).isSo = true
                try await until("the button") { screen.button(Self.toDevice) != nil }
                for _ in 0..<2 {
                    try #require(screen.button(Self.toDevice)?.accessibilityActivate() == true)
                    try await until("a notice") { screen.alert != nil }
                    let alert = try #require(screen.alert)
                    #expect(alert.message == Places.notOpened(Engine.Failure(.failed)))
                    #expect(screen.places.shown == .account)
                    alert.dismiss(animated: false)
                    try await until("the notice is gone") { screen.alert == nil }
                    try await until("the button can be pressed") { screen.button(Self.toDevice)?.accessibilityTraits.contains(.notEnabled) == false }
                }
            }
        }

        /// A notice that was tapped asks no page: the app says why nothing comes.
        @Test(.enabled(if: LocalKeeper.isOn)) func aNoticeOfAPlaceOfANewerAppSaysWhy() async throws {
            try await withScreen { screen in
                let before = LocalKeeper(folder: screen.folder)
                _ = try await before.ready()
                await before.close()
                try setVersion(99, in: screen.folder)
                try screen.show()
                await screen.places.follow("/", in: .local)
                try await until("a notice") { screen.alert != nil }
                #expect(screen.alert?.message == Places.notOpened(Engine.Failure(.newer)))
                #expect(screen.places.shown == .account)
                screen.alert?.dismiss(animated: false)
                try await until("the notice is gone") { screen.alert == nil }
            }
        }

        @Test func theReasonIsSaidWhereItIsKnown() {
            let language = UserDefaults.standard.string(forKey: Words.key)
            UserDefaults.standard.set("en", forKey: Words.key)
            defer { UserDefaults.standard.set(language, forKey: Words.key) }
            let full = "This could not be opened: there is no space left on this device."
            #expect(Places.notOpened(Engine.Failure(.diskFull)) == full)
            #expect(Places.notOpened(CocoaError(.fileWriteOutOfSpace)) == full)
            #expect(Places.notOpened(Engine.Failure(.failed)) == "This could not be opened. Try again.")
            // The other place too may be of a newer version: trying again would not help.
            #expect(Places.notOpened(Engine.Failure(.newer)) == "A newer version of the app saved what is on this device. Update the app to open it.")
        }
    }
}

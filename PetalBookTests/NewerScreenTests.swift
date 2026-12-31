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
        private static var toAccount: String { String(localized: "Go to Account", bundle: Words.bundle) }
        private static var signOut: String { String(localized: "Sign out", bundle: Words.bundle) }
        private static var yes: String { String(localized: "Keep it and sign out", bundle: Words.bundle) }

        /// The app's places, shown as the app shows them.
        @MainActor private final class Screen {
            let folder = URL.temporaryDirectory.appending(path: "newer-\(UUID().uuidString)", directoryHint: .isDirectory)
            let name = "newer-\(UUID().uuidString)"
            let places: Places
            private var window: UIWindow?
            /// What a test signed in to and made, which goes with it.
            var account: Account?, made: [URL] = []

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
                                localStore: .nonPersistent(), reminders: Reminders(folder: kept, notices: FakeNotices()),
                                // A sign-out empties this: not the folder in which other tests have theirs.
                                temporary: folder.appending(path: "temporary", directoryHint: .isDirectory))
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

            /// Each look at whoever is signed in says anew whether what is here is of a newer version.
            func looked() async { _ = await places.shell.bridge.signIn?.keeper?.ready() }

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
                try? account?.signOut()
                await places.close()
                // A sign-out stays noted for some seconds, and the next one would go on with it.
                try? FileManager.default.removeItem(at: ServerData(server: URL(string: "http://127.0.0.1:1")!).signingOut)
                for folder in made { try? FileManager.default.removeItem(at: folder) }
                window?.isHidden = true
                window = nil
                UserDefaults.standard.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: folder)
            }
        }

        private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ isSo: () -> Bool) async throws {
            try await eventually(what, at: place) { isSo() }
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
                await screen.looked()
                try #require(screen.places.shell.newer).isSo = true
                try await until("the message and the way out") { screen.said == [Self.message, Self.signOut] }
            }
        }

        @Test(.enabled(if: LocalKeeper.isOn)) func itHasTheButtonToTheOtherPlace() async throws {
            try await withScreen { screen in
                try await use(screen)
                try screen.show()
                await screen.looked()
                try #require(screen.places.shell.newer).isSo = true
                try await until("the message and the button") { screen.said == [Self.message, Self.toDevice, Self.signOut] }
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
                await screen.looked()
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

        /// A tap on a notice that starts the app is followed before its window is there.
        @Test(.enabled(if: LocalKeeper.isOn)) func whatIsToldBeforeTheWindowIsThereIsShownInIt() async throws {
            try await withScreen { screen in
                let before = LocalKeeper(folder: screen.folder)
                _ = try await before.ready()
                await before.close()
                try setVersion(99, in: screen.folder)
                await screen.places.follow("/", in: .local)
                // Longer than it takes to give up.
                try await Task.sleep(for: .milliseconds(300))
                try screen.show()
                try await until("a notice") { screen.alert != nil }
                #expect(screen.alert?.message == Places.notOpened(Engine.Failure(.newer)))
                screen.alert?.dismiss(animated: false)
                try await until("the notice is gone") { screen.alert == nil }
            }
        }

        /// The pages of this device have nobody to sign out.
        @Test(.enabled(if: LocalKeeper.isOn)) func thePagesOfThisDeviceHaveNobodyToSignOut() async throws {
            try await withScreen { screen in
                try await screen.places.open(.local)
                try await until("the pages of the device are shown") { screen.places.shown == .local }
                try screen.show()
                await screen.looked()
                try #require(screen.places.shell.newer).isSo = true
                try await until("the message and the way to the account") { screen.said == [Self.message, Self.toAccount] }
            }
        }

        /// Somebody is signed in, and what is kept of them is of a newer version: a real database, made so.
        private func signIn(_ screen: Screen) async throws -> SignIn {
            try screen.show()
            let signIn = try #require(screen.places.shell.bridge.signIn), keeper = try #require(signIn.keeper)
            // The look at whoever is signed in, of the start, is over.
            _ = await keeper.ready()
            let person = "u-\(UUID().uuidString)", folder = try EngineFolder.prepare(EngineFolder.standard)
            func content() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) }
            let before = try content()
            let engine = try await Engine.open(.init(origin: "http://127.0.0.1:1", person: person, name: ""), in: folder, device: "A test", writes: true, metered: false,
                                               token: { _ in .none }, changed: {})
            try await engine.close()
            for made in try content().subtracting(before) {
                screen.made.append(folder.appending(path: made))
                try setVersion(99, in: folder.appending(path: made))
            }
            try #require(!screen.made.isEmpty)
            // The first look makes the mark without which a sign-in is taken for one of an app that was deleted.
            _ = try signIn.account.kept.device()
            try signIn.account.kept.save(.init(id: "d", name: "A test", user: person, refresh: "r-\(person)"))
            screen.account = signIn.account
            keeper.follow()
            try await until("the button") { screen.button(Self.signOut) != nil }
            return signIn
        }

        private func press(_ label: String, _ screen: Screen) async throws {
            try await until("\(label)") { screen.button(label) != nil }
            try #require(screen.button(label)?.accessibilityActivate() == true)
        }

        @Test(.enabled(if: LocalKeeper.isOn && EngineKeeper.isOn)) func signingOutAsksFirstAndKeepsItAll() async throws {
            try await withScreen { screen in
                let signIn = try await signIn(screen)
                try await press(Self.signOut, screen)
                try await until("the question") { screen.alert != nil }
                #expect(screen.alert?.title == String(localized: "You can also sign out, and it stays on this device.", bundle: Words.bundle) && screen.alert?.message == nil)
                // Nothing happens before a yes.
                try await press(String(localized: "Cancel", bundle: Words.bundle), screen)
                try await until("the question is gone") { screen.alert == nil }
                // A sign-out that did not wait for a yes would have happened by now.
                try await Task.sleep(for: .seconds(1))
                #expect(signIn.account.isSignedIn)
                // SwiftUI is done with the question a little after UIKit: until then a press asks nothing, so press until it asks.
                try await until("the question comes again") {
                    if screen.alert == nil { _ = screen.button(Self.signOut)?.accessibilityActivate() }
                    return screen.alert != nil
                }
                try await press(Self.yes, screen)
                try await until("signed out, and nothing more is said") { !signIn.account.isSignedIn && screen.places.shell.newer?.isSo == false }
                try await until("the question is gone") { screen.alert == nil }
                // All stays: the folder of the account, and what the page stored, which nobody could ask it about.
                #expect(screen.made.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
                let server = ServerData(server: URL(string: "http://127.0.0.1:1")!)
                #expect(Clearing(mark: server.signingOut, store: server.web).stored == .nothing)
            }
        }

        @Test(.enabled(if: LocalKeeper.isOn && EngineKeeper.isOn)) func aSignOutThatFailsSaysSo() async throws {
            try await withScreen { screen in
                // What was left cannot be noted: a folder where the note is to be.
                let note = URL.applicationSupportDirectory.appending(path: "EngineStays.json")
                let before = try? Data(contentsOf: note)
                try? FileManager.default.removeItem(at: note)
                try FileManager.default.createDirectory(at: note, withIntermediateDirectories: true)
                defer {
                    try? FileManager.default.removeItem(at: note)
                    try? before?.write(to: note)
                }
                let signIn = try await signIn(screen)
                try await press(Self.signOut, screen)
                try await press(Self.yes, screen)
                try await until("a notice") { screen.alert?.message == String(localized: "That did not work", bundle: Words.bundle) }
                #expect(signIn.account.isSignedIn && screen.places.shell.newer?.isSo == true)
                screen.alert?.dismiss(animated: false)
                try await until("the button can be pressed") { screen.alert == nil && screen.button(Self.signOut)?.accessibilityTraits.contains(.notEnabled) == false }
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

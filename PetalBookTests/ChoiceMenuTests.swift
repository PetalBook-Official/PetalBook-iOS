import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The system's menu over the bar: `menu.choose`.
@MainActor @Suite(.serialized) struct ChoiceMenuTests {
    private let shell = Shell.make()
    private let window: UIWindow
    private let two: [[String: Any]] = [
        ["id": "page", "label": "Page", "detail": "In Trips", "icon": ["ios": "doc.badge.plus", "android": "note_add"]],
        ["id": "note", "label": "Quick note", "icon": ["ios": "no.such.symbol"], "disabled": true],
    ]

    init() async throws {
        var scene: UIWindowScene?
        for _ in 0..<100 where scene == nil {
            scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            if scene == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        window = UIWindow(windowScene: try #require(scene))
        // Not the real page: it would say its own of the bar.
        shell.page.webView.loadHTMLString("", baseURL: nil)
        window.rootViewController = shell
        window.isHidden = false
        window.layoutIfNeeded()
        shell.set(NavBar(active: "home", visible: true, unread: 0, canCreate: true))
    }

    private func ask(_ choices: [[String: Any]]? = nil, at entry: String = "new") -> Task<String, Never> {
        let all = choices ?? two
        return Task {
            do { return (try await shell.bridge.choose(["entry": entry, "choices": all])["id"] as? String) ?? "none" } catch { return "\(error)" }
        }
    }

    private func opened(_ first: String = "Page") async throws {
        for _ in 0..<200 where !(shell.choices.isOpen && shell.choices.menu?.children.first?.title == first) { try await Task.sleep(for: .milliseconds(20)) }
        try #require(shell.choices.isOpen)
    }

    private func close() async throws {
        shell.choices.dismiss()
        try await Task.sleep(for: .seconds(1))
        window.isHidden = true
    }

    private func press(_ index: Int) { (shell.choices.menu?.children[index] as? UIAction)?.performWithSender(nil, target: nil) }
    private var isNarrow: Bool { window.bounds.width < ShellRules.wide }

    @Test func theMenuShowsWhatTheWebOffers() async throws {
        guard isNarrow else { return }
        let asked = ask()
        try await opened()
        let items = try #require(shell.choices.menu?.children as? [UIAction])
        #expect(items.map(\.title) == ["Page", "Quick note"])
        #expect(items[0].subtitle == "In Trips" && items[0].image != nil && !items[0].attributes.contains(.disabled))
        #expect(items[1].subtitle == nil && items[1].image == nil && items[1].attributes.contains(.disabled))
        #expect(shell.choices.preferredMenuElementOrder == .fixed)
        press(0)
        #expect(await asked.value == "page")
        try await close()
    }

    /// The system takes the place where the button was last drawn. While the app was busy that was still the old one, and the
    /// menu opened in the corner of the screen.
    @Test func theButtonIsDrawnAtItsEntryBeforeTheMenuOpens() async throws {
        guard isNarrow else { return }
        let button = shell.choices
        #expect(button.frame == .zero)
        // At the side the system lays its bar out a moment later.
        try await Task.sleep(for: .milliseconds(500))
        let new = try #require(shell.place(ofEntry: 2)), asked = ask()
        while button.frame == .zero { await Task.yield() }
        // Over the bar at the bottom, beside one at the side.
        #expect(!button.frame.intersects(new) && (abs(button.frame.midX - new.midX) < 1 || abs(button.frame.midY - new.midY) < 1), "\(button.frame) \(new)")
        #expect(button.layer.presentation()?.frame == button.frame)
        try await opened()
        press(0)
        #expect(await asked.value == "page")
        try await close()
    }

    @Test func closedWithoutAChoice() async throws {
        guard isNarrow else { return }
        let asked = ask()
        try await opened()
        shell.choices.contextMenuInteraction?.dismissMenu()
        #expect(await asked.value == "none")
        // And it opens again.
        let again = ask()
        try await opened()
        press(0)
        #expect(await again.value == "page")
        try await close()
    }

    @Test func askedAgainTheQuestionBeforeGetsNothing() async throws {
        guard isNarrow else { return }
        let first = ask()
        try await opened()
        let old = shell.choices.menu?.children.first as? UIAction
        let second = ask([["id": "other", "label": "Other"]])
        #expect(await first.value == "none")
        try await opened("Other")
        old?.performWithSender(nil, target: nil)
        press(0)
        #expect(await second.value == "other")
        try await close()
    }

    /// The system takes 1.6 s for a menu to go. The web hears of it at once, and a press meanwhile opens the next one.
    @Test func aMenuOpensWhileTheOneBeforeIsStillOnItsWayOut() async throws {
        guard isNarrow else { return }
        for wait in [0, 100, 400] {
            let first = ask()
            try await opened()
            // Shown for a while, as when somebody looks at it.
            try await Task.sleep(for: .milliseconds(700))
            shell.choices.contextMenuInteraction?.dismissMenu()
            #expect(await first.value == "none")
            // Heard while the menu is still on its way out, not once it has gone. However long either takes on this machine.
            #expect(shell.choices.isGoing)
            try await Task.sleep(for: .milliseconds(wait))
            let second = ask([["id": "other", "label": "Other"]])
            try await opened("Other")
            try await Task.sleep(for: .seconds(2))
            #expect(shell.choices.isOpen, "gone with the one before, \(wait) ms")
            press(0)
            #expect(await second.value == "other")
            shell.choices.dismiss()
            try await Task.sleep(for: .seconds(2))
        }
        try await close()
    }

    @Test func theMenuGoesWithTheBarAndWithTheDocument() async throws {
        guard isNarrow else { return }
        for goes in [{ shell.set(NavBar()) }, { shell.documentStarts() }] {
            shell.set(NavBar(active: "home", visible: true, unread: 0, canCreate: true))
            let asked = ask()
            try await opened()
            goes()
            #expect(await asked.value == "none")
            for _ in 0..<200 where shell.choices.isOpen { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!shell.choices.isOpen)
        }
        try await close()
    }

    @Test func whereThereIsNoBarItFails() async throws {
        shell.set(NavBar())
        #expect(await ask().value == "failed")
        // Shown, but in no window that is on the screen.
        shell.set(NavBar(active: "home", visible: true, unread: 0, canCreate: true))
        window.rootViewController = nil
        #expect(await ask().value == "failed")
        window.isHidden = true
    }

    @Test func aQuestionThatMakesNoSense() async {
        for choices: [[String: Any]] in [[], [["id": "a"]], [["label": "A"]], [["id": "", "label": "A"]], [["id": 1, "label": "A"]],
                                         [["id": "a", "label": "A"], ["id": "a", "label": "B"]], (0..<21).map { ["id": "\($0)", "label": "A"] }] {
            #expect(await ask(choices).value == "denied", "\(choices)")
        }
        #expect(await ask(at: "elsewhere").value == "denied")
        window.isHidden = true
    }

    @Test func theMenuHidesNothingOfTheBar() {
        let entry = CGRect(x: 396, y: 494, width: 44, height: 58)
        #expect(ShellRules.menuEdge(at: entry, strip: CGRect(x: 382, y: 0, width: 84, height: 678)) == CGRect(x: 381, y: 494, width: 1, height: 58))
        #expect(ShellRules.menuEdge(at: entry.offsetBy(dx: -368, dy: 0), strip: CGRect(x: 0, y: 0, width: 84, height: 466)) == CGRect(x: 84, y: 494, width: 1, height: 58))
        #expect(ShellRules.menuEdge(at: entry, strip: nil) == CGRect(x: 396, y: 481, width: 44, height: 1))
    }

    @Test func theMenuIsAtItsEntry() throws {
        guard isNarrow else { return }
        let new = try #require(shell.place(ofEntry: 2)), home = try #require(shell.place(ofEntry: 0))
        #expect(shell.tabBar.isHidden || abs(new.midX - shell.view.bounds.midX) < 20)
        #expect(!new.intersects(home.insetBy(dx: 10, dy: 10)))
        window.isHidden = true
    }

    /// A field that the page opens for a choice has the keyboard, though nothing in the page was pressed.
    @Test func whatIsOpenedForAChoiceHasTheKeyboard() async throws {
        guard isNarrow else { return }
        let web = shell.page.webView
        window.makeKey()
        for _ in 0..<200 where web.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await web.callAsyncJavaScript("document.body.innerHTML = '<textarea></textarea>'", contentWorld: .page)
        let shown = Flag()
        let watch = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [shown] _ in
            MainActor.assumeIsolated { shown.isOn = true }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let asked = ask()
        try await opened()
        press(0)
        #expect(await asked.value == "page")
        // As the page does it: later, when it has drawn the field.
        _ = try await web.callAsyncJavaScript("setTimeout(() => document.querySelector('textarea').focus(), 60)", contentWorld: .page)
        for _ in 0..<150 where !shown.isOn { try await Task.sleep(for: .milliseconds(20)) }
        #expect(shown.isOn)
        window.endEditing(true)
        try await close()
    }

    @MainActor private final class Flag { var isOn = false }

    @Test func theWebIsToldThatThereIsAMenu() { #expect(ShellBridge.calls.contains("menu.choose") == ShellBridge.calls.contains("nav.bar")) }
}

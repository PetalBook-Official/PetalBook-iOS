import Foundation
import Testing
import UIKit
@testable import PetalBook

@MainActor @Suite(.serialized) struct WordsTests {
    @Test(arguments: [("zh-CN", "zh-Hans"), ("zh-Hans-CN", "zh-Hans"), ("zh", "zh-Hans"), ("en-US", "en"), ("en-GB", "en")])
    func theWebsLanguageIsKept(_ tag: String, _ own: String) throws {
        let defaults = try #require(UserDefaults(suiteName: "words"))
        defer { defaults.removePersistentDomain(forName: "words") }
        #expect(Words.use(tag, in: defaults))
        #expect(Words.localization(in: defaults) == own)
    }

    @Test func withoutWordsInItTheSystemDecides() throws {
        let defaults = try #require(UserDefaults(suiteName: "words"))
        defer { defaults.removePersistentDomain(forName: "words") }
        let systems = Bundle.main.preferredLocalizations.first
        #expect(Words.localization(in: defaults) == systems)
        #expect(Words.use("fr-FR", in: defaults))
        #expect(Words.localization(in: defaults) == systems)
    }

    @Test(arguments: ["", "-", "z", "../en", "zh_CN", "en-US\n", "zh-" + String(repeating: "a", count: 40)])
    func whatIsNoTagIsRefused(_ tag: String) throws {
        let defaults = try #require(UserDefaults(suiteName: "words"))
        defer { defaults.removePersistentDomain(forName: "words") }
        #expect(!Words.use(tag, in: defaults))
        #expect(defaults.string(forKey: "language") == nil)
    }

    @Test func theBarTakesTheWebsLanguageAndStaysAsItIs() throws {
        let before = UserDefaults.standard.string(forKey: "language")
        defer { UserDefaults.standard.set(before, forKey: "language") }
        let bridge = ShellBridge()
        #expect(ShellBridge.calls.contains("language.set"))
        for payload: [String: Any] in [[:], ["tag": 1], ["tag": ""]] {
            #expect(throws: ShellBridge.Refusal.denied) { try bridge.answer("language.set", payload) }
        }
        _ = try bridge.answer("language.set", ["tag": "en-US"])
        let shell = Shell.make()
        shell.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        shell.view.layoutIfNeeded()
        shell.set(NavBar(active: "me", visible: true, unread: 3, canCreate: false))
        let items = try #require(shell.tabBar.items)
        #expect(items.map(\.accessibilityLabel) == ["Home", "Search", "New", "Notifications", "Me"])
        let selected = shell.tabBar.selectedItem, badges = items.map(\.badgeValue)
        #expect(selected != nil)
        #expect(items[2].accessibilityValue == "Not available here")

        #expect(Words.use("zh-CN"))
        shell.nameEntries()
        #expect(items.map(\.accessibilityLabel) == NavEntry.all.map { $0.label["zh-CN"] })
        #expect(items.map { $0.title?.trimmingCharacters(in: .whitespaces) } == NavEntry.all.map { $0.label["zh-CN"] })
        #expect(items[2].accessibilityValue == "此处不可用")
        #expect(shell.tabBar.items?.first === items.first)
        #expect(shell.tabBar.selectedItem === selected)
        #expect(items.map(\.badgeValue) == badges)

        // The next start has it from the first.
        let next = Shell.make()
        next.view.layoutIfNeeded()
        #expect(next.tabBar.items?.map(\.accessibilityLabel) == NavEntry.all.map { $0.label["zh-CN"] })
    }
}

import Foundation
import Testing
import UIKit
@testable import PetalBook

@MainActor @Suite(.serialized) struct WordsTests {
    @Test(arguments: [("zh-CN", "zh-Hans"), ("zh-Hans-CN", "zh-Hans"), ("zh", "zh-Hans"), ("en-US", "en"), ("en-GB", "en"),
                      ("zh-TW", "zh-Hant"), ("zh-HK", "zh-Hant"), ("zh-MO", "zh-Hant"), ("zh-Hant", "zh-Hant"), ("zh-Hant-HK", "zh-Hant"),
                      ("zh-SG", "zh-Hans"), ("zh-Hans-HK", "zh-Hans")])
    func theWebsLanguageIsKept(_ tag: String, _ own: String) throws {
        let defaults = try #require(UserDefaults(suiteName: "words"))
        defer { defaults.removePersistentDomain(forName: "words") }
        #expect(Words.use(tag, in: defaults))
        #expect(Words.localization(in: defaults) == own)
    }

    /// What the system gives the app where the person never chose a language in it.
    @Test(arguments: [("zh-Hant-TW", "zh-Hant"), ("zh-Hant-HK", "zh-Hant"), ("zh-Hant-MO", "zh-Hant"), ("zh-HK", "zh-Hant"), ("zh-Hans-CN", "zh-Hans"), ("en-HK", "en")])
    func theSystemsLanguageHasItsWords(_ tag: String, _ own: String) {
        #expect(Bundle.preferredLocalizations(from: Bundle.main.localizations.filter { $0 != "Base" }, forPreferences: [tag]).first == own)
    }

    /// Every word there is in one of the app's languages is there in each, with the same places to fill.
    @Test(arguments: ["Localizable", "InfoPlist"]) func eachLanguageHasEveryWord(_ table: String) throws {
        func words(_ own: String) throws -> [String: String] {
            let file = try #require(Bundle.main.url(forResource: table, withExtension: "strings", subdirectory: nil, localization: own))
            return try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: String])
        }
        let simplified = try words("zh-Hans"), traditional = try words("zh-Hant")
        #expect(!simplified.isEmpty && simplified.keys.sorted() == traditional.keys.sorted())
        let places = /%(\d+\$)?(@|lld|ld|d)/
        for (key, word) in traditional {
            #expect(!word.trimmingCharacters(in: .whitespaces).isEmpty, "\(key)")
            #expect(word.matches(of: places).map { String($0.output.0) } == (simplified[key] ?? "").matches(of: places).map { String($0.output.0) }, "\(key)")
        }
        // The words themselves, not the ones of the other Chinese once more.
        #expect(traditional != simplified)
    }

    @Test func aNameOfTheBarIsTheNearestThereIs() {
        let all = ["en-US": "Search", "zh-CN": "搜索", "zh-TW": "搜尋"], older = all.filter { $0.key != "zh-TW" }
        #expect(NavEntry.title(all, in: "zh-Hant") == "搜尋")
        #expect(NavEntry.title(older, in: "zh-Hant") == "搜索")
        #expect(NavEntry.title(all, in: "zh-Hans") == "搜索")
        #expect(NavEntry.title(all, in: "en") == "Search")
        #expect(NavEntry.title([:], in: "zh-Hant") == nil)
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
        #expect(items.map(\.accessibilityLabel) == ["Home", "Search", "New", "Activity", "Me"])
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

import Foundation
import Testing
import UIKit
@testable import PetalBook

/// `theme.colors`: Core's `docs/design/apps.md` §7.2.
@MainActor @Suite(.serialized) struct PaletteTests {
    static let nord: [String: [String: String]] = [
        "light": ["ground": "#ECEFF4", "text": "#2e3440", "muted": "#4c566a", "accent": "#5e81ac", "onAccent": "#ffffff",
                  "bar": "#e5e9f0", "chosen": "#cfd9e6", "onChosen": "#3b5a80", "danger": "#bf616a", "onDanger": "#ffffff"],
        "dark": ["ground": "#2e3440", "text": "#eceff4", "muted": "#d8dee9", "accent": "#88c0d0", "onAccent": "#2e3440",
                 "bar": "#333a47", "chosen": "#4a6170", "onChosen": "#c7e4ec", "danger": "#bf616a", "onDanger": "#ffffff"],
    ]

    private func hex(_ color: UIColor, _ style: UIUserInterfaceStyle) -> String {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    private func but(_ form: String, _ change: (inout [String: Any]) -> Void) -> [String: Any] {
        var all: [String: Any] = Self.nord
        var one: [String: Any] = Self.nord[form]!
        change(&one)
        all[form] = one
        return all
    }

    private var refused: [[String: Any]] {
        [
            [:], ["light": Self.nord["light"]!], ["dark": Self.nord["dark"]!],
            ["light": Self.nord["light"]!, "dark": Self.nord["dark"]!, "sepia": Self.nord["dark"]!],
            ["light": Self.nord["light"]!, "dark": "#000000"], ["light": NSNull(), "dark": Self.nord["dark"]!],
            but("light") { $0["ground"] = nil }, but("dark") { $0["onDanger"] = nil },
            but("light") { $0["more"] = "#000000" },
            but("light") { $0["ground"] = nil; $0["more"] = "#000000" },
            but("light") { $0["accent"] = "#fff" }, but("light") { $0["accent"] = "#ffffffff" },
            but("light") { $0["accent"] = "ffffff" }, but("light") { $0["accent"] = "ffffff#" },
            but("dark") { $0["accent"] = "#12345g" }, but("dark") { $0["accent"] = "#１２３４５６" },
            but("dark") { $0["accent"] = "#12 456" }, but("dark") { $0["accent"] = "#-12345" },
            but("dark") { $0["accent"] = "red" }, but("dark") { $0["accent"] = "" },
            but("dark") { $0["accent"] = 0x123456 }, but("dark") { $0["accent"] = NSNull() },
            but("dark") { $0["accent"] = ["#123456"] }, but("dark") { $0["accent"] = "rgb(1,2,3)" },
        ]
    }

    @Test func onlyTenColorsInBothFormsAreTaken() throws {
        let palette = try #require(AppPalette(Self.nord))
        // In one spelling, so that the same colors are the same palette.
        #expect(palette.light.ground == "#eceff4" && palette.dark.onChosen == "#c7e4ec")
        #expect(AppPalette.Colors.names.count == 10 && Set(AppPalette.Colors.names) == Set(Self.nord["light"]!.keys))
        for payload in refused { #expect(AppPalette(payload) == nil, "\(payload)") }
        #expect(AppPalette.standard.light.accent == "#ba1f5a" && AppPalette.standard.dark.ground == "#0a0a0a")
    }

    @Test func aColorIsOfTheFormThatDrawsIt() throws {
        let palette = try #require(AppPalette(Self.nord))
        for name in [\AppPalette.Colors.ground, \.text, \.muted, \.accent, \.onAccent, \.bar, \.chosen, \.onChosen, \.danger, \.onDanger] {
            #expect(hex(palette.color(name), .light) == palette.light[keyPath: name])
            #expect(hex(palette.color(name), .dark) == palette.dark[keyPath: name])
            #expect(hex(palette.color(name), .unspecified) == palette.light[keyPath: name])
        }
    }

    @Test func theLastPaletteIsKeptForTheNextStart() throws {
        let name = "palette-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // Never told.
        #expect(AppPalette.saved(in: defaults) == nil && Look(defaults: defaults).palette == .standard)
        let palette = try #require(AppPalette(Self.nord))
        let look = Look(defaults: defaults)
        #expect(look.take(palette) && !look.take(palette))
        #expect(Look(defaults: defaults).palette == palette)
        #expect(look.take(.standard) && Look(defaults: defaults).palette == .standard)
        // What cannot be a palette is none.
        for broken in [Data("{}".utf8), Data("no".utf8), try JSONSerialization.data(withJSONObject: but("light") { $0["accent"] = "#fff" })] {
            defaults.set(broken, forKey: "colors")
            #expect(AppPalette.saved(in: defaults) == nil && Look(defaults: defaults).palette == .standard)
        }
    }

    @Test func theShellDrawsWithWhatTheWebSays() async throws {
        #expect(ShellBridge.calls.contains("theme.colors"))
        let before = Look.shared.palette
        defer { Look.shared.take(before) }
        Look.shared.take(.standard)
        let bridge = ShellBridge(), shell = Shell.make()
        bridge.shell = shell
        shell.loadViewIfNeeded()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        // The window takes the shell's ground as the shell appears.
        for _ in 0..<200 where window.backgroundColor == nil { try await Task.sleep(for: .milliseconds(50)) }
        func seen(_ style: UIUserInterfaceStyle) -> [String] {
            let count = shell.tabBar.items?[3]
            return [shell.view.backgroundColor, window.backgroundColor, shell.page.webView.backgroundColor, shell.tabBar.tintColor, count?.badgeColor,
                    count?.badgeTextAttributes(for: .normal)?[.foregroundColor] as? UIColor].map { $0.map { hex($0, style) } ?? "none" }
        }
        let standard = AppPalette.standard
        #expect(seen(.light) == [standard.light.ground, standard.light.ground, standard.light.ground, standard.light.accent, standard.light.danger, standard.light.onDanger])
        #expect(!shell.hasColors)

        // Refused: everything as it was.
        for payload in refused {
            #expect(throws: ShellBridge.Refusal.denied, "\(payload)") { try bridge.answer("theme.colors", payload) }
        }
        #expect(Look.shared.palette == standard && !shell.hasColors && seen(.light)[3] == standard.light.accent)

        _ = try bridge.answer("theme.colors", Self.nord)
        let nord = try #require(AppPalette(Self.nord))
        #expect(Look.shared.palette == nord && shell.hasColors)
        #expect(seen(.light) == [nord.light.ground, nord.light.ground, nord.light.ground, nord.light.accent, nord.light.danger, nord.light.onDanger])
        #expect(seen(.dark) == [nord.dark.ground, nord.dark.ground, nord.dark.ground, nord.dark.accent, nord.dark.danger, nord.dark.onDanger])
        // The page is not asked for its ground any more.
        #expect(!shell.followsColor)
        let reads = shell.colorReads
        shell.overrideUserInterfaceStyle = .dark
        #expect(!shell.followsColor && shell.colorReads == reads)

        // Light and dark are the web's `theme.set`: the same palette in its other form.
        _ = try bridge.answer("theme.set", ["mode": "dark"])
        #expect(window.overrideUserInterfaceStyle == .dark)
        #expect(hex(shell.view.backgroundColor!, window.traitCollection.userInterfaceStyle) == nord.dark.ground)
        _ = try bridge.answer("theme.set", ["mode": "light"])
        #expect(hex(shell.view.backgroundColor!, window.traitCollection.userInterfaceStyle) == nord.light.ground)
        _ = try bridge.answer("theme.set", ["mode": "system"])
        #expect(window.overrideUserInterfaceStyle == .unspecified)

        // A bridge with no window to draw in keeps them all the same.
        let alone = ShellBridge()
        _ = try alone.answer("theme.colors", ["light": Self.nord["dark"]!, "dark": Self.nord["light"]!])
        #expect(Look.shared.palette.light.ground == nord.dark.ground)
    }

    /// A change of colors moves for 200 ms, and not at all for who has asked for less motion.
    @Test func whoWantsLessMotionSeesTheColorsAtOnce() async throws {
        let before = Look.shared.palette, asked = Look.wantsLessMotion
        defer { Look.shared.take(before); Look.wantsLessMotion = asked }
        Look.shared.take(.standard)
        let bridge = ShellBridge(), shell = Shell.make()
        bridge.shell = shell
        shell.loadViewIfNeeded()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = shell
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<200 where window.backgroundColor == nil { try await Task.sleep(for: .milliseconds(50)) }
        // The real interface says its own colors as it starts: after that, only what is said here.
        for _ in 0..<1200 where !shell.hasColors { try await Task.sleep(for: .milliseconds(50)) }
        for _ in 0..<40 where shell.view.layer.animation(forKey: "backgroundColor") != nil { try await Task.sleep(for: .milliseconds(50)) }
        let nord = try #require(AppPalette(Self.nord)), other = try #require(AppPalette(["light": Self.nord["dark"]!, "dark": Self.nord["light"]!]))
        let style = window.traitCollection.userInterfaceStyle
        func ground(_ palette: AppPalette) -> String { style == .dark ? palette.dark.ground : palette.light.ground }

        Look.wantsLessMotion = { true }
        #expect(Look.change == 0)
        _ = try bridge.answer("theme.colors", Self.nord)
        #expect(hex(shell.view.backgroundColor!, style) == ground(nord))
        #expect(shell.view.layer.animation(forKey: "backgroundColor") == nil && window.layer.animation(forKey: "backgroundColor") == nil)
        _ = try bridge.answer("theme.set", ["mode": style == .dark ? "light" : "dark"])
        #expect(shell.view.layer.animation(forKey: "backgroundColor") == nil)
        _ = try bridge.answer("theme.set", ["mode": style == .dark ? "dark" : "light"])

        Look.wantsLessMotion = { false }
        #expect(Look.change == 0.2)
        _ = try bridge.answer("theme.colors", ["light": Self.nord["dark"]!, "dark": Self.nord["light"]!])
        #expect(hex(shell.view.backgroundColor!, style) == ground(other))
        let move = try #require(shell.view.layer.animation(forKey: "backgroundColor"))
        #expect(abs(move.duration - 0.2) < 0.001)
        _ = try bridge.answer("theme.set", ["mode": "system"])
    }
}

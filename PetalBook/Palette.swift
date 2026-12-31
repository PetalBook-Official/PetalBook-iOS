import Observation
import UIKit

/// The colors of the palette that is chosen in the web, for what the app draws itself: `theme.colors`, Core's
/// `docs/design/apps.md` §7.2. Always both forms; which of them is seen is the look of the window (`Theme`).
struct AppPalette: Equatable, Codable, Sendable {
    struct Colors: Equatable, Codable, Sendable {
        /// The page's ground, its text and its quieter text.
        var ground, text, muted: String
        /// The petal color, and what is written on it.
        var accent, onAccent: String
        /// A bar that the app draws a ground for, the entry that is open in it, and that entry's icon and name.
        var bar, chosen, onChosen: String
        /// A count.
        var danger, onDanger: String

        static let names = ["ground", "text", "muted", "accent", "onAccent", "bar", "chosen", "onChosen", "danger", "onDanger"]

        /// Exactly these ten, each `#rrggbb`.
        init?(_ payload: Any?) {
            guard let all = payload as? [String: Any], all.count == Self.names.count else { return nil }
            var colors: [String: String] = [:]
            for name in Self.names {
                guard let color = all[name] as? String, Self.isColor(color) else { return nil }
                colors[name] = color.lowercased()
            }
            guard let data = try? JSONEncoder().encode(colors), let made = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
            self = made
        }

        static func isColor(_ text: String) -> Bool {
            let bytes = Array(text.utf8)
            return bytes.count == 7 && bytes[0] == UInt8(ascii: "#") && bytes.dropFirst().allSatisfy { Character(UnicodeScalar($0)).isHexDigit }
        }

        var isSound: Bool { Mirror(reflecting: self).children.allSatisfy { ($0.value as? String).map(Self.isColor) == true } }
    }

    var light, dark: Colors

    init?(_ payload: [String: Any]) {
        guard payload.count == 2, let light = Colors(payload["light"]), let dark = Colors(payload["dark"]) else { return nil }
        (self.light, self.dark) = (light, dark)
    }

    /// Core's default palette (`web/src/lib/appColors.ts`): what the app has before it was ever told.
    static let standard = AppPalette(["light": ["ground": "#ffffff", "text": "#0a0a0a", "muted": "#6b6b6b", "accent": "#ba1f5a", "onAccent": "#fafafa",
                                                "bar": "#f8f1f3", "chosen": "#f7d5df", "onChosen": "#8f0f3e", "danger": "#e7000b", "onDanger": "#ffffff"],
                                      "dark": ["ground": "#0a0a0a", "text": "#fafafa", "muted": "#a3a3a3", "accent": "#ef86a0", "onAccent": "#0a0a0a",
                                               "bar": "#1c1a1b", "chosen": "#5a2436", "onChosen": "#ffd9e2", "danger": "#e7000b", "onDanger": "#ffffff"]])!

    // MARK: Kept

    private static let key = "colors"

    /// The last one that was told: the next start has it from its first frame.
    static func saved(in defaults: UserDefaults = .standard) -> AppPalette? {
        guard let data = defaults.data(forKey: key), let palette = try? JSONDecoder().decode(AppPalette.self, from: data),
              palette.light.isSound, palette.dark.isSound else { return nil }
        return palette
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    // MARK: Colors

    /// In the form of whatever draws with it, and in the other one as soon as that changes.
    func color(_ name: KeyPath<Colors, String>) -> UIColor {
        let light = UIColor(hex: light[keyPath: name]), dark = UIColor(hex: dark[keyPath: name])
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

/// The palette that the app draws with now.
@MainActor @Observable final class Look {
    static let shared = Look()

    private(set) var palette: AppPalette
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        palette = AppPalette.saved(in: defaults) ?? .standard
    }

    /// Whether it is another one than before.
    @discardableResult func take(_ new: AppPalette) -> Bool {
        guard new != palette else { return false }
        palette = new
        new.save(in: defaults)
        return true
    }

    func color(_ name: KeyPath<AppPalette.Colors, String>) -> UIColor { palette.color(name) }

    /// How long a change of colors takes: as long as the page's own, and no time for who wants less motion.
    static var change: TimeInterval { wantsLessMotion() ? 0 : 0.2 }

    /// The system's Reduce Motion. A test says it in its place.
    static var wantsLessMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled }
}

extension UIColor {
    /// `#rrggbb`. Anything else is black.
    convenience init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

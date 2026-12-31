import Foundation

/// The language of the app's own words: the bar's, its dialogs' and the failed page's. It is the web's, which can differ from
/// the system's (`language.set`), and is kept, so that the next start has it from its first frame. Before the first one,
/// and for a language the app has no words in, the system's order of languages decides.
@MainActor enum Words {
    nonisolated static let key = "language"

    /// Whether `tag` is one. Another than the one before is kept.
    static func use(_ tag: String, in defaults: UserDefaults = .standard) -> Bool {
        guard tag.count <= 35, tag.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})*/) != nil else { return false }
        if defaults.string(forKey: key) != tag { defaults.set(tag, forKey: key) }
        return true
    }

    /// One of the app's localizations, `en`, `zh-Hans` or `zh-Hant`.
    static func localization(in defaults: UserDefaults = .standard) -> String {
        let own = Bundle.main.localizations.filter { $0 != "Base" }
        if let tag = defaults.string(forKey: key),
           let found = Bundle.preferredLocalizations(from: own, forPreferences: [tag]).first,
           Locale.Language(identifier: found).languageCode == Locale.Language(identifier: tag).languageCode { return found }
        return Bundle.main.preferredLocalizations.first ?? "en"
    }

    static var bundle: Bundle {
        Bundle.main.path(forResource: localization(), ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }

    static var locale: Locale { Locale(identifier: localization()) }
}

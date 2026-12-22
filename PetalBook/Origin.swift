import Foundation

/// The one place the web view may show.
struct Origin: Equatable {
    enum Destination { case inside, external, drop }

    let url: URL

    init?(_ text: String) {
        guard let url = URL(string: text), url.host() != nil, ["http", "https", AppScheme.scheme].contains(url.scheme) else { return nil }
        self.url = url
    }

    /// The official server. A Debug build shows the sample data instead.
    static var current: Origin {
        #if DEBUG
        if let text = Bundle.main.object(forInfoDictionaryKey: "PBDevOrigin") as? String, let origin = Origin(text), origin.url.scheme != AppScheme.scheme {
            return origin
        }
        #endif
        return Origin(BuiltOrigin.server)!
    }

    /// Our origin stays in the app, http, https and mailto go to the system, the rest goes nowhere.
    func classify(_ target: URL) -> Destination {
        guard let scheme = target.scheme?.lowercased(), target.user() == nil, target.password() == nil else { return .drop }
        if scheme == "mailto" { return .external }
        guard let host = target.host()?.lowercased() else { return .drop }
        let same = scheme == url.scheme?.lowercased() && host == url.host()?.lowercased() && Self.port(target) == Self.port(url)
        if same { return .inside }
        return scheme == "http" || scheme == "https" ? .external : .drop
    }

    private static func port(_ url: URL) -> Int {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }
}

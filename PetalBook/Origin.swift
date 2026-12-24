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
        if isSame(scheme: scheme, host: host, port: target.port) { return .inside }
        return scheme == "http" || scheme == "https" ? .external : .drop
    }

    /// No port is the scheme's own.
    func isSame(scheme: String, host: String, port: Int?) -> Bool {
        let own = scheme.lowercased() == "https" ? 443 : 80
        return scheme.lowercased() == url.scheme?.lowercased() && host.lowercased() == url.host()?.lowercased() && port ?? own == url.port ?? own
    }
}

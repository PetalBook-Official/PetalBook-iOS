import WebKit

/// Which server the sign-in and the data of the web in this app belong to. A build with another server, such as the app
/// from the App Store in the place of a test build, must find neither: the web keeps its data by the address of the
/// page, which is the same for every server.
@MainActor struct LastServer {
    private static let key = "LastServer"
    var settings = UserDefaults.standard
    var web = WKWebsiteDataStore.default()
    var cookies = HTTPCookieStorage.shared

    /// What has to be done before the page may load. Nil for the same server, and where none was written down: that is
    /// the first start, or an app from before this.
    func change(to server: URL) -> (() async -> Void)? {
        let new = Self.name(server)
        guard let old = settings.string(forKey: Self.key) else {
            settings.set(new, forKey: Self.key)
            return nil
        }
        guard old != new else { return nil }
        return {
            for cookie in cookies.cookies ?? [] { cookies.deleteCookie(cookie) }
            await web.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            // Last: a start that is cut short is made up for by the next one.
            settings.set(new, forKey: Self.key)
        }
    }

    /// One name for every spelling of an address, so that a slash more does not sign anyone out.
    private static func name(_ server: URL) -> String {
        let scheme = server.scheme?.lowercased() ?? ""
        return "\(scheme)://\(server.host()?.lowercased() ?? ""):\(server.port ?? (scheme == "https" ? 443 : 80))"
    }
}

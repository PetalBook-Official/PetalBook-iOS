import Foundation
import WebKit

struct PageDidNotLoad: Error, CustomStringConvertible {
    let url: URL?
    var description: String { "the page did not load in time: \(url?.absoluteString ?? "no address")" }
}

/// Returns once the page stands at its address, and `also` holds. A busy machine once took 29 s to start the process of a page
/// alone, and a script that runs before runs in an empty page. So the end of the wait is a failure, and is far away.
@MainActor func pageLoaded(_ web: WKWebView, within limit: Duration = .seconds(180), also: () -> Bool = { true }) async throws {
    let end = ContinuousClock.now + limit
    while web.isLoading || web.url == nil || !also() {
        guard ContinuousClock.now < end else { throw PageDidNotLoad(url: web.url) }
        try await Task.sleep(for: .milliseconds(20))
    }
}

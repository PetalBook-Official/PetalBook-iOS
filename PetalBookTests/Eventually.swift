import Foundation
import Testing
import WebKit

/// Waits until something is so, and goes on at once when it is. A busy machine takes as long as it takes: the process of a page
/// alone once needed 29 s to start. So the end of the wait is far away, and is a failure where the test waits, never a way on.
///
/// Only a test that something does **not** happen sleeps for a fixed time, and says so there.
func eventually(isolation: isolated (any Actor)? = #isolation, _ what: Comment, within limit: Duration = .seconds(180),
                at place: SourceLocation = #_sourceLocation, _ isSo: () async throws -> Bool) async throws {
    let end = ContinuousClock.now + limit
    // The condition itself can hang, as a script that never answers. The run is ended from outside then, and this says where it hung.
    let hangs = Task {
        try await Task.sleep(for: limit + .seconds(10))
        Issue.record("still asking: \(what.rawValue)", sourceLocation: place)
    }
    defer { hangs.cancel() }
    while try await !isSo() {
        try #require(ContinuousClock.now < end, "not in time: \(what.rawValue)", sourceLocation: place)
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Returns once the page stands at its address, and `also` holds. A script that runs before runs in an empty page.
@MainActor func pageLoaded(_ web: WKWebView, at place: SourceLocation = #_sourceLocation, also: () -> Bool = { true }) async throws {
    try await eventually("the page is there", at: place) { !web.isLoading && web.url != nil && also() }
}

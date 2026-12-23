import Testing
import UIKit
import WebKit
@testable import PetalBook

@MainActor struct LayoutTests {
    /// Not every web page leaves room for the status bar and the Dynamic Island, so the web view starts below them.
    @Test func webViewStartsBelowTheStatusBar() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = try #require(scene.windows.first)
        func find(_ view: UIView) -> EditorWebView? {
            (view as? EditorWebView) ?? view.subviews.lazy.compactMap(find).first
        }
        var found: EditorWebView?
        for _ in 0..<50 where found == nil {
            found = find(window)
            if found == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let webView = try #require(found)
        window.layoutIfNeeded()
        let frame = webView.convert(webView.bounds, to: window)
        // The web handles the other edges.
        #expect(frame.maxY == window.bounds.maxY)
        // A closed iPhone Duo has its column beside the page.
        var strip: CGFloat = 0
        if #available(iOS 27.1, *), window.traitCollection.verticalBarEdge != .unspecified, window.bounds.width < ShellRules.wide {
            strip = window.safeAreaInsets.left + window.safeAreaInsets.right
        }
        #expect(frame.width == window.bounds.width - strip)
        #expect(frame.minY >= window.safeAreaInsets.top && frame.minY < window.safeAreaInsets.top + 60)

        // The swipe from the left edge is the web view's. A test's touch is not marked as from the edge, so the swipe
        // itself is tried by hand.
        #expect(webView.allowsBackForwardNavigationGestures)
    }
}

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
        #expect(frame.minY == window.safeAreaInsets.top)
        // The web handles the other edges.
        #expect(frame.maxY == window.bounds.maxY)
        #expect(frame.width == window.bounds.width)
    }
}

import SwiftUI
import Testing
import UIKit
import WebKit
@testable import PetalBook

@MainActor struct LayoutTests {
    /// Not every web page leaves room for the status bar and the Dynamic Island, so the web view starts below them, until
    /// the page asks for the whole window.
    @Test func webViewStartsBelowTheStatusBar() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        // A window of its own, with what the app shows in one: as the host of the tests the app opens no place.
        let window = UIWindow(windowScene: scene), shell = Shell.make()
        window.rootViewController = UIHostingController(rootView: ShellView(page: shell.page, controller: shell))
        window.isHidden = false
        defer { window.isHidden = true }
        func find(_ view: UIView) -> EditorWebView? {
            (view as? EditorWebView) ?? view.subviews.lazy.compactMap(find).first
        }
        var found: EditorWebView?
        for _ in 0..<50 where found == nil {
            found = find(window)
            if found == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let webView = try #require(found)
        for _ in 0..<600 where webView.isLoading || webView.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .seconds(1))
        let whole = try await webView.evaluateJavaScript("document.documentElement.hasAttribute('data-edges')") as? Bool
        window.layoutIfNeeded()
        let frame = webView.convert(webView.bounds, to: window)
        // The web handles the other edges.
        #expect(frame.maxY == window.bounds.maxY)
        // A closed iPhone Duo has its status and its bar beside the page.
        let safe = window.safeAreaInsets
        let strip = window.bounds.width < ShellRules.wide && (safe.left > 0) != (safe.right > 0) ? safe.left + safe.right : 0
        if whole == true {
            #expect(frame == window.bounds)
        } else {
            #expect(frame.width == window.bounds.width - strip)
            #expect(frame.minY >= safe.top && frame.minY < safe.top + 60)
        }

        // The swipe from the left edge is the web view's. A test's touch is not marked as from the edge, so the swipe
        // itself is tried by hand.
        #expect(webView.allowsBackForwardNavigationGestures)
    }
}

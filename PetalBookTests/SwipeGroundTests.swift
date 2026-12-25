import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The views are arranged as WebKit's were on iOS 27.3 while a page was swiped back.
@MainActor struct SwipeGroundTests {
    private let size = CGSize(width: 390, height: 844)

    private func plain(_ color: UIColor? = nil, in parent: UIView? = nil) -> UIView {
        let view = UIView(frame: CGRect(origin: .zero, size: size))
        view.backgroundColor = color
        parent?.addSubview(view)
        return view
    }

    /// A web view with the card of the page before, and over it the card of the page that goes.
    private func swiped() -> (web: UIView, before: UIView, page: UIView) {
        let web = plain(), around = plain(in: web)
        // The system's own views lie among them, as large and as opaque.
        let systems = UIImageView(frame: web.bounds)
        systems.backgroundColor = .white
        around.addSubview(systems)
        let before = plain(.white, in: plain(in: plain(in: around)))
        _ = plain(UIColor(white: 0, alpha: 0.1), in: around)
        let page = UIScrollView(frame: web.bounds)
        plain(in: plain(in: around)).addSubview(page)
        _ = plain(.white, in: page)
        return (web, before, page)
    }

    @Test func theGroundInPlaceOfThePageBeforeIsFound() {
        let (web, before, page) = swiped()
        #expect(SwipeGround.ground(in: web, page: page, size: size) === before)
    }

    @Test func aPictureIsLeftAlone() {
        let (web, before, page) = swiped()
        before.layer.contents = UIImage(systemName: "house")?.cgImage
        #expect(SwipeGround.ground(in: web, page: page, size: size) == nil)
    }

    @Test func nothingIsFoundWhileNoPageIsSwiped() {
        let web = plain(), page = UIScrollView(frame: web.bounds)
        web.addSubview(page)
        _ = plain(.white, in: page)
        #expect(SwipeGround.ground(in: web, page: page, size: size) == nil)
    }

    private final class Swipe: UIScreenEdgePanGestureRecognizer {
        var now = State.possible
        var stops = 0
        override var isEnabled: Bool { didSet { if !isEnabled { stops += 1 } } }
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            edges = .left
        }
        override var state: State { get { now } set { now = newValue } }
    }

    @Test func itTakesThePagesColorAsTheSwipeBegins() {
        let web = WKWebView(frame: CGRect(origin: .zero, size: size))
        web.underPageBackgroundColor = .black
        let (cards, before, _) = swiped()
        web.addSubview(cards.subviews[0])
        let ground = SwipeGround(), swipe = Swipe()
        ground.attach(to: web)
        swipe.now = .changed
        ground.swiped(swipe)
        #expect(before.backgroundColor == .white)
        swipe.now = .began
        ground.swiped(swipe)
        var white: CGFloat = 1
        before.backgroundColor?.getWhite(&white, alpha: nil)
        #expect(white == 0)
    }

    @Test func theShellsPageIsWatched() {
        let shell = Shell.make()
        shell.loadViewIfNeeded()
        let own = (shell.page.webView.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }
        #expect(!own.isEmpty)
        #expect(shell.ground.swipes.filter { own.contains($0) }.count == own.count)
    }

    private final class Pages: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!)
            task.didReceive(Data("a page".utf8))
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    /// Entries as the web makes them, in one document.
    @Test func aPageThatShowedASecretIsCovered() async throws {
        let setup = WKWebViewConfiguration()
        setup.setURLSchemeHandler(Pages(), forURLScheme: "pages")
        let web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: setup)
        web.underPageBackgroundColor = .black
        func until(_ path: String) async throws {
            for _ in 0..<200 where web.isLoading || web.backForwardList.currentItem?.url.path() != path { try await Task.sleep(for: .milliseconds(20)) }
            try #require(web.backForwardList.currentItem?.url.path() == path)
        }
        func push(_ path: String) async throws {
            _ = try await web.evaluateJavaScript("history.pushState(null, '', '\(path)'); 1")
            try await until(path)
        }
        let picture = UIImage(systemName: "key")?.cgImage
        try #require(picture != nil)
        let ground = SwipeGround(), swipe = Swipe()
        swipe.now = .began
        ground.attach(to: web)
        /// Whether the picture of the page before is still seen as a swipe begins. Its own color need not be opaque.
        func seen() -> Bool {
            let (cards, before, _) = swiped()
            before.layer.contents = picture
            before.backgroundColor = .clear
            let all = cards.subviews[0]
            web.addSubview(all)
            defer { all.removeFromSuperview() }
            ground.swiped(swipe)
            return before.layer.contents != nil
        }
        web.load(URLRequest(url: URL(string: "pages://app/a")!))
        try await until("/a")
        try await push("/b")
        #expect(seen(), "a showed none")
        ground.hides(theEntryOnTheScreen: true)
        // The secret goes, but WebKit may have its picture.
        ground.hides(theEntryOnTheScreen: false)
        _ = try await web.evaluateJavaScript("history.replaceState({}, '', '/b2'); 1")
        try await until("/b2")
        try await push("/c")
        #expect(!seen())
        try await push("/d")
        #expect(!seen(), "WebKit may pass over c")
        // The other edge goes forward, where there is nothing yet.
        swipe.edges = .right
        #expect(seen())
        web.go(to: try #require(web.backForwardList.item(at: -3)))
        try await until("/a")
        #expect(!seen())
        swipe.edges = .left
        #expect(seen())
    }

    @Test func aSwipeThatCannotBeCoveredIsGivenUp() async throws {
        let setup = WKWebViewConfiguration()
        setup.setURLSchemeHandler(Pages(), forURLScheme: "pages")
        let web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: setup)
        web.load(URLRequest(url: URL(string: "pages://app/a")!))
        for _ in 0..<200 where web.isLoading || web.backForwardList.currentItem == nil { try await Task.sleep(for: .milliseconds(20)) }
        let ground = SwipeGround(), swipe = Swipe()
        ground.attach(to: web)
        swipe.now = .began
        ground.swiped(swipe)
        try await Task.sleep(for: .milliseconds(50))
        #expect(swipe.stops == 0, "only a white ground is at stake")
        ground.hides(theEntryOnTheScreen: true)
        _ = try await web.evaluateJavaScript("history.pushState(null, '', '/b'); 1")
        for _ in 0..<200 where web.backForwardList.backItem == nil { try await Task.sleep(for: .milliseconds(20)) }
        ground.swiped(swipe)
        try await Task.sleep(for: .milliseconds(50))
        #expect(swipe.isEnabled && swipe.stops == 1)
    }

    @Test func aSecretIsNotInTheSystemsPictureOfTheApp() throws {
        let shell = Shell.make()
        shell.loadViewIfNeeded()
        let page: [String: Any] = ["key": "a", "index": 0, "scroll": 0, "scope": "s"]
        func covered() -> Bool {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            let top = shell.view.subviews.last
            let isCovered = top?.frame == shell.view.bounds && top?.subviews.isEmpty == true && top?.backgroundColor?.cgColor.alpha == 1
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            #expect(!isCovered || top?.superview == nil)
            return isCovered
        }
        #expect(!covered())
        _ = try shell.bridge.answer("nav.page", page.merging(["private": true]) { $1 })
        #expect(covered())
        // Refused, but taken for a secret.
        #expect(throws: ShellBridge.Refusal.denied) { try shell.bridge.answer("nav.page", page.merging(["private": "yes"]) { $1 }) }
        #expect(covered())
        _ = try shell.bridge.answer("nav.page", page)
        #expect(!covered())
    }

    @Test func fromAFirstPageNoSwipeGoesBack() throws {
        let shell = Shell.make(), bridge = shell.bridge
        shell.loadViewIfNeeded()
        let own = (shell.page.webView.gestureRecognizers ?? []).compactMap { $0 as? UIScreenEdgePanGestureRecognizer }.filter(\.isEnabled)
        func on(_ edge: UIRectEdge) -> Bool { own.contains { $0.edges == edge && $0.isEnabled } }
        let page: [String: Any] = ["key": "a", "index": 0, "scroll": 0, "scope": "s"]
        func say(_ more: [String: Any]) throws { _ = try bridge.answer("nav.page", page.merging(more) { $1 }) }
        try #require(on(.left) && on(.right))
        try say(["first": true])
        #expect(!on(.left) && on(.right))
        // What is open is still closed by a swipe, and the page is a first one after that.
        shell.layersOpen = true
        #expect(!on(.left) && !on(.right) && shell.swipe.isEnabled)
        shell.layersOpen = false
        #expect(!on(.left) && on(.right) && !shell.swipe.isEnabled)
        try say([:])
        #expect(on(.left) && on(.right))
        try say(["first": true])
        #expect(throws: ShellBridge.Refusal.denied) { try say(["first": 1]) }
        #expect(on(.left), "not that of the page before")
        try say(["first": true])
        shell.documentStarts()
        #expect(on(.left))
    }
}

import Foundation
import Testing
import UIKit
@testable import PetalBook

@MainActor struct PageMotionTests {
    private func read(_ json: String) throws -> PageMotion.Told? {
        PageMotion.read(try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
    }

    @Test func whatTheWebSays() throws {
        #expect(try read(#"{"key":"a","index":1,"scroll":0,"scope":"s","how":"open","began":1000,"ms":400,"curve":[0.3,0.35,0.1,1]}"#)
            == .moves(PageMotion(began: 1000, duration: 400, curve: [0.3, 0.35, 0.1, 1])))
        #expect(try read(#"{"how":"back","began":1000}"#) == .moves(PageMotion(how: .back, began: 1000, duration: 320, curve: [0.32, 0.72, 0, 1])))
        #expect(try read(#"{"how":"none"}"#) == .still)
        #expect(try read(#"{"key":"a","index":1,"scroll":200,"scope":"s"}"#) == .nothing)
    }

    @Test(arguments: [#"{"how":"up","began":1}"#, #"{"how":1}"#, #"{"how":"open"}"#, #"{"how":"open","began":"1"}"#,
                      #"{"how":"open","began":1,"ms":0}"#, #"{"how":"open","began":1,"ms":"400"}"#, #"{"how":"open","began":1,"ms":1e9}"#,
                      #"{"how":"open","began":1,"curve":[0.3,0.35,0.1]}"#, #"{"how":"open","began":1,"curve":[2,0,0.1,1]}"#,
                      #"{"how":"open","began":1,"curve":["0",0,0,1]}"#, #"{"how":"open","began":1,"curve":null}"#])
    func whatIsNoMotion(_ json: String) throws {
        #expect(try read(json) == nil)
        #expect(throws: ShellBridge.Refusal.denied) {
            try ShellBridge().answer("nav.page", try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
        }
    }

    @Test func thePageThatStandsIsNotFollowed() {
        #expect(PageMotion(began: 1000).animator(now: Date(timeIntervalSince1970: 1.32), {}) == nil)
        #expect(PageMotion(began: 1000).animator(now: Date(timeIntervalSince1970: 1.3), {}) != nil)
    }

    /// The bar goes with its page: the page on top the whole width, the one below a third, covered by the other.
    @Test func theBarGoesWithItsPage() {
        func away(_ shows: Bool, _ how: PageMotion.How) -> [CGFloat] {
            let place = ShellRules.barAway(shows: shows, how: how, width: 390)
            return [place.x, place.isCovered ? 1 : 0]
        }
        #expect(away(false, .open) == [-130, 1])
        #expect(away(true, .open) == [390, 0])
        #expect(away(false, .back) == [390, 0])
        #expect(away(true, .back) == [-130, 1])
    }

    @Test func aBarThatComesForAnotherReasonMovesAsASheet() throws {
        for (shows, time) in [(true, 0.32), (false, 0.25)] {
            let motion = ShellRules.barMotion(shows: shows), curve = try #require(motion.timingParameters?.cubicTimingParameters)
            #expect(motion.duration == time)
            #expect(curve.controlPoint1 == CGPoint(x: 0.32, y: 0.72) && curve.controlPoint2 == CGPoint(x: 0, y: 1))
        }
    }

    @Test(arguments: [PageMotion.How.open, .back]) func theBarMovesSidewaysAndIsWholeAfterwards(_ how: PageMotion.How) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), shell = Shell.make()
        shell.page.webView.loadHTMLString("", baseURL: nil)
        window.rootViewController = shell
        window.isHidden = false
        window.layoutIfNeeded()
        defer { window.isHidden = true }
        guard window.bounds.width < ShellRules.wide else { return }
        func goes(_ shown: Bool) { shell.set(NavBar(active: "home", visible: shown, unread: 0, canCreate: true)) }
        goes(true)
        for shown in [false, true] {
            shell.pageMotion = PageMotion(how: how, began: Date.now.timeIntervalSince1970 * 1000)
            goes(shown)
            // As it is now on its way to its place, or to where it waits beside the screen.
            let width = shell.tabBar.bounds.width, covered = shown == (how == .back)
            #expect(shell.tabBar.transform == (shown ? .identity : CGAffineTransform(translationX: covered ? -width / 3 : width, y: 0)))
            #expect(shell.tabBar.mask?.frame.maxX == (covered ? shown ? width : width / 3 : nil))
            #expect(shell.tabBar.isUserInteractionEnabled == shown)
            try await eventually("the bar is where it was going") { (shell.tabBar.layer.animationKeys() ?? []).isEmpty && shell.tabBar.mask == nil && shell.tabBar.isHidden != shown }
            #expect(!shown || shell.tabBar.transform.isIdentity)
        }
    }

    /// Back is pressed while the page still comes: the edge of that page goes back from where it is.
    @Test func aMotionCutShortGoesOnFromWhereItIs() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), shell = Shell.make()
        shell.page.webView.loadHTMLString("", baseURL: nil)
        window.rootViewController = shell
        window.isHidden = false
        window.layoutIfNeeded()
        defer { window.isHidden = true }
        guard window.bounds.width < ShellRules.wide else { return }
        func goes(_ shown: Bool, _ how: PageMotion.How? = nil) {
            shell.pageMotion = how.map { PageMotion(how: $0, began: Date.now.timeIntervalSince1970 * 1000, duration: 20_000) }
            shell.set(NavBar(active: "home", visible: shown, unread: 0, canCreate: true))
        }
        goes(true)
        try await eventually("the bar is drawn") { shell.tabBar.layer.presentation() != nil }
        goes(false, .open)
        let cut = try #require(shell.tabBar.mask), width = shell.tabBar.bounds.width
        // Slowed down far, so that even a slow machine finds the edge on its way.
        try await eventually("the edge is well on its way") { (cut.layer.presentation()?.frame.maxX ?? width) < width - 40 }
        let edge = try #require(cut.layer.presentation()).frame.maxX
        #expect(edge < width - 1 && edge > width / 3 + 1)
        goes(true, .back)
        #expect(shell.tabBar.mask === cut)
        // A moment of the way back, in which a jump would be seen.
        try await Task.sleep(for: .milliseconds(50))
        #expect(try #require(cut.layer.presentation()).frame.maxX < width - 1, "it did not jump")
    }

    /// `cubic-bezier` at a time, both from 0 to 1.
    private func bezier(_ c: [Double], _ time: Double) -> Double {
        func at(_ a: Double, _ b: Double, _ s: Double) -> Double { 3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s }
        var low = 0.0, high = 1.0
        for _ in 0..<40 { let s = (low + high) / 2; if at(c[0], c[2], s) < time { low = s } else { high = s } }
        return at(c[1], c[3], low)
    }

    /// Slowed down, as a test may be held up for some frames.
    @Test(arguments: [0.0, 0.25]) func itIsWhereThePageIs(_ late: Double) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), box = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        window.isHidden = false
        window.addSubview(box)
        try await eventually("the box is drawn") { box.layer.presentation() != nil }
        let curve = [0.3, 0.35, 0.1, 1], ms = 2000.0, start = Date.now.timeIntervalSince1970 * 1000 - late * ms
        let animator = try #require(PageMotion(began: start, duration: ms, curve: curve).animator { box.transform.ty = 1000 })
        animator.startAnimation()
        for _ in 0..<8 {
            // A look along the way. It is compared with the time at which it is taken, however late that is.
            try await Task.sleep(for: .milliseconds(150))
            let time = min(1, (Date.now.timeIntervalSince1970 * 1000 - start) / ms), place = Double(box.layer.presentation()?.transform.m42 ?? 0) / 1000
            #expect(abs(place - bezier(curve, time)) < 0.06, "at \(time)")
        }
        animator.stopAnimation(true)
        window.isHidden = true
    }

    /// The first bar of a document of the web is there at once, but not one that comes back with a page.
    @Test(arguments: [false, true]) func theFirstBar(_ moves: Bool) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), shell = Shell.make()
        shell.page.webView.loadHTMLString("", baseURL: nil)
        window.rootViewController = shell
        window.isHidden = false
        window.layoutIfNeeded()
        shell.documentStarts()
        if moves { shell.pageMotion = PageMotion(began: Date.now.timeIntervalSince1970 * 1000) }
        shell.set(NavBar(active: "home", visible: true, unread: 0, canCreate: true))
        #expect(!shell.tabBar.isHidden)
        #expect((shell.tabBar.layer.animationKeys() ?? []).isEmpty == !moves)
        window.isHidden = true
    }

    @Test func onlyTheBarsNextWordGoesWithThePage() async throws {
        let shell = Shell.make()
        let bar: [String: Any] = ["active": "home", "visible": true, "unread": 0, "canCreate": true]
        _ = try shell.bridge.answer("nav.page", ["how": "open", "began": Date.now.timeIntervalSince1970 * 1000, "ms": 400.0, "curve": [0.3, 0.35, 0.1, 1]])
        #expect(shell.pageMotion?.duration == 400)
        // Its scroll has come to rest: that takes nothing back.
        _ = try shell.bridge.answer("nav.page", ["key": "a", "scroll": 20])
        #expect(shell.pageMotion != nil)
        _ = try shell.bridge.answer("nav.bar", bar)
        #expect(shell.pageMotion == nil)
        shell.pageMotion = PageMotion(began: 0)
        _ = try shell.bridge.answer("nav.page", ["how": "none"])
        #expect(shell.pageMotion == nil)
    }
}

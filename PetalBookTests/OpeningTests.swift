import Testing
import UIKit
@testable import PetalBook

@MainActor struct OpeningTests {
    private let window: UIWindow

    /// Longer than `eventually` waits: the limit must not do what the page is to do.
    private static let never = Duration.seconds(600)

    init() throws {
        window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.isHidden = false
    }

    private func show(_ opening: Opening) {
        opening.frame = window.bounds
        window.addSubview(opening)
        window.layoutIfNeeded()
    }

    @Test func itStandsUntilThePageHasSomethingToShow() async throws {
        let opening = Opening(isStill: false, limit: Self.never)
        show(opening)
        // Longer than the mark takes to open: it stands all the same.
        try await Task.sleep(for: .milliseconds(1300))
        #expect(!opening.isLeaving && opening.alpha == 1 && opening.superview === window)
        opening.shown()
        try await eventually("the mark leaves") { opening.isLeaving }
        #expect(!opening.isUserInteractionEnabled)
        try await eventually("the mark is gone") { opening.superview == nil }
    }

    @Test func aFastPageWaitsForTheMark() async throws {
        var isGone = false
        let opening = Opening(isStill: false, limit: Self.never) { isGone = true }, start = ContinuousClock.now
        show(opening)
        opening.shown()
        #expect(!opening.isLeaving)
        try await eventually("the mark leaves") { opening.isLeaving }
        #expect(ContinuousClock.now - start > .milliseconds(650))
        try await eventually("the mark is gone") { isGone }
    }

    @Test func inAWindowMadeAnewTheMarkStandsWhole() async throws {
        let opening = Opening(isStill: false, limit: Self.never)
        show(opening)
        // In the middle of the opening.
        try await Task.sleep(for: .milliseconds(150))
        opening.removeFromSuperview()
        show(opening)
        for part in [opening.bud, opening.left, opening.right] { #expect(part.animationKeys() == nil && part.opacity == 1) }
        #expect(!opening.isLeaving)
        opening.shown()
        try await eventually("the mark leaves") { opening.isLeaving }
    }

    @Test func aPageThatSaysNothingIsNotWaitedForForever() async throws {
        let opening = Opening(isStill: true, limit: .milliseconds(100))
        show(opening)
        #expect(!opening.isLeaving)
        try await eventually("the mark is gone") { opening.superview == nil }
    }

    /// Each document takes back what the one before said, but not the limit.
    @Test func aPageThatIsLoadedAgainAndAgainIsNotWaitedForForever() async throws {
        let opening = Opening(isStill: true, limit: .milliseconds(300))
        show(opening)
        try await eventually("the mark is gone") {
            opening.waits()
            return opening.superview == nil
        }
        #expect(opening.isLeaving)
    }

    /// Time stands still in its layer, so that neither the end of its motion nor that of its fade is ever told.
    @Test func theLimitHoldsWithoutTheEndOfAnyMotion() async throws {
        var times = 0
        let opening = Opening(isStill: false, limit: .milliseconds(1500)) { times += 1 }
        opening.layer.speed = 0
        let start = ContinuousClock.now
        show(opening)
        opening.shown()
        // Longer than the motion, shorter than the limit.
        try await Task.sleep(for: .milliseconds(1000))
        // A machine that slept past the limit can tell nothing here.
        let isLeaving = opening.isLeaving
        if ContinuousClock.now - start < .milliseconds(1500) { #expect(!isLeaving, "the motion ended, so this shows nothing") }
        try await eventually("the mark is gone") { opening.superview == nil }
        #expect(opening.isLeaving && times == 1)
    }

    @Test func theLimitHoldsOutsideAWindow() async throws {
        var times = 0
        let opening = Opening(isStill: false, limit: .milliseconds(300)) { times += 1 }
        show(opening)
        opening.removeFromSuperview()
        try await eventually("the end is told") { times > 0 }
        // Past the second look at the end, which must not tell it again.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(opening.isLeaving && times == 1)
    }

    @Test func withLessMotionItOnlyFades() throws {
        let opening = Opening(isStill: true)
        show(opening)
        for part in [opening.bud, opening.left, opening.right] { #expect(part.animationKeys() == nil) }
        opening.shown()
        #expect(opening.isLeaving && opening.transform == .identity)
    }

    @Test func thePartsOpenAboutTheirFeet() throws {
        let opening = Opening(isStill: false)
        show(opening)
        for (part, delay, scale, degrees) in [(opening.bud, 0.1, 0.35, 0.0), (opening.left, 0.28, 0.2, 48), (opening.right, 0.28, 0.2, -48)] {
            let group = try #require(part.animation(forKey: "open") as? CAAnimationGroup)
            let all = try #require(group.animations as? [CABasicAnimation])
            #expect(all.allSatisfy { $0.beginTime == delay && $0.duration == 0.45 })
            #expect(all.map { $0.fromValue as? Double } == [scale, 0, degrees * .pi / 180])
        }
        // Folded, both leaves point up from the foot they share.
        #expect(opening.left.anchorPoint == opening.right.anchorPoint)
        #expect(abs(opening.left.anchorPoint.x - 0.5) < 0.001 && opening.left.anchorPoint.y > opening.bud.anchorPoint.y)
    }

    /// The drawing's own box: 16 by 18 of 32 units, 1.45 times as large, in the middle.
    @Test func theMarkIsTheBrands() {
        let opening = Opening(isStill: true)
        show(opening)
        let unit = Opening.Mark.size / 32 * 1.45
        let box = [Opening.Mark.bud, Opening.Mark.left, Opening.Mark.right].reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
        #expect(abs(box.width - 16 * unit) < 0.1 && abs(box.height - 18 * unit) < 0.1)
        #expect(abs(box.midX - 66) < 0.1 && abs(box.midY - 66) < 0.1)
        #expect(opening.mark.center == CGPoint(x: window.bounds.midX, y: window.bounds.midY))
    }

    @Test func aPressDoesNotReachThePageUnderIt() {
        let opening = Opening(isStill: true)
        show(opening)
        #expect(window.hitTest(CGPoint(x: 100, y: 300), with: nil) === opening)
        #expect(opening.accessibilityElementsHidden)
    }

    /// Why there are two: `Opening`.
    @Test func theLaunchScreenComesOutInTheSameColor() throws {
        let launch = try #require(UIColor(named: "Launch")), ground = try #require(UIColor(named: "Opening"))
        let shown = try #require(launch.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components)
        let meant = try #require(ground.cgColor.converted(to: CGColorSpace(name: CGColorSpace.displayP3)!, intent: .defaultIntent, options: nil)?.components)
        for (one, other) in zip(shown, meant) { #expect(abs(one - other) < 0.003) }
        #expect((Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])?["UIColorName"] as? String == "Launch")
    }

    @Test func theShellHasItOnceOverEverything() async throws {
        let shell = Shell.make()
        shell.openingLimit = Self.never
        shell.page.webView.loadHTMLString("", baseURL: nil)
        window.rootViewController = shell
        window.layoutIfNeeded()
        let opening = try #require(shell.opening)
        #expect(shell.view.subviews.last === opening && opening.frame == shell.view.bounds)
        #expect(ShellBridge.calls.contains("app.shown"))
        // The page's process ends and the page is loaded again: that load says it, whatever the one before said.
        _ = try shell.bridge.answer("app.shown", [:])
        shell.page.ended()
        // Longer than the mark takes to open: it still waits for the page.
        try await Task.sleep(for: .milliseconds(900))
        #expect(shell.opening === opening && !opening.isLeaving)
        _ = try shell.bridge.answer("app.shown", [:])
        try await eventually("the mark is gone") { shell.opening == nil }
        #expect(opening.superview == nil)
        shell.documentStarts()
        #expect(shell.opening == nil, "a page that is loaded again has none")
        window.rootViewController = nil
    }
}

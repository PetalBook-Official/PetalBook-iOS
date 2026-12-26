import UIKit

/// How the page on the screen comes or goes (`nav.page`), so that the bar moves in step with it.
struct PageMotion: Equatable {
    enum How: String { case open, back }
    var how = How.open
    /// When it started, in ms since 1970.
    var began: Double
    /// How long it takes, in ms, and the four numbers of a CSS `cubic-bezier`: what a web had that does not say them.
    var duration = 320.0
    var curve = [0.32, 0.72, 0, 1]
    /// The web says after it what the bar is to show, once it has drawn the page. A bar that changes later does so for another reason.
    let end = ContinuousClock.now + .milliseconds(250)

    enum Told: Equatable {
        /// The same page: nothing comes.
        case nothing
        /// Another one, without a motion.
        case still
        case moves(PageMotion)
    }

    /// Nil for what is no motion at all.
    static func read(_ payload: [String: Any]) -> Told? {
        guard let given = payload["how"] else { return .nothing }
        if given as? String == "none" { return .still }
        guard let how = (given as? String).flatMap(How.init) else { return nil }
        guard let began = payload["began"] as? Double, began.isFinite else { return nil }
        var motion = PageMotion(how: how, began: began)
        if let given = payload["ms"] {
            guard let ms = given as? Double, (1...5000).contains(ms) else { return nil }
            motion.duration = ms
        }
        if let given = payload["curve"] {
            // As in CSS: time stays between the start and the end, the place may go past them.
            guard let curve = given as? [Double], curve.count == 4, curve.allSatisfy({ abs($0) <= 10 }),
                  (0...1).contains(curve[0]), (0...1).contains(curve[2]) else { return nil }
            motion.curve = curve
        }
        return .moves(motion)
    }

    static func == (one: Self, other: Self) -> Bool { one.how == other.how && one.began == other.began && one.duration == other.duration && one.curve == other.curve }

    /// How much of its time has gone, from 0.
    private func gone(_ now: Date) -> Double { max(0, now.timeIntervalSince1970 * 1000 - began) / duration }
    /// The page stands, or this was about another change.
    func isOver(now: Date = .now) -> Bool { ContinuousClock.now >= end || gone(now) >= 1 }

    /// An animation that is where the page is by now: the web's word takes some milliseconds. Nil once the page stands.
    @MainActor func animator(now: Date = .now, _ changes: @escaping () -> Void) -> UIViewPropertyAnimator? {
        guard !isOver(now: now) else { return nil }
        let gone = gone(now)
        let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: curve[0], y: curve[1]), controlPoint2: CGPoint(x: curve[2], y: curve[3]))
        let animator = UIViewPropertyAnimator(duration: duration / 1000, timingParameters: timing)
        animator.addAnimations(changes)
        if gone > 0 {
            animator.scrubsLinearly = false
            animator.pauseAnimation()
            animator.fractionComplete = gone
        }
        return animator
    }
}

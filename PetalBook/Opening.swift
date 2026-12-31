import OSLog
import UIKit

/// What a cold start shows from the first frame on, over the page and the bar: the mark opens, and then stands until the
/// page has something to show (`app.shown`; Core's docs/design/apps.md §7.10). The system's launch screen before it cannot
/// move and has the same ground without the mark, so nothing jumps.
///
/// The ground is in the assets twice. The system draws the launch screen's color as sRGB and then shows those numbers as
/// Display P3, whatever the color says of itself (measured in simulators with iOS 27.3, on screens with wide colors and
/// without; reported from devices since iOS 18.2). `Launch` has the numbers that come out right that way: those of
/// `Opening` in Display P3, said to be sRGB.
@MainActor final class Opening: UIView {
    /// The flat mark of the brand's `icon-small.svg`, without its square.
    enum Mark {
        static let size = 132.0
        /// From the units of the drawing, 32 to a side, to a layer of `size`.
        private static let toLayer = CGAffineTransform(translationX: -16, y: -15)
            .concatenating(CGAffineTransform(scaleX: 1.45, y: 1.45))
            .concatenating(CGAffineTransform(translationX: 16, y: 16))
            .concatenating(CGAffineTransform(scaleX: size / 32, y: size / 32))
        static let budsFoot = CGPoint(x: 16, y: 20), leavesFoot = CGPoint(x: 16, y: 24)

        static var bud: CGPath {
            path(CGPoint(x: 16, y: 6), (19.5, 9, 21, 12, 21, 15), (21, 18, 19, 20, 16, 20), (13, 20, 11, 18, 11, 15), (11, 12, 12.5, 9, 16, 6))
        }
        static var half: CGPath { path(CGPoint(x: 16, y: 6), (19.5, 9, 21, 12, 21, 15), (21, 18, 19, 20, 16, 20)) }
        static var left: CGPath { path(CGPoint(x: 8, y: 17), (12, 17, 15, 19, 16, 24), (11, 24, 8, 22, 8, 17)) }
        static var right: CGPath { path(CGPoint(x: 24, y: 17), (20, 17, 17, 19, 16, 24), (21, 24, 24, 22, 24, 17)) }

        private static func path(_ start: CGPoint, _ curves: (Double, Double, Double, Double, Double, Double)...) -> CGPath {
            let path = CGMutablePath()
            path.move(to: start, transform: toLayer)
            for c in curves {
                path.addCurve(to: CGPoint(x: c.4, y: c.5), control1: CGPoint(x: c.0, y: c.1), control2: CGPoint(x: c.2, y: c.3), transform: toLayer)
            }
            path.closeSubpath()
            return path
        }

        /// A part that turns and grows about a point of the drawing.
        @MainActor static func part(about foot: CGPoint, _ shapes: (CGPath, UInt32)...) -> CALayer {
            let part = CALayer(), at = foot.applying(toLayer)
            part.anchorPoint = CGPoint(x: at.x / size, y: at.y / size)
            part.frame = CGRect(x: 0, y: 0, width: size, height: size)
            for (path, color) in shapes {
                let shape = CAShapeLayer()
                shape.frame = part.bounds
                shape.path = path
                shape.fillColor = UIColor(red: Double(color >> 16 & 255) / 255, green: Double(color >> 8 & 255) / 255, blue: Double(color & 255) / 255, alpha: 1).cgColor
                part.addSublayer(shape)
            }
            return part
        }
    }

    /// When it came, what it waited for and when it went. A line that comes late says that the main thread was busy.
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "opening")

    let mark = UIView(frame: CGRect(x: 0, y: 0, width: Mark.size, height: Mark.size))
    let bud = Mark.part(about: Mark.budsFoot, (Mark.bud, 0xFFFFFF), (Mark.half, 0xF7B9D8))
    let left = Mark.part(about: Mark.leavesFoot, (Mark.left, 0xFBCFE8))
    let right = Mark.part(about: Mark.leavesFoot, (Mark.right, 0xFBCFE8))
    private let isStill: Bool
    /// When a page that says nothing is waited for no longer.
    private let limit: Duration
    private let gone: () -> Void
    private var hasStarted = false, isOpen = false, isShown = false, isGone = false
    private(set) var isLeaving = false

    init(isStill: Bool = UIAccessibility.isReduceMotionEnabled, limit: Duration = .seconds(10), gone: @escaping () -> Void = {}) {
        self.isStill = isStill
        self.limit = limit
        self.gone = gone
        super.init(frame: .zero)
        backgroundColor = UIColor(named: "Opening")
        // What lies under it is there for a screen reader.
        accessibilityElementsHidden = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        for part in [bud, left, right] { mark.layer.addSublayer(part) }
        addSubview(mark)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        mark.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard !hasStarted else {
            // A window made anew: the mark stands whole, and does not open again.
            for part in [bud, left, right] { part.removeAllAnimations() }
            return
        }
        guard window != nil else { return }
        hasStarted = true
        Self.log.debug("the mark comes")
        Task { [weak self, limit] in
            try? await Task.sleep(for: limit)
            self?.isOver()
            // The fade takes a quarter of a second. Its end is not waited for either.
            try? await Task.sleep(for: .seconds(1))
            self?.goes()
        }
        guard !isStill else { return opened() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.opened() } }
        open(bud, after: 0.1, from: 0.35)
        open(left, after: 0.28, from: 0.2, turned: 48)
        open(right, after: 0.28, from: 0.2, turned: -48)
        CATransaction.commit()
    }

    /// The system draws it by itself, whatever the app does meanwhile, and counts from the first frame that it shows.
    private func open(_ part: CALayer, after delay: Double, from scale: Double, turned degrees: Double = 0) {
        let changes = [("transform.scale", scale), ("opacity", 0), ("transform.rotation.z", degrees * .pi / 180)].map { path, start in
            let change = CABasicAnimation(keyPath: path)
            change.fromValue = start
            change.toValue = path == "transform.rotation.z" ? 0 : 1
            change.beginTime = delay
            change.duration = 0.45
            change.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            change.fillMode = .backwards
            return change
        }
        let all = CAAnimationGroup()
        all.animations = changes
        all.duration = delay + 0.45
        part.add(all, forKey: "open")
    }

    private func opened() {
        Self.log.debug("the mark is open")
        isOpen = true
        leave()
    }

    /// The limit: nothing is waited for any longer, neither the page nor the end of the mark's own motion.
    private func isOver() {
        guard !isLeaving else { return }
        Self.log.debug("the limit is reached, mark open: \(self.isOpen, privacy: .public), page shown: \(self.isShown, privacy: .public)")
        isOpen = true
        isShown = true
        leave()
    }

    /// The page has something to show, or is not waited for.
    func shown() {
        isShown = true
        leave()
    }

    /// The page is loaded anew: what the one before said no longer holds.
    func waits() { isShown = false }

    private func leave() {
        guard isOpen, isShown, !isLeaving else { return }
        isLeaving = true
        Self.log.debug("the mark leaves")
        // A press now is meant for the page that is seen.
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) {
            self.alpha = 0
            if !self.isStill { self.transform = CGAffineTransform(scaleX: 1.12, y: 1.12) }
        } completion: { _ in self.goes() }
    }

    private func goes() {
        guard !isGone else { return }
        isGone = true
        Self.log.debug("the mark is gone")
        removeFromSuperview()
        gone()
    }
}

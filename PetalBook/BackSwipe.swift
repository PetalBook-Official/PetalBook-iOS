import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The system's edge swipe without a page that moves, for while WebKit's own is off (`ShellController.layersOpen`).
final class BackSwipe: UIScreenEdgePanGestureRecognizer, UIGestureRecognizerDelegate {
    /// When the finger came down, in ms since 1970, as the web's `Date.now()` counts.
    private(set) var began = 0

    init() {
        super.init(target: nil, action: nil)
        maximumNumberOfTouches = 1
        delegate = self
        isEnabled = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let first = event.touches(for: self)?.map(\.timestamp).min() {
            began = Self.time(ofTouch: first, uptime: ProcessInfo.processInfo.systemUptime, now: .now)
        }
        super.touchesBegan(touches, with: event)
    }

    /// A touch says when it was in the time since the device started. Rounded down: a little early is safe, late is not.
    static func time(ofTouch timestamp: TimeInterval, uptime: TimeInterval, now: Date) -> Int {
        Int(((now.timeIntervalSince1970 - (uptime - timestamp)) * 1000).rounded(.down))
    }

    /// A page may keep a drag for itself (`preventDefault`), as the editor's sheet over the keyboard does. WebKit says so with
    /// a recognizer of its own, which would end a swipe that has begun. Only a finger that holds or drags something does.
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        other is UILongPressGestureRecognizer || other is UIPanGestureRecognizer
    }

    /// The page's scroller waits for this one, which away from the edge fails at once.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer
    }

    /// As WebKit's own swipe: a tap may go along, and nothing else. A finger that rested may have taken hold of text,
    /// and one gesture has one effect.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }
}

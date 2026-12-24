#if DEBUG
import ObjectiveC
import UIKit

/// Test aid of Debug builds, on with `-PBEdgeTouch 1`: XCTest's finger has no mark that it came from the edge of the
/// screen, and without one no edge recognizer begins. A touch that starts within 20 points of either side gets it here.
/// The mark has no public name, so this must never be in a Release build.
@MainActor enum DebugEdgeTouch {
    private static var key = 0

    static func installIfAsked() {
        guard UserDefaults.standard.bool(forKey: "PBEdgeTouch") else { return }
        for name in ["_edgeType", "_edgeAim"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(UITouch.self, selector) else { continue }
            typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
            let system = unsafeBitCast(method_getImplementation(method), to: Getter.self)
            let marked: @convention(block) (UITouch) -> UInt = { touch in
                nonisolated(unsafe) let touch = touch
                return MainActor.assumeIsolated { startsAtAnEdge(touch) ? 1 : system(touch, selector) }
            }
            method_setImplementation(method, imp_implementationWithBlock(marked))
        }
    }

    /// Where it began decides. The same object can be used for the next finger.
    private static func startsAtAnEdge(_ touch: UITouch) -> Bool {
        if touch.phase == .began {
            let x = touch.location(in: nil).x, width = touch.window?.bounds.width ?? 0
            objc_setAssociatedObject(touch, &key, x < 20 || x > width - 20, .OBJC_ASSOCIATION_RETAIN)
        }
        return objc_getAssociatedObject(touch, &key) as? Bool ?? false
    }
}
#endif

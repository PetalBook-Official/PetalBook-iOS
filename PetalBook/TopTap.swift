import UIKit
import WebKit

/// A tap on the status bar takes the page to its top. The system does it for the page as a whole, but a document scrolls in a
/// box of its own (`data-page-still`), and WebKit keeps such boxes out of it. For as long as there is one, this small view,
/// behind the page and never seen, is the one the system asks, and it moves the box.
@MainActor final class TopTap: UIScrollView, UIScrollViewDelegate {
    private weak var web: WKWebView?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: 10))
        autoresizingMask = .flexibleWidth
        contentInsetAdjustmentBehavior = .never
        contentSize.height = 20
        accessibilityElementsHidden = true
        scrollsToTop = false
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Where more than one view would take the tap, the system may leave it to none.
    func takes(_ on: Bool, for web: WKWebView) {
        self.web = web
        // The system asks only a view that is not at its top.
        contentOffset.y = 5
        scrollsToTop = on
        web.scrollView.scrollsToTop = !on
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        if let web, let box = Self.box(in: web, page: web.scrollView) {
            box.setContentOffset(CGPoint(x: box.contentOffset.x, y: -box.adjustedContentInset.top), animated: true)
        }
        return false
    }

    /// The one in the middle. Between a document's source and its page there is only their divider: then the one beside it.
    static func box(in web: UIView, page: UIScrollView) -> UIScrollView? {
        for part in [0.5, 0.25, 0.75] {
            if let box = box(at: CGPoint(x: web.bounds.width * part, y: web.bounds.height * 0.4), in: web, page: page) { return box }
        }
        return nil
    }

    /// The box that is seen at a place: none where something that does not scroll lies over it. A wide table in a document
    /// scrolls to the side only, and is passed over.
    static func box(at point: CGPoint, in web: UIView, page: UIScrollView) -> UIScrollView? {
        var view = web.hitTest(point, with: nil)
        while let one = view, one !== page, one !== web {
            if let box = one as? UIScrollView, box.contentSize.height > box.bounds.height + 1 { return box }
            view = one.superview
        }
        return nil
    }
}

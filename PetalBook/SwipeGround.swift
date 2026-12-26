import UIKit
import WebKit

/// The color under a page that is swiped away, where WebKit has no picture of the page before, or one that is not to be seen.
///
/// WebKit keeps a picture of each page that was left, but does not show it when that page was scrolled to another place
/// than the one on the screen and the web puts scrolling back itself (`history.scrollRestoration`), when the window had
/// another size then, or once its pictures take more than 50 MB. It then shows plain white, in the dark too. Here that
/// ground gets the page's own color.
///
/// It also covers the picture of an entry that showed a secret once as it was left: a token, a one-time link (`private` of
/// `nav.page`; Core's docs/design/apps.md §7.6).
@MainActor final class SwipeGround: NSObject {
    private weak var web: WKWebView?
    private(set) var swipes: [UIGestureRecognizer] = []
    private let secrets = NSHashTable<WKBackForwardListItem>.weakObjects()
    private var hidesNow = false
    private weak var cover: UIView?

    /// The view the page is in, also after it was made anew.
    func attach(to web: WKWebView) {
        swipes.forEach { $0.removeTarget(self, action: #selector(swiped)) }
        self.web = web
        swipes = (web.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }
        swipes.forEach { $0.addTarget(self, action: #selector(swiped)) }
    }

    /// The entry on the screen shows a secret (`private` of `nav.page`). It stays marked when the secret has gone: WebKit
    /// may still have the picture from before, and a plain ground too many does no harm.
    func hides(theEntryOnTheScreen now: Bool) {
        hidesNow = now
        if now, let item = web?.backForwardList.currentItem { secrets.add(item) }
    }

    /// For the system's picture of the app in the list of recent ones, which it takes right after this.
    func cover(_ view: UIView) {
        guard hidesNow, cover == nil else { return }
        let plain = UIView(frame: view.bounds)
        plain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        plain.backgroundColor = web?.underPageBackgroundColor ?? .systemBackground
        view.addSubview(plain)
        cover = plain
    }

    func uncover() {
        cover?.removeFromSuperview()
        cover = nil
    }

    /// WebKit's own target comes first, so that its views are there. Should that change: once more before they are drawn.
    @objc func swiped(_ swipe: UIGestureRecognizer) {
        guard swipe.state == .began, let web, let swipe = swipe as? UIScreenEdgePanGestureRecognizer else { return }
        let list = web.backForwardList
        let goesBack = swipe.edges == ShellRules.backEdge(web.effectiveUserInterfaceLayoutDirection)
        // All on that side: WebKit may pass over the nearest, one that a script made by itself.
        let isSecret = (goesBack ? list.backList : list.forwardList).contains(where: secrets.contains)
        guard !paint(over: isSecret) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !paint(over: isSecret), isSecret else { return }
            // Rather no swipe than one that shows it.
            swipe.isEnabled = false
            swipe.isEnabled = true
        }
    }

    /// `picture`: also where there is one.
    private func paint(over picture: Bool) -> Bool {
        guard let web, let color = web.underPageBackgroundColor else { return false }
        func find(_ fits: @MainActor (UIView) -> Bool) -> UIView? { Self.ground(in: web, page: web.scrollView, size: web.bounds.size, fits) }
        guard let ground = (picture ? find { $0.layer.contents != nil } : nil) ?? find(Self.isPlain) else { return false }
        ground.layer.contents = nil
        ground.backgroundColor = color
        return true
    }

    static func isPlain(_ view: UIView) -> Bool { view.layer.contents == nil && view.backgroundColor?.cgColor.alpha == 1 }

    /// The view in place of the page before, as large as the page. While no page is swiped the web view holds nothing but
    /// its scroll view.
    static func ground(in view: UIView, page: UIView, size: CGSize, _ fits: @MainActor (UIView) -> Bool = isPlain) -> UIView? {
        for one in view.subviews where one !== page {
            if type(of: one) == UIView.self, one.subviews.isEmpty, fits(one),
               abs(one.bounds.width - size.width) <= 1, abs(one.bounds.height - size.height) <= 1 { return one }
            if let found = ground(in: one, page: page, size: size, fits) { return found }
        }
        return nil
    }
}

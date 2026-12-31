import SwiftUI
import WebKit

/// What the web says of the bar at the bottom of a phone: `nav.bar`, Core's `docs/design/apps.md`.
struct NavBar: Equatable {
    var active = "home"
    var visible = false
    var unread = 0
    var canCreate = false
    /// Whether the page keeps the height of a bar at the bottom free. Nil: an interface that does not say it.
    var room: Bool?
}

/// The entries of the bar, from Core's `web/src/lib/navEntries.json`: the web and the apps have one list.
struct NavEntry: Decodable {
    struct Icon: Decodable { let ios: String }
    let id: String
    let order: Int
    let icon: Icon
    let label: [String: String]
    /// Opens something over the page, and never is the place the person is at.
    let action: String?

    @MainActor private(set) static var all = read(from: Bundle.main.bundleURL.appending(path: "vendor-web"))

    /// Those of the interface that is shown, or the app's own where it has none.
    @MainActor static func use(_ files: URL) {
        let entries = read(from: files)
        all = entries.isEmpty ? read(from: Bundle.main.bundleURL.appending(path: "vendor-web")) : entries
    }

    private static func read(from files: URL) -> [NavEntry] {
        guard let data = try? Data(contentsOf: files.appending(path: "navEntries.json")) else { return [] }
        return ((try? JSONDecoder().decode([NavEntry].self, from: data)) ?? []).sorted { $0.order < $1.order }
    }

    @MainActor var title: String { Self.title(label, in: Words.localization()) ?? id }

    /// An interface that has no names in Traditional Chinese has them in Simplified.
    static func title(_ label: [String: String], in own: String) -> String? {
        let tags = own == "zh-Hant" ? ["zh-TW", "zh-CN"] : own.hasPrefix("zh") ? ["zh-CN"] : []
        return (tags + ["en-US"]).lazy.compactMap { label[$0] }.first
    }
}

enum ScreenSide { case left, right }

/// `insets`, the event: what the page must keep clear, in CSS pixels.
struct ShellInsets: Equatable {
    /// Where the system's status lies in one row that the page's top bar can share: it takes `right` of that row.
    struct Row: Equatable { var top, height, right: CGFloat }
    /// Where the system's buttons of an iPad's window stand: a part of the window's top, and how much of its ends is theirs.
    struct Controls: Equatable { var top, height, left, right: CGFloat }
    var top: CGFloat = 0
    var right: CGFloat = 0
    var bottom: CGFloat = 0
    var left: CGFloat = 0
    var row: Row?
    var controls: Controls?
    var corner: CGFloat = 0
    /// Where our bar has its place: at the side it covers nothing of the page, so the web need not hide it.
    var barAtSide = false

    var payload: [String: Any] {
        var all: [String: Any] = ["top": top, "right": right, "bottom": bottom, "left": left]
        if let row { all["row"] = ["top": row.top, "height": row.height, "right": row.right] }
        if let controls {
            all["controls"] = ["top": controls.top, "height": controls.height, "left": controls.left, "right": controls.right]
        }
        if corner > 0 { all["corner"] = corner }
        if barAtSide { all["bar"] = "side" }
        return all
    }
}

/// Who navigates: under this width the bar at the bottom, from it the web's own sidebar. The same limit as the web's.
enum ShellRules {
    /// A window that is turned, not one that is made wider or narrower by hand.
    static func turns(_ old: CGSize, to new: CGSize) -> Bool {
        old.width != old.height && old.width == new.height && old.height == new.width
    }

    static let wide: CGFloat = 768

    /// At the side a document has the bar too, but at the bottom it leaves no room for it: that also counts in the moment when
    /// the bar changes its place and the web has not heard of it.
    static func showsBar(_ bar: NavBar, width: CGFloat, keyboard: Bool, atSide: Bool = false) -> Bool {
        bar.visible && width < wide && !keyboard && (atSide || bar.room != false)
    }

    /// The height of the web's top bar, §7.8.
    private static let rowHeight: CGFloat = 56
    /// What is under that row where a status lies flat beside it. The system says how much of the window's top such a status
    /// takes, and not where in it the clock is (iOS 27.3: `reservedRegions` gives one frame without margins, `statusBarFrame`
    /// is 2 pt high). With this the bar's buttons stand on the line of the clock. It goes once the system says it.
    private static let underRow: CGFloat = 6

    /// Whether a swipe back that was let go goes through: past half the width, the speed counting for a moment more of
    /// travel. Both are counted away from the edge, so a drag on its way back is given up.
    static func goesBack(travel: CGFloat, speed: CGFloat, width: CGFloat) -> Bool {
        travel > 0 && travel + speed * 0.3 > width / 2
    }

    static func backEdge(_ direction: UIUserInterfaceLayoutDirection) -> UIRectEdge { direction == .rightToLeft ? .right : .left }

    /// What a closed iPhone Duo leaves beside the page: there the system has its bar. Nil where the bar belongs at the bottom.
    static func strip(_ size: CGSize, safe: UIEdgeInsets, edge: ScreenSide?) -> CGRect? {
        guard size.width < wide, let edge else { return nil }
        let width = edge == .right ? safe.right : safe.left
        guard width > 0 else { return nil }
        return CGRect(x: edge == .right ? size.width - width : 0, y: 0, width: width, height: size.height)
    }

    /// What the page keeps clear of beside it: the strip, also while the system names no edge for its bar, or still the other
    /// one. The clock and the camera are there all the same. An ordinary iPhone on its side has an inset on both sides.
    static func side(_ size: CGSize, safe: UIEdgeInsets, edge: ScreenSide?) -> CGRect? {
        if let strip = strip(size, safe: safe, edge: edge) { return strip }
        guard (safe.left > 0) != (safe.right > 0) else { return nil }
        return strip(size, safe: safe, edge: safe.left > 0 ? .left : .right)
    }

    /// Where the bar is while its page is not on the screen (the web's `ui/slide`): a page on top goes the whole width, the one
    /// below gives way by a third and is covered by the other.
    static func barAway(shows: Bool, how: PageMotion.How, width: CGFloat) -> (x: CGFloat, isCovered: Bool) {
        // What is opened comes on top, and what is left by Back was.
        shows == (how == .open) ? (width, false) : (-width / 3, true)
    }

    /// For a dialog or another reason that is no page: as whatever comes from the bottom of the window (Core's motion.md, "Sheets").
    static func barMotion(shows: Bool) -> UIViewPropertyAnimator {
        let ease = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.32, y: 0.72), controlPoint2: CGPoint(x: 0, y: 1))
        return UIViewPropertyAnimator(duration: shows ? 0.32 : 0.25, timingParameters: ease)
    }

    struct Title: Equatable {
        var text: String
        /// Of the font. The bar's own is 10 pt, and does not grow with the size of text.
        var size: CGFloat = 10
    }

    /// The system gives an entry with a long title more of the bar and takes it from the others (iOS 26 and later): beside
    /// "Notifications" the middle one stood 12 pt off the middle, and no setting of the bar changes that. So every title is as
    /// wide as the widest, with hair spaces at both ends, and one that is wider than its share is set smaller.
    static func evenTitles(_ titles: [String], in bar: CGFloat) -> [Title] {
        func width(_ text: String, _ size: CGFloat = 10) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]).width
        }
        // An entry has this much of the bar, measured at 320 to 440 pt (iOS 27.2). The capsule of the selected one is about
        // 32 pt wider than its title: it may reach over the end of its share, but never to the title beside it.
        let room = (bar - 70) / CGFloat(max(titles.count, 1)) - 21
        let wide = min(titles.map { width($0) }.max() ?? 0, room), space = "\u{200A}", pair = width(space + space)
        return titles.map { title in
            let own = width(title)
            if own > wide {
                // Not in proportion: small letters stand further apart.
                let size = stride(from: 9.75, to: 5, by: -0.25).first { width(title, $0) <= wide } ?? 5
                return Title(text: title, size: size)
            }
            let side = String(repeating: space, count: Int(((wide - own) / pair).rounded()))
            return Title(text: side + title + side)
        }
    }

    /// What the menu of an entry is opened from: the system lays a menu over it, and over the entry itself that hid half of the
    /// bar. So it is beside the bar, towards the page. The system puts the middle of the menu on the middle of it, and then
    /// moves the menu, however wide, until it is clear of the safe area: at the side that is the strip.
    static func menuEdge(at entry: CGRect, strip: CGRect?) -> CGRect {
        guard let strip else { return CGRect(x: entry.minX, y: entry.minY - 13, width: entry.width, height: 1) }
        return CGRect(x: strip.minX == 0 ? strip.maxX : strip.minX - 1, y: entry.minY, width: 1, height: entry.height)
    }

    /// A keyboard that stops short of the strip leaves the bar in it.
    static func covers(_ keyboard: CGRect, _ strip: CGRect) -> Bool { keyboard.intersects(strip) }

    enum Cover { case none, part, whole }

    /// How much of the bar at the bottom a keyboard lies over. The row of shortcuts of a hardware keyboard leaves a piece of
    /// the bar. A floating keyboard can be beside the window.
    static func cover(_ keyboard: CGRect, over bar: CGRect) -> Cover {
        guard keyboard.maxY >= bar.maxY, keyboard.intersects(bar) else { return .none }
        return keyboard.contains(bar) ? .whole : .part
    }

    /// A page that shares the status bar has the whole window. Otherwise it starts under the status bar and stays out of
    /// what is beside it, also while the bar is hidden.
    static func webFrame(_ size: CGSize, top: CGFloat, side: CGRect?, shared: Bool) -> CGRect {
        if shared { return CGRect(origin: .zero, size: size) }
        var frame = CGRect(x: 0, y: top, width: size.width, height: size.height - top)
        if let side {
            frame.size.width -= side.width
            if side.minX == 0 { frame.origin.x = side.width }
        }
        return frame
    }

    /// The buttons of an iPad's window, from the safe area that goes under them and the one that goes beside them. Where both
    /// begin at the same height there are none, whatever the one beside keeps clear at the sides: in full screen that is the
    /// round corner, and for a frame after a change still the buttons.
    static func controls(under: UIEdgeInsets, beside: UIEdgeInsets) -> ShellInsets.Controls? {
        let top = beside.top.rounded(), height = under.top.rounded() - top
        guard height > 0 else { return nil }
        // The other side keeps only its round corner clear.
        let atLeft = beside.left >= beside.right
        return .init(top: top, height: height, left: atLeft ? beside.left.rounded() : 0, right: atLeft ? 0 : beside.right.rounded())
    }

    /// How far in the round corners reach, of the two sides the larger, so that both ends of a bar are alike. `beside` is the
    /// safe area that goes beside what stands in the corners; what it has more than the plain one is for them.
    static func corner(safe: UIEdgeInsets, beside: UIEdgeInsets?) -> CGFloat {
        guard let beside else { return 0 }
        return max(0, beside.left - safe.left, beside.right - safe.right).rounded(.up)
    }

    /// `top` and `bottom` are what the app itself would keep clear; `reserved` is what the system says it covers.
    static func insets(shared: Bool, size: CGSize, safe: UIEdgeInsets, top: CGFloat, bottom: CGFloat, reserved: [CGRect],
                       beside: UIEdgeInsets? = nil, controls: ShellInsets.Controls? = nil) -> ShellInsets {
        // A page that has not asked for the whole window begins below the status, and below the buttons.
        guard shared else { return ShellInsets(bottom: bottom.rounded()) }
        var all = ShellInsets(top: top.rounded(), right: safe.right.rounded(), bottom: bottom.rounded(), left: safe.left.rounded())
        all.controls = controls
        // A status that lies flat takes the right end of a strip along the top, as on an open Duo.
        let status = reserved.filter {
            $0.minY <= 0 && $0.maxY <= top + 0.5 && $0.width > $0.height && $0.minX > size.width / 2 && $0.maxX >= size.width - 0.5
        }.first
        // One that is too low for the bar beside it has none: the page begins under it. Where there is a row the bar is in the
        // window's corners; elsewhere it begins below them.
        if let status, all.top >= rowHeight {
            all.row = .init(top: max(0, all.top - rowHeight - underRow), height: rowHeight, right: (size.width - status.minX).rounded())
            all.corner = corner(safe: safe, beside: beside)
        }
        return all
    }

    /// A floating keyboard, or the strip of a keyboard on the desk, covers nothing. The limit is the web's.
    static func isDocked(_ keyboard: CGRect, in view: CGRect) -> Bool {
        keyboard.width > 0 && keyboard.maxY >= view.maxY && view.maxY - keyboard.minY > 120
    }

    /// Nothing for a keyboard that has left the screen: its place means something else once the screen is turned.
    static func kept(_ keyboard: CGRect, on screen: CGRect) -> CGRect { keyboard.minY < screen.maxY ? keyboard : .zero }

    /// What the page keeps clear at the bottom: the bar where the web says that its page leaves room for it, which stays while
    /// a dialog hides the bar, so that the page behind holds still. An interface that does not say it: once the bar was shown.
    static func bottomInset(width: CGFloat, bar: CGFloat, safe: CGFloat, keyboard: Bool, room: Bool) -> CGFloat {
        if keyboard { return 0 }
        return width < wide && room ? bar : safe
    }
}

/// What the page hears of the keyboard: how much of the web view it will cover, and how it gets there.
struct KeyboardMove {
    var height: CGFloat
    var duration: TimeInterval
    /// The four numbers of a CSS `cubic-bezier`.
    var curve: [Double]
    /// When the system announced it, in ms since 1970, as the web's `Date.now()` counts. The page hears of it some
    /// milliseconds later, and the keyboard does not wait. Rounded down: the web does not use a time that lies ahead.
    var began: Int

    init(_ keyboard: CGRect, over web: CGRect, in view: CGRect, duration: TimeInterval, curve: Int, began: Date) {
        height = ShellRules.isDocked(keyboard, in: view) ? keyboard.intersection(web).height.rounded() : 0
        self.duration = duration
        self.curve = Self.bezier(curve)
        self.began = Int((began.timeIntervalSince1970 * 1000).rounded(.down))
    }

    /// The keyboard's curve, 7, has no public name. What follows `keyboardLayoutGuide` moves with a critically damped spring of
    /// mass 1 and stiffness 555 for 383 ms (iOS 27.3): `1 - (1 + 9.03 s) e^(-9.03 s)`, with `s` from 0 to 1. The four numbers
    /// are the nearest to it, at most 2.6 % away. `UIView` given the 7 moves with another spring, for 500 ms.
    static func bezier(_ curve: Int) -> [Double] {
        switch UIView.AnimationCurve(rawValue: curve) {
        case .easeInOut: [0.42, 0, 0.58, 1]
        case .easeIn: [0.42, 0, 1, 1]
        case .easeOut: [0, 0, 0.58, 1]
        case .linear: [0, 0, 1, 1]
        default: [0.3, 0.54, 0.09, 0.99]
        }
    }
}

/// Has the size of a layout guide, and says when that changes.
private final class GuideWatch: UIView {
    var changed: () -> Void = {}

    func watch(_ guide: UILayoutGuide) {
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: guide.leadingAnchor), trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            topAnchor.constraint(equalTo: guide.topAnchor), bottomAnchor.constraint(equalTo: guide.bottomAnchor)])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        changed()
    }
}

/// One web view for the whole window, replaced only when an update of the interface does not start, and the system's bar over it where the window is narrow.
final class ShellController: UIViewController, UITabBarDelegate {
    let page: WebPageModel
    let bridge: ShellBridge
    let tabBar = UITabBar()
    /// Of the place whose page this is.
    var newer: NewerData?
    /// The swipe back while the web has a layer open. It is of the whole window: it also starts beside the page, and stays
    /// when the web view is replaced.
    let swipe = BackSwipe()
    /// `nav.layers`: something of the web's is open over its page. Then back closes it and the page stays, so WebKit's
    /// swipe, which moves the page, is off and ours is on. Never told: as before.
    var layersOpen = false {
        didSet {
            holdPageSwipes()
            if let view = viewIfLoaded { swipe.edges = ShellRules.backEdge(view.effectiveUserInterfaceLayoutDirection) }
            swipe.isEnabled = layersOpen
        }
    }
    /// `first` of `nav.page`: a place of the bar or the settings' own list. A swipe does not go back from there.
    var pageIsFirst = false {
        didSet { if pageIsFirst != oldValue { holdPageSwipes() } }
    }
    private var backs = 0
    /// WebKit's swipes that are off while a layer is open or on a first page.
    private var heldSwipes: [UIGestureRecognizer] = []
    /// In place of the bar where a closed Duo has a strip for it. No other device ever makes one.
    private(set) var systemBar: SystemBar?
    /// What New offers, `menu.choose`.
    let choices = ChoiceMenu()
    private var strip: CGRect?
    /// The one of the two that was last shown or hidden.
    private weak var navigation: UIView?
    /// Nothing to see: it goes with the keyboard, `keyboardMoves`.
    let companion = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    /// The page asked for the whole window: `statusbar.share`.
    private var shares = false
    /// The window as it was last laid out, and the wait for it to stand still.
    private var shape: Shape?
    private var settlingShape: Task<Void, Never>?
    /// An iPhone Duo: it has a hinge, or the system has asked for a vertical bar.
    var hasSideBars = false
    private var bar = NavBar()
    private var barWasShown = false
    private struct Titled: Equatable { let width: CGFloat, isLow: Bool }
    /// What the titles of the bar are made for.
    private var titled: Titled?
    private var barIsShown = false
    /// On the screen, as last told.
    private var keyboardFrame = CGRect.zero
    private var keyboard = false { didSet { offersUndo() } }
    /// The page needs no help of the system to show what is written in: `data-page-still`.
    var pageIsStill = false { didSet { topTap.takes(pageIsStill, for: page.webView) } }
    private let topTap = TopTap()
    /// Over everything at a cold start, until the page has something to show.
    private(set) var opening: Opening?
    var openingLimit = Duration.seconds(10)
    /// The page has said `app.shown`: from then on it hears `nav.open`.
    var pageIsShown = false
    private var pan: NSKeyValueObservation?
    private var slide: UIViewPropertyAnimator?
    /// How the page that comes moves, until the bar has followed it.
    var pageMotion: PageMotion?
    let ground = SwipeGround()
    private var barIsCovered = false
    private var veil: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var colorSources: [NSKeyValueObservation] = []
    private var colorLink: CADisplayLink?
    private var colorEnd: CFTimeInterval?
    private var colorSettled: CFTimeInterval?
    private(set) var colorReads = 0
    /// The web said its colors (`theme.colors`): the page is not asked for its ground any more.
    private(set) var hasColors = false
    var followsColor: Bool { colorLink != nil }

    init(page: WebPageModel, bridge: ShellBridge) {
        self.page = page
        self.bridge = bridge
        super.init(nibName: nil, bundle: nil)
        bridge.shell = self
        page.ended = { [weak self] in self?.documentStarts() }
        page.replaced = { [weak self] old in
            guard let self, isViewLoaded else { return }
            old.removeFromSuperview()
            takeEntries()
            documentStarts()
            showPage()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Of the page as it was before the window turned.
    private(set) var picture: UIView?
    var pictureLimit = Duration.milliseconds(800)

    override func viewDidLoad() {
        super.viewDidLoad()
        // Above the page, behind the clock: in the ground of the palette.
        view.backgroundColor = Look.shared.color(\.ground)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (shell: Self, _: UITraitCollection) in shell.followPageColor() }
        companion.isUserInteractionEnabled = false
        view.addSubview(companion)
        view.addSubview(choices)
        view.addSubview(tabBar)
        watchCorners()
        swipe.addTarget(self, action: #selector(swipeMoves))
        view.addGestureRecognizer(swipe)
        showPage()
        tabBar.delegate = self
        tabBar.tintColor = Look.shared.color(\.accent)
        tabBar.itemPositioning = .fill
        // In a narrow window of an iPad too: the icon above the word.
        tabBar.traitOverrides.horizontalSizeClass = .compact
        takeEntries()
        tabBar.isHidden = true
        if #available(iOS 27.1, *) {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (shell: Self, _: UITraitCollection) in
                shell.view.setNeedsLayout()
            }
            // A Duo that starts open asks for no vertical bar before it is first closed. Its hinge is known at once.
            view.addInteraction(UIHingeInteraction { [weak self] _, update in
                if update.hinge != nil { self?.hasSideBars = true }
            })
        }
        if #unavailable(iOS 26) {
            // The bar has no scroll view to watch.
            let look = UITabBarAppearance()
            look.configureWithDefaultBackground()
            tabBar.standardAppearance = look
            tabBar.scrollEdgeAppearance = look
        }
        let opening = Opening(limit: openingLimit) { [weak self] in self?.opening = nil }
        opening.frame = view.bounds
        view.addSubview(opening)
        self.opening = opening
        NotificationCenter.default.addObserver(self, selector: #selector(goesAway), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(comesBack), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    /// Only for an interface that does not say its colors (`theme.colors`); one that does is not read.
    /// The page takes a new color some frames after the app does, and WebKit did not tell the observers of
    /// `underPageBackgroundColor` (seen on iPadOS 27.2). So it is read in each frame until it has changed and stayed
    /// for a third of a second, or for two seconds, and then no more.
    private func followPageColor() {
        guard !hasColors else { return }
        colorEnd = nil
        colorSettled = nil
        guard colorLink == nil else { return }
        colorLink = CADisplayLink(target: self, selector: #selector(colorFrame))
        colorLink?.add(to: .main, forMode: .common)
    }

    @objc private func colorFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let end = colorEnd ?? now + 2
        colorEnd = end
        // While it loads, the first color may be another than the page's.
        if readPageColor(), !page.webView.isLoading { colorSettled = now + 0.35 }
        guard now >= min(end, colorSettled ?? end) else { return }
        link.invalidate()
        colorLink = nil
    }

    /// Whether it was a new one.
    private func readPageColor() -> Bool {
        guard !hasColors else { return false }
        colorReads += 1
        let color = page.webView.underPageBackgroundColor
        guard view.backgroundColor != color else { return false }
        view.backgroundColor = color
        view.window?.backgroundColor = color
        return true
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        view.window?.overrideUserInterfaceStyle = Theme.saved.style
        // Seen while the window turns and this view has not its new size yet. Black without it.
        view.window?.backgroundColor = view.backgroundColor
    }

    // MARK: Turning

    /// The page takes its new layout some frames after the window has turned, all at once. So a picture of the old
    /// layout lies over it meanwhile, and fades when the new one is drawn.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // In the background the system turns the app only to take its own pictures.
        // The entry it belongs to moves.
        choices.dismiss()
        // Made for the width that goes.
        tabBar.mask = nil
        guard ShellRules.turns(view.bounds.size, to: size), UIApplication.shared.applicationState != .background else { return }
        holdPicture()
        coordinator.animate { [weak self] _ in
            // The new size first, from the window down: what is waited for is a page of that size.
            self?.view.window?.layoutIfNeeded()
            self?.letPictureGo()
        }
    }

    private func holdPicture() {
        dropPicture()
        guard page.webView.window != nil, let old = page.webView.snapshotView(afterScreenUpdates: false) else { return }
        old.frame = page.webView.frame
        let ground = UIView(frame: view.bounds)
        ground.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        ground.backgroundColor = view.backgroundColor
        ground.isUserInteractionEnabled = false
        ground.accessibilityElementsHidden = true
        ground.addSubview(old)
        view.insertSubview(ground, aboveSubview: page.webView)
        picture = ground
        // A page that hangs must not stay behind its picture. (A Duo's page hears late what to keep clear of.)
        let limit = hasSideBars ? pictureLimit + .milliseconds(700) : pictureLimit
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            self?.fade(ground)
        }
    }

    private func letPictureGo() {
        guard let picture else { return }
        Task { [weak self] in
            // Each change of the window ends the wait before it and starts one of its own.
            while let wait = self?.settlingShape { await wait.value }
            guard let web = self?.page.webView else { return }
            // WebKit answers when the page has drawn itself as it now is. The image itself is not used.
            let one = WKSnapshotConfiguration()
            one.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
            _ = try? await web.takeSnapshot(configuration: one)
            self?.fade(picture)
        }
    }

    private func fade(_ old: UIView) {
        guard picture === old, old.alpha == 1 else { return }
        if UIAccessibility.isReduceMotionEnabled { return dropPicture() }
        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { old.alpha = 0 } completion: { [weak self] _ in
            if self?.picture === old { self?.dropPicture() }
        }
    }

    @objc private func goesAway() {
        dropPicture()
        ground.cover(view)
    }

    @objc private func comesBack() { ground.uncover() }

    private func dropPicture() {
        picture?.removeFromSuperview()
        picture = nil
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        strip = ShellRules.strip(size, safe: view.safeAreaInsets, edge: barEdge)
        // Only what changed is set: each of these asks for another layout.
        let side = ShellRules.side(size, safe: view.safeAreaInsets, edge: barEdge)
        let frame = ShellRules.webFrame(size, top: topInset, side: side, shared: shares)
        if page.webView.frame != frame { page.webView.frame = frame }
        titleEntries()
        let height = tabBar.sizeThatFits(size).height
        tabBar.bounds.size = CGSize(width: size.width, height: height)
        tabBar.center = CGPoint(x: size.width / 2, y: size.height - height / 2)
        if let strip {
            if systemBar == nil { addSystemBar() }
            systemBar?.layer.strip = strip
        }
        // The window can turn or change its size without a word from the keyboard.
        keyboard = isKeyboardDocked
        veilBar(after: 0)
        update(animated: false)
    }

    /// Not every web page leaves room for the status bar, and none for the buttons of an iPad's window.
    private var topInset: CGFloat { systemCorners(view)?.under.top ?? view.safeAreaInsets.top }

    /// The safe area that goes under what stands in the window's corners, and the one that goes beside it. None before iOS 26.
    /// A test stands in for the system here.
    var systemCorners: (UIView) -> (under: UIEdgeInsets, beside: UIEdgeInsets)? = { view in
        guard #available(iOS 26, *) else { return nil }
        return (view.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)), view.edgeInsets(for: .safeArea(cornerAdaptation: .horizontal)))
    }

    /// The window's buttons can come and go, or their room change, some milliseconds after the window has its new size, and
    /// nothing else asks for a layout then.
    private func watchCorners() {
        // As in `windowControls`: no other window has buttons to wait for.
        guard #available(iOS 26, *), traitCollection.userInterfaceIdiom == .pad else { return }
        for axis in [UIView.LayoutRegion.AdaptivityAxis.vertical, .horizontal] {
            let watch = GuideWatch()
            view.insertSubview(watch, at: 0)
            watch.watch(view.layoutGuide(for: .safeArea(cornerAdaptation: axis)))
            watch.changed = { [weak self] in self?.view.setNeedsLayout() }
        }
    }

    /// Only an iPad's window has them, and the system does not say so itself. The numbers alone would mislead: on a phone on
    /// its side the two safe areas differ too, for the round corners.
    private var windowControls: ShellInsets.Controls? {
        guard traitCollection.userInterfaceIdiom == .pad, let corners = systemCorners(view) else { return nil }
        return ShellRules.controls(under: corners.under, beside: corners.beside)
    }

    /// The side the system puts its vertical bar on, as on a closed iPhone Duo.
    private var barEdge: ScreenSide? { systemEdge(traitCollection) }

    /// A test stands in for the system here: the trait cannot be set.
    var systemEdge: (UITraitCollection) -> ScreenSide? = { traitCollection in
        guard #available(iOS 27.1, *), traitCollection.verticalBarEdge != .unspecified else { return nil }
        let rightToLeft = traitCollection.layoutDirection == .rightToLeft
        return (traitCollection.verticalBarEdge == .trailing) != rightToLeft ? .right : .left
    }

    private var reserved: [CGRect] { systemReserved(view) }

    /// A stand-in for the system here too.
    var systemReserved: (UIView) -> [CGRect] = { view in
        guard #available(iOS 27.1, *) else { return [] }
        return view.reservedRegions(kind: .occlusion).map(\.frame)
    }

    private func addSystemBar() {
        let system = SystemBar { [weak self] item in
            guard let self else { return }
            tabBar.selectedItem = item
            tabBar(tabBar, didSelect: item)
        }
        addChild(system)
        for (inner, outer) in [(system.layer, view!), (system.view!, system.layer)] {
            inner.frame = outer.bounds
            inner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        system.layer.addSubview(system.view)
        view.insertSubview(system.layer, belowSubview: tabBar)
        system.didMove(toParent: self)
        system.layer.isHidden = true
        systemBar = system
        showInStrip()
    }

    private func showInStrip() {
        systemBar?.show(tabBar.items ?? [], selected: tabBar.selectedItem)
    }

    private func showPage() {
        ground.attach(to: page.webView)
        view.insertSubview(page.webView, at: 0)
        topTap.frame.size.width = view.bounds.width
        view.insertSubview(topTap, at: 0)
        topTap.takes(pageIsStill, for: page.webView)
        view.setNeedsLayout()
        pan = page.webView.scrollView.observe(\.contentOffset) { [weak self] scroll, _ in
            MainActor.assumeIsolated { self?.holdStill(scroll) }
        }
        colorSources = [
            page.webView.observe(\.isLoading, options: .initial) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.followPageColor() }
            },
            page.webView.observe(\.underPageBackgroundColor) { [weak self] _, _ in
                MainActor.assumeIsolated { _ = self?.readPageColor() }
            },
            // For colors that such an interface changes alone, if it says so with `theme-color`.
            page.webView.observe(\.themeColor) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.followPageColor() }
            },
        ]
    }

    /// As the keyboard comes the system moves the page up to show the cursor, and with it the buttons at the top. A page that
    /// does this itself would take it back, and the buttons would be seen to jump. Only with the keyboard there: a page
    /// that is left for a list finds the list where it was.
    private func holdStill(_ scroll: UIScrollView) {
        guard pageIsStill, keyboard, scroll.zoomScale == 1, scroll.contentOffset != .zero else { return }
        scroll.contentOffset = .zero
    }

    /// The entries of the interface that is shown.
    func takeEntries() {
        tabBar.items = NavEntry.all.enumerated().map { index, entry in
            let item = UITabBarItem(title: entry.title, image: UIImage(systemName: entry.icon.ios), tag: index)
            item.accessibilityLabel = entry.title
            item.selectedImage = UIImage(systemName: entry.icon.ios + ".fill") ?? item.image
            return item
        }
        paintCounts()
        titled = nil
        titleEntries()
        showInStrip()
    }

    /// On a small iPhone on its side the titles stand beside the icons, and the system makes the bar as wide as they are.
    private func titleEntries() {
        guard #available(iOS 26, *) else { return }
        let new = Titled(width: view.bounds.width, isLow: traitCollection.verticalSizeClass == .compact)
        guard new != titled else { return }
        titled = new
        let names = NavEntry.all.map(\.title)
        let titles = new.isLow ? names.map { ShellRules.Title(text: $0) } : ShellRules.evenTitles(names, in: new.width)
        for (item, title) in zip(tabBar.items ?? [], titles) {
            item.title = title.text
            for state in [UIControl.State.normal, .selected] {
                var look = item.titleTextAttributes(for: state) ?? [:]
                look[.font] = title.size == 10 ? nil : UIFont.systemFont(ofSize: title.size, weight: .semibold)
                item.setTitleTextAttributes(look, for: state)
            }
        }
    }

    // MARK: The web's word

    func set(_ new: NavBar) {
        let first = !barWasShown, moved = new.active != bar.active
        bar = new
        if new.visible { barWasShown = true }
        for (index, entry) in NavEntry.all.enumerated() {
            guard let item = tabBar.items?[index] else { continue }
            if entry.id == "notifications" { item.badgeValue = new.unread == 0 ? nil : new.unread > 99 ? "99+" : String(new.unread) }
            if entry.id == "new" { dim(item, !new.canCreate, symbol: entry.icon.ios) }
        }
        // A new count is no answer to a press.
        if moved || settling == nil { selectActive() }
        showInStrip()
        update(animated: !first || pageMotion != nil, along: pageMotion)
        pageMotion = nil
    }

    /// A new document: it says anew what the bar is to show.
    func documentStarts() {
        Opening.log.debug("a document starts, under the mark: \(self.opening != nil, privacy: .public)")
        pageIsShown = false
        opening?.waits()
        choices.dismiss()
        bridge.documentEnds()
        bar = NavBar()
        barWasShown = false
        layersOpen = false
        pageIsFirst = false
        ground.hides(theEntryOnTheScreen: false)
        pageIsStill = false
        pageMotion = nil
        share(false)
        forgetColors()
    }

    /// A document that starts has not said its colors yet: until it does, the ground of its page is followed, as for an
    /// interface that never says them. What is drawn stays as it is.
    func forgetColors() {
        hasColors = false
    }

    /// The other place is opened: the ground of the opening comes over the page and the bar. The next page begins under its own
    /// `Opening`, which has the same ground, so nothing else is seen between the two.
    func cover() async {
        // What the page of this place asked for must not open over the other one.
        bridge.placeGoes()
        guard isViewLoaded, opening?.isLeaving != false else { return }
        view.endEditing(true)
        choices.dismiss()
        let cover = UIView(frame: view.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = UIColor(named: "Opening")
        cover.accessibilityElementsHidden = true
        view.addSubview(cover)
        guard view.window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        cover.alpha = 0
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) { cover.alpha = 1 } completion: { _ in done.resume() }
        }
    }

    func share(_ on: Bool) {
        shares = on
        view.setNeedsLayout()
        view.layoutIfNeeded()
        update(animated: false)
    }

    func set(_ theme: Theme) {
        theme.save()
        guard let window = view.window, window.overrideUserInterfaceStyle != theme.style else { return }
        recolor { window.overrideUserInterfaceStyle = theme.style }
    }

    // MARK: The colors

    /// `theme.colors`: at every load, and as soon as another palette is chosen.
    func set(_ palette: AppPalette) {
        let first = !hasColors
        hasColors = true
        colorLink?.invalidate()
        colorLink = nil
        guard Look.shared.take(palette) || first, isViewLoaded else { return }
        recolor(paint)
    }

    /// A change of colors takes as long as the page's own, which is made at the same moment: 200 ms, easing out.
    private func recolor(_ change: @escaping () -> Void) {
        let time = Look.change
        guard time > 0, let window = view.window else { return change() }
        // The grounds, which are the app's own. What the system draws on its material, the bar's signs and the shade at the
        // top, it changes at once and in its own way: a picture of the bar that fades into the new one shows the
        // material as a grey square meanwhile.
        UIView.animate(withDuration: time, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) {
            change()
            window.updateTraitsIfNeeded()
        }
    }

    private func paint() {
        let ground = Look.shared.color(\.ground), accent = Look.shared.color(\.accent)
        view.backgroundColor = ground
        view.window?.backgroundColor = ground
        page.webView.backgroundColor = ground
        tabBar.tintColor = accent
        systemBar?.viewIfLoaded?.tintColor = accent
        paintCounts()
        showInStrip()
    }

    private func paintCounts() {
        let ground = Look.shared.color(\.danger), text = Look.shared.color(\.onDanger)
        for item in tabBar.items ?? [] {
            item.badgeColor = ground
            item.setBadgeTextAttributes([.foregroundColor: text], for: .normal)
        }
    }

    /// Only the names change: the entries stay as they are, with their marks and the one that is selected.
    func nameEntries() {
        let names = NavEntry.all.map { $0.title }
        guard isViewLoaded, tabBar.items?.map({ $0.accessibilityLabel ?? "" }) != names else { return }
        for (item, name) in zip(tabBar.items ?? [], names) {
            item.title = name
            item.accessibilityLabel = name
            if item.accessibilityValue != nil { item.accessibilityValue = String(localized: "Not available here", bundle: Words.bundle) }
        }
        titled = nil
        titleEntries()
        showInStrip()
    }

    // MARK: The bar

    var insets: ShellInsets {
        // The bar in the strip covers nothing at the bottom.
        let bottom = ShellRules.bottomInset(width: view.bounds.width, bar: tabBar.bounds.height, safe: view.safeAreaInsets.bottom,
                                            keyboard: keyboard, room: (bar.room ?? barWasShown) && strip == nil)
        var all = ShellRules.insets(shared: shares, size: view.bounds.size, safe: view.safeAreaInsets, top: topInset, bottom: bottom,
                                    reserved: reserved, beside: systemCorners(view)?.beside, controls: windowControls)
        all.barAtSide = strip != nil
        return all
    }

    private struct Shape: Equatable {
        let size: CGSize
        let safe: UIEdgeInsets
        let top: CGFloat
        let reserved: [CGRect]
        let edge: ScreenSide?
    }

    /// Opening, closing and turning pass through states that hold old values beside new ones, over most of a second.
    /// On a Duo they are told once the window has stood still.
    private func tellInsets() {
        let now = Shape(size: view.bounds.size, safe: view.safeAreaInsets, top: topInset, reserved: reserved, edge: barEdge)
        let moved = shape != nil && shape != now
        shape = now
        if barEdge != nil { hasSideBars = true }
        if !hasSideBars {
            settlingShape?.cancel()
            settlingShape = nil
        } else if moved {
            settlingShape?.cancel()
            settlingShape = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                settlingShape = nil
                // What the system reserves can change with no layout to say so. Laying out again also tells, and this
                // is not one more change to wait for.
                shape = nil
                view.setNeedsLayout()
                view.layoutIfNeeded()
            }
        }
        if settlingShape == nil { bridge.setInsets(insets) }
    }

    /// Dimmed, but it still takes a press: the web then says why there is nothing to make here.
    private func dim(_ item: UITabBarItem, _ dimmed: Bool, symbol: String) {
        let image = UIImage(systemName: symbol)
        item.image = dimmed ? image?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal) : image
        item.selectedImage = item.image
        var look = item.titleTextAttributes(for: .normal) ?? [:]
        look[.foregroundColor] = dimmed ? UIColor.tertiaryLabel : nil
        item.setTitleTextAttributes(look, for: .normal)
        item.accessibilityValue = dimmed ? String(localized: "Not available here", bundle: Words.bundle) : nil
    }

    private func selectActive() {
        settling?.cancel()
        settling = nil
        tabBar.selectedItem = NavEntry.all.firstIndex { $0.id == bar.active }.flatMap { tabBar.items?[$0] }
        showInStrip()
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        let entry = NavEntry.all[item.tag]
        bridge.send("nav.select", ["id": entry.id])
        settling?.cancel()
        if entry.action != nil {
            selectActive()
            // The system selects what was pressed once more after this. A menu over the bar would leave it so.
            Task { if settling == nil { selectActive() } }
            return
        }
        showInStrip()
        // The web says where it went. When it stays where it is, so does the bar.
        settling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.selectActive() }
        }
    }

    /// The system's menu at an entry of the bar that is shown. It fails where there is none: the web then shows its own.
    func choose(_ all: [Choice], at entry: String) async throws -> String? {
        guard barIsShown, !barIsCovered, let index = NavEntry.all.firstIndex(where: { $0.id == entry }), let place = place(ofEntry: index) else {
            throw ChoiceMenu.Failure.notShown
        }
        choices.frame = ShellRules.menuEdge(at: place, strip: strip)
        // The system takes the place that was last drawn: without this the menu opened in the corner of the screen.
        CATransaction.flush()
        return try await choices.ask(all)
    }

    /// Where the system has put an entry. It does not say it of every bar: then the middle of the entry's share.
    func place(ofEntry index: Int) -> CGRect? {
        guard let count = tabBar.items?.count, index < count else { return nil }
        if let strip {
            if let place = systemBar?.place(of: index, in: view), strip.intersects(place) { return place }
            return CGRect(x: strip.minX, y: strip.midY, width: strip.width, height: 0)
        }
        if let place = tabBar.items?[index].frame(in: view), !place.isEmpty, tabBar.frame.intersects(place) { return place }
        let width = tabBar.bounds.width / CGFloat(count)
        let fromLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? count - 1 - index : index
        return CGRect(x: CGFloat(fromLeft) * width, y: tabBar.frame.minY, width: width, height: tabBar.bounds.height - view.safeAreaInsets.bottom)
    }

    private func update(animated: Bool, with curve: UIViewPropertyAnimator? = nil, along page: PageMotion? = nil) {
        tellInsets()
        let nav: UIView = strip == nil ? tabBar : systemBar?.layer ?? tabBar
        // Opened or closed: the other one goes at once.
        let changed = navigation != nil && navigation !== nav
        if changed {
            slide?.stopAnimation(true)
            navigation?.isHidden = true
        }
        navigation = nav
        let shows = ShellRules.showsBar(bar, width: view.bounds.width, keyboard: keyboardHides, atSide: strip != nil)
        guard changed || shows != barIsShown else { return }
        barIsShown = shows
        // On its way out it hears no press: one is meant for the page that covers it, and a mask does not stop it.
        nav.isUserInteractionEnabled = shows
        if !shows || changed { choices.dismiss() }
        // With its page, or down and out. In the strip the system holds its bar in place against any move: there it comes with a
        // fade and goes at once, as what the system draws of a pressed entry does not fade with it.
        let size = tabBar.bounds.size, page = page.flatMap { $0.isOver() ? nil : $0 }
        let away = page.map { ShellRules.barAway(shows: shows, how: $0.how, width: size.width) }
        let place = { [tabBar] (shown: Bool) in
            guard nav === tabBar else { return nav.alpha = shown ? 1 : 0 }
            nav.transform = shown ? .identity : away.map { CGAffineTransform(translationX: $0.x, y: 0) } ?? CGAffineTransform(translationX: 0, y: size.height)
        }
        // Up to the edge of the page on top, and with room for the shadow elsewhere.
        let uncovered = { (whole: Bool) in CGRect(x: -size.width, y: -50, width: size.width * (whole ? 2 : 4 / 3), height: size.height + 100) }
        guard animated, !changed, shows || nav === tabBar, !UIAccessibility.isReduceMotionEnabled else {
            slide?.stopAnimation(true)
            tabBar.mask = nil
            place(shows)
            nav.isHidden = !shows
            return
        }
        slide?.stopAnimation(true)
        if away?.isCovered != true || nav !== tabBar {
            tabBar.mask = nil
        } else if tabBar.mask == nil {
            let cut = UIView(frame: uncovered(!nav.isHidden))
            cut.backgroundColor = .black
            tabBar.mask = cut
        }
        // (A motion that another one cut short goes on from where it is, and so does its edge.)
        if nav.isHidden { place(false) }
        nav.isHidden = false
        let move = { [tabBar] in
            place(shows)
            tabBar.mask?.frame = uncovered(shows)
        }
        let animator = page?.animator(move) ?? {
            let animator = curve ?? ShellRules.barMotion(shows: shows)
            animator.addAnimations(move)
            return animator
        }()
        slide = animator
        animator.addCompletion { [tabBar] _ in
            tabBar.mask = nil
            if !self.barIsShown { nav.isHidden = true }
        }
        animator.startAnimation()
    }

    /// In the strip the bar gives way to a keyboard that covers it. At the bottom it holds still and the keyboard lies over
    /// it, unless that would leave a piece of the bar.
    private var keyboardHides: Bool {
        strip.map { keyboard && ShellRules.covers(keyboardInView, $0) } ?? (cover == .part)
    }

    private var cover: ShellRules.Cover {
        let height = tabBar.bounds.height
        return ShellRules.cover(keyboardInView, over: CGRect(x: 0, y: view.bounds.maxY - height, width: view.bounds.width, height: height))
    }

    /// The keyboard lets through what is under it. Once it covers the bar, the bar is not drawn; as it goes, the bar is there
    /// from the first moment. The system tells of the keyboard within its animation, which would fade the bar in.
    private func veilBar(after delay: TimeInterval) {
        let covered = strip == nil && cover == .whole
        guard covered != barIsCovered else { return }
        barIsCovered = covered
        veil?.cancel()
        let draw = { [tabBar] (alpha: CGFloat) in UIView.performWithoutAnimation { tabBar.alpha = alpha } }
        guard covered else { return draw(1) }
        choices.dismiss()
        guard delay > 0 else { return draw(0) }
        veil = Task {
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { draw(0) }
        }
    }

    private var keyboardInView: CGRect {
        guard let screen = view.window?.screen else { return .zero }
        return view.convert(keyboardFrame, from: screen.coordinateSpace)
    }

    private var isKeyboardDocked: Bool { ShellRules.isDocked(keyboardInView, in: view.bounds) }

    /// Left alone, the system asks at any shake whether to undo what was typed, also long after and on a page where nothing
    /// is written. So it may only while the keyboard is there.
    private func offersUndo() { UIApplication.shared.applicationSupportsShakeToEdit = keyboard }

    @objc func keyboardMoves(_ note: Notification) {
        let began = Date.now
        guard let info = note.userInfo, let end = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.screen else { return }
        let (was, hid) = (keyboard, keyboardHides)
        keyboardFrame = ShellRules.kept(end, on: screen.bounds)
        keyboard = isKeyboardDocked
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curve = info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
        bridge.setKeyboard(KeyboardMove(keyboardInView, over: page.webView.frame, in: view.bounds, duration: duration, curve: curve ?? 7, began: began))
        // The system says it within the keyboard's animation. In an iPad's window it ends that animation at once unless a view
        // of ours changes within it: the keyboard is then gone within a frame, ahead of the page (iPadOS 27.2.1). What is
        // set here counts, an animation of our own started here does not.
        if keyboardFrame.isEmpty { companion.transform.ty = companion.transform.ty == 0 ? 40 : 0 }
        veilBar(after: duration)
        // A docked keyboard can leave the strip, or come to cover it.
        guard keyboard != was || keyboardHides != hid else { return }
        update(animated: duration > 0, with: UIViewPropertyAnimator(duration: duration, curve: curve.flatMap(UIView.AnimationCurve.init) ?? .easeOut))
    }

    // MARK: Sending

    /// How long a sheet that does not begin to come is waited for.
    var sheetLimit = Duration.seconds(5)
    /// A test sees here what is given to the system.
    var makeSheet: ([Any]) -> UIActivityViewController = { UIActivityViewController(activityItems: $0, applicationActivities: nil) }

    var isInFront: Bool { viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive }

    /// The system's sheet, at what was pressed where the window shows it at a place. Returns once it is open.
    func offer(_ items: [Any], at: CGRect, handingOver: () throws -> Void) async throws {
        // Where the part of the page in view begins, before the sheet takes the keyboard away and moves it.
        let view = try? await page.webView.callAsyncJavaScript("const v = window.visualViewport; return [v.offsetLeft, v.offsetTop, v.scale]",
                                                               contentWorld: .defaultClient) as? [Double]
        guard isInFront, let root = self.view.window?.rootViewController else { throw ShellBridge.Refusal.denied }
        // Something may just be going.
        for _ in 0..<40 where root.presentedViewController != nil { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
        guard isInFront else { throw ShellBridge.Refusal.denied }
        guard root.presentedViewController == nil else { throw ShellBridge.Refusal.failed }
        choices.dismiss()
        let sheet = makeSheet(items)
        if let popover = sheet.popoverPresentationController {
            let web = page.webView, inset = web.scrollView.adjustedContentInset
            popover.sourceView = web
            popover.sourceRect = SendOut.anchor(at, offset: CGPoint(x: view?[0] ?? 0, y: view?[1] ?? 0), scale: view?[2] ?? 1,
                                                in: web.bounds.inset(by: inset)).offsetBy(dx: inset.left, dy: inset.top)
        }
        try handingOver()
        root.present(sheet, animated: true)
        // The first sheet of a start can take seconds to come. One that the system refuses never does.
        let limit = ContinuousClock.now + sheetLimit
        while sheet.presentingViewController == nil || sheet.isBeingPresented {
            guard sheet.presentingViewController != nil || ContinuousClock.now < limit else { throw ShellBridge.Refusal.failed }
            // Not `Task.sleep`, which does not wait once the task is given up.
            await withCheckedContinuation { done in DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { done.resume() } }
        }
        // Given up while it was on its way: the page that asked is gone.
        if Task.isCancelled {
            sheet.dismiss(animated: false)
            throw CancellationError()
        }
    }

    // MARK: Back

    /// WebKit's swipes are edge recognizers of the web view. Only those that are on are turned off, and on again later:
    /// some stay off. Not `allowsBackForwardNavigationGestures`: without it WebKit takes no pictures of the pages left,
    /// and the next swipe back shows a blank one.
    private func holdPageSwipes() {
        heldSwipes.forEach { $0.isEnabled = true }
        let web = page.webView
        let back = ShellRules.backEdge(web.effectiveUserInterfaceLayoutDirection)
        heldSwipes = (web.gestureRecognizers ?? []).filter {
            guard let swipe = $0 as? UIScreenEdgePanGestureRecognizer, swipe.isEnabled else { return false }
            return layersOpen || pageIsFirst && swipe.edges == back
        }
        heldSwipes.forEach { $0.isEnabled = false }
        // None to be found: rather a blank picture than two swipes at once.
        web.allowsBackForwardNavigationGestures = !(layersOpen && heldSwipes.isEmpty)
    }

    /// Nothing moves while the finger is down. Only a swipe that was let go says something: one that was cancelled, as
    /// when the last layer closes under it, says nothing.
    @objc private func swipeMoves() {
        // Nobody has seen yet what it would close.
        guard swipe.state == .ended, opening?.isLeaving != false else { return }
        let away: CGFloat = swipe.edges == .right ? -1 : 1
        swiped(travel: away * swipe.translation(in: view).x, speed: away * swipe.velocity(in: view).x, began: swipe.began)
    }

    func swiped(travel: CGFloat, speed: CGFloat, began: Int) {
        guard ShellRules.goesBack(travel: travel, speed: speed, width: view.bounds.width) else { return }
        // With the start of the touch: what that touch closed already was this swipe's one step.
        sendBack(["began": began])
    }

    /// Each has a number, one more every time for as long as the app runs, over a new document too: so the web knows them
    /// apart (Core's `apps.md` §7.6).
    private func sendBack(_ payload: [String: Int] = [:]) {
        backs += 1
        bridge.send("nav.back", payload.merging(["n": backs]) { own, _ in own })
    }

    /// One step back where there is no swipe: the layer on top, or else the page before.
    @discardableResult func goBack() -> Bool {
        // The page waits for its answer: a step kept for later would come as a surprise.
        if page.question?.isOpen == true { return false }
        if layersOpen {
            sendBack()
            return true
        }
        guard page.webView.canGoBack else { return false }
        page.back()
        return true
    }

    /// Says something of the app's own, in the system's dialog that the page's `alert` gets too.
    func tell(_ message: String) {
        Task { [weak self] in
            // At a start by a tap on a notice there may be no window yet.
            let limit = ContinuousClock.now + .seconds(10)
            while let self, viewIfLoaded?.window == nil, ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(30)) }
            guard let view = self?.viewIfLoaded else { return }
            _ = WebQuestion(.alert, message, over: view) { _ in }
        }
    }

    /// VoiceOver's two-finger scrub.
    override func accessibilityPerformEscape() -> Bool { goBack() }
}

/// Light, dark or the system's, as chosen in the web. Kept, so that the next start does not begin in the other one.
enum Theme: String {
    case light, dark, system

    static var saved: Theme { UserDefaults.standard.string(forKey: "theme").flatMap(Theme.init) ?? .system }
    func save() { UserDefaults.standard.set(rawValue, forKey: "theme") }
    var style: UIUserInterfaceStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: .unspecified
        }
    }
}

struct ShellView: View {
    let page: WebPageModel
    let controller: ShellController

    var body: some View {
        Host(controller: controller)
            .ignoresSafeArea()
            .modifier(FlatStatusWhereWide())
            // Under the failure, also for VoiceOver.
            .accessibilityHidden(page.failed || isNewer)
            .onChange(of: isNewer, initial: true) {
                guard isNewer else { return }
                controller.opening?.shown()
                AccessibilityNotification.ScreenChanged().post()
            }
            .onChange(of: page.failed) { if page.failed { controller.opening?.shown() } }
            .onChange(of: page.isTrying) {
                // Nothing else says that it failed again.
                if !page.isTrying, page.failed { AccessibilityNotification.Announcement(String(localized: "The page could not be loaded.", bundle: Words.bundle)).post() }
            }
            .overlay {
                ZStack {
                    if page.failed, !isNewer {
                        ContentUnavailableView {
                            Label("The page could not be loaded.", systemImage: "wifi.exclamationmark")
                        } actions: {
                            Button { page.tryAgain() } label: {
                                // As wide as before while it waits.
                                Text("Try again")
                                    .foregroundStyle(Color(Look.shared.color(\.onAccent)))
                                    .opacity(page.isTrying ? 0 : 1)
                                    .overlay { if page.isTrying { ProgressView().tint(Color(Look.shared.color(\.onAccent))) } }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(Look.shared.color(\.accent)))
                            .allowsHitTesting(!page.isTrying)
                            .accessibilityLabel("Try again")
                            .accessibilityValue(page.isTrying ? Text("Loading") : Text(verbatim: ""))
                        }
                        .background(Color(Look.shared.color(\.ground)))
                        .animation(.easeOut(duration: Look.change), value: Look.shared.palette)
                        .environment(\.locale, Words.locale)
                    }
                }
                // As the opening goes, which it can come after.
                .animation(.easeOut(duration: 0.25), value: page.failed)
            }
            // Over the page and a failure of it: nothing there is of any use.
            .overlay { if isNewer { NewerDataView(controller: controller) } }
    }

    private var isNewer: Bool { controller.newer?.isSo == true }

    private struct Host: UIViewControllerRepresentable {
        let controller: ShellController
        func makeUIViewController(context: Context) -> ShellController { controller }
        func updateUIViewController(_ controller: ShellController, context: Context) {}
    }
}

/// An open iPhone Duo shows its status in a strip at the side unless told not to. A wide window has the web's sidebar, and
/// takes the status along the top; a narrow one keeps the strip, for the system's bar.
private struct FlatStatusWhereWide: ViewModifier {
    @State private var wide = false

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .onGeometryChange(for: Bool.self) { $0.size.width >= ShellRules.wide } action: { wide = $0 }
                .toolbarVerticalBehavior(wide ? .disabled : .automatic)
        } else {
            content
        }
    }
}

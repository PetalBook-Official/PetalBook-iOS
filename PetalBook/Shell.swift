import SwiftUI
import WebKit

/// What the web says of the bar at the bottom of a phone: `nav.bar`, Core's `docs/design/apps.md`.
struct NavBar: Equatable {
    var active = "home"
    var visible = false
    var unread = 0
    var canCreate = false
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

    var title: String {
        label[Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh-CN" : "en-US"] ?? id
    }
}

/// Who navigates: under this width the bar at the bottom, from it the web's own sidebar. The same limit as the web's.
enum ShellRules {
    static let wide: CGFloat = 768

    static func showsBar(_ bar: NavBar, width: CGFloat, keyboard: Bool) -> Bool {
        bar.visible && width < wide && !keyboard
    }

    /// A floating keyboard, or the strip of a keyboard on the desk, covers nothing. The limit is the web's.
    static func isDocked(_ keyboard: CGRect, in view: CGRect) -> Bool {
        keyboard.width > 0 && keyboard.maxY >= view.maxY && view.maxY - keyboard.minY > 120
    }

    /// Nothing for a keyboard that has left the screen: its place means something else once the screen is turned.
    static func kept(_ keyboard: CGRect, on screen: CGRect) -> CGRect { keyboard.minY < screen.maxY ? keyboard : .zero }

    /// What the shell covers at the bottom of the page. It stays while a dialog hides the bar, so that the page behind holds still.
    static func bottomInset(width: CGFloat, bar: CGFloat, safe: CGFloat, keyboard: Bool, barWasShown: Bool) -> CGFloat {
        if keyboard { return 0 }
        return width < wide && barWasShown ? bar : safe
    }
}

/// One web view for the whole window, replaced only when an update of the interface does not start, and the system's bar over it where the window is narrow.
final class ShellController: UIViewController, UITabBarDelegate {
    let page: WebPageModel
    let bridge: ShellBridge
    let tabBar = UITabBar()
    private var bar = NavBar()
    private var barWasShown = false
    private var barIsShown = false
    /// On the screen, as last told.
    private var keyboardFrame = CGRect.zero
    private var keyboard = false
    private var slide: UIViewPropertyAnimator?
    private var settling: Task<Void, Never>?
    private var colorSources: [NSKeyValueObservation] = []
    private var colorLink: CADisplayLink?
    private var colorEnd: CFTimeInterval?
    private var colorSettled: CFTimeInterval?
    private(set) var colorReads = 0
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

    override func viewDidLoad() {
        super.viewDidLoad()
        // Above the page, behind the clock: in the page's own color.
        view.backgroundColor = .page
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (shell: Self, _: UITraitCollection) in shell.followPageColor() }
        view.addSubview(tabBar)
        showPage()
        tabBar.delegate = self
        tabBar.tintColor = .brand
        tabBar.itemPositioning = .fill
        // In a narrow window of an iPad too: the icon above the word.
        tabBar.traitOverrides.horizontalSizeClass = .compact
        takeEntries()
        tabBar.isHidden = true
        if #unavailable(iOS 26) {
            // The bar has no scroll view to watch.
            let look = UITabBarAppearance()
            look.configureWithDefaultBackground()
            tabBar.standardAppearance = look
            tabBar.scrollEdgeAppearance = look
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoves), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    /// The page takes a new color some frames after the app does, and WebKit did not tell the observers of
    /// `underPageBackgroundColor` (seen on iPadOS 27.2). So it is read in each frame until it has changed and stayed
    /// for a third of a second, or for two seconds, and then no more.
    private func followPageColor() {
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
        colorReads += 1
        let color = page.webView.underPageBackgroundColor
        guard view.backgroundColor != color else { return false }
        view.backgroundColor = color
        return true
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        view.window?.overrideUserInterfaceStyle = Theme.saved.style
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Not every web page leaves room for the status bar, and none for the buttons of an iPad's window.
        var top = view.safeAreaInsets.top
        if #available(iOS 26, *) { top = view.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top }
        let size = view.bounds.size
        page.webView.frame = CGRect(x: 0, y: top, width: size.width, height: size.height - top)
        let height = tabBar.sizeThatFits(size).height
        tabBar.bounds.size = CGSize(width: size.width, height: height)
        tabBar.center = CGPoint(x: size.width / 2, y: size.height - height / 2)
        // The window can turn or change its size without a word from the keyboard.
        keyboard = isKeyboardDocked
        update(animated: false)
    }

    private func showPage() {
        view.insertSubview(page.webView, belowSubview: tabBar)
        view.setNeedsLayout()
        colorSources = [
            page.webView.observe(\.isLoading, options: .initial) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.followPageColor() }
            },
            page.webView.observe(\.underPageBackgroundColor) { [weak self] _, _ in
                MainActor.assumeIsolated { _ = self?.readPageColor() }
            },
            // For colors that the web changes alone. Its palettes do not set `theme-color` yet: until they do, the strip
            // follows them at the next load or change of the look.
            page.webView.observe(\.themeColor) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.followPageColor() }
            },
        ]
    }

    /// The entries of the interface that is shown.
    func takeEntries() {
        tabBar.items = NavEntry.all.enumerated().map { index, entry in
            let item = UITabBarItem(title: entry.title, image: UIImage(systemName: entry.icon.ios), tag: index)
            item.selectedImage = UIImage(systemName: entry.icon.ios + ".fill") ?? item.image
            return item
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
        update(animated: !first)
    }

    /// A new document: it says anew what the bar is to show.
    func documentStarts() {
        bar = NavBar()
        barWasShown = false
        update(animated: false)
    }

    func set(_ theme: Theme) {
        theme.save()
        view.window?.overrideUserInterfaceStyle = theme.style
    }

    // MARK: The bar

    var bottomInset: CGFloat {
        ShellRules.bottomInset(width: view.bounds.width, bar: tabBar.bounds.height, safe: view.safeAreaInsets.bottom, keyboard: keyboard, barWasShown: barWasShown)
            .rounded()
    }

    /// Dimmed, but it still takes a press: the web then says why there is nothing to make here.
    private func dim(_ item: UITabBarItem, _ dimmed: Bool, symbol: String) {
        let image = UIImage(systemName: symbol)
        item.image = dimmed ? image?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal) : image
        item.selectedImage = item.image
        item.setTitleTextAttributes(dimmed ? [.foregroundColor: UIColor.tertiaryLabel] : nil, for: .normal)
        item.accessibilityValue = dimmed ? String(localized: "Not available here") : nil
    }

    private func selectActive() {
        settling?.cancel()
        settling = nil
        tabBar.selectedItem = NavEntry.all.firstIndex { $0.id == bar.active }.flatMap { tabBar.items?[$0] }
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        let entry = NavEntry.all[item.tag]
        bridge.send("nav.select", ["id": entry.id])
        settling?.cancel()
        if entry.action != nil { return selectActive() }
        // The web says where it went. When it stays where it is, so does the bar.
        settling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.selectActive() }
        }
    }

    private func update(animated: Bool, with curve: UIViewPropertyAnimator? = nil) {
        bridge.setInset(bottomInset)
        let shows = ShellRules.showsBar(bar, width: view.bounds.width, keyboard: keyboard)
        guard shows != barIsShown else { return }
        barIsShown = shows
        let away = CGAffineTransform(translationX: 0, y: tabBar.bounds.height)
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            slide?.stopAnimation(true)
            tabBar.transform = shows ? .identity : away
            tabBar.isHidden = !shows
            return
        }
        if tabBar.isHidden { tabBar.transform = away }
        tabBar.isHidden = false
        slide?.stopAnimation(true)
        let animator = curve ?? UIViewPropertyAnimator(duration: 0.25, curve: .easeOut)
        slide = animator
        animator.addAnimations { self.tabBar.transform = shows ? .identity : away }
        animator.addCompletion { _ in if !self.barIsShown { self.tabBar.isHidden = true } }
        animator.startAnimation()
    }

    private var isKeyboardDocked: Bool {
        guard let screen = view.window?.screen else { return false }
        return ShellRules.isDocked(view.convert(keyboardFrame, from: screen.coordinateSpace), in: view.bounds)
    }

    @objc private func keyboardMoves(_ note: Notification) {
        guard let info = note.userInfo, let end = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.screen else { return }
        keyboardFrame = ShellRules.kept(end, on: screen.bounds)
        let docked = isKeyboardDocked
        guard docked != keyboard else { return }
        keyboard = docked
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int).flatMap(UIView.AnimationCurve.init) ?? .easeOut
        update(animated: duration > 0, with: UIViewPropertyAnimator(duration: duration, curve: curve))
    }

    /// VoiceOver's two-finger scrub.
    override func accessibilityPerformEscape() -> Bool {
        guard page.webView.canGoBack else { return false }
        page.back()
        return true
    }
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
    @Bindable var page: WebPageModel
    let controller: ShellController

    var body: some View {
        Host(controller: controller)
            .ignoresSafeArea()
            // Under the failure, also for VoiceOver.
            .accessibilityHidden(page.failed)
            .fileMover(isPresented: Binding(get: { page.downloaded != nil }, set: { if !$0 { page.downloaded = nil } }), file: page.downloaded) { _ in }
            .overlay {
                if page.failed {
                    ContentUnavailableView {
                        Label("The page could not be loaded.", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("Try again") { page.tryAgain() }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(.brand))
                    }
                    .background(Color(.page))
                }
            }
    }

    private struct Host: UIViewControllerRepresentable {
        let controller: ShellController
        func makeUIViewController(context: Context) -> ShellController { controller }
        func updateUIViewController(_ controller: ShellController, context: Context) {}
    }
}

extension UIColor {
    /// Core's `--background`, also the color of the launch screen.
    static let page = UIColor(named: "Page")!
    /// Core's `--brand` (`web/src/index.css`).
    static let brand = UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(red: 0.935, green: 0.526, blue: 0.626, alpha: 1) : UIColor(red: 0.728, green: 0.123, blue: 0.353, alpha: 1)
    }
}

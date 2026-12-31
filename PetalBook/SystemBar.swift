import UIKit

/// The system's own bar in the strip beside the page of a closed iPhone Duo. Only a tab bar controller has it, so this is
/// one whose tabs show nothing; what is pressed beside the bar goes to the page behind.
/// It shows the items of the bar at the bottom, which stay the one record of what is selected, unread and dimmed.
final class SystemBar: UITabBarController, UITabBarControllerDelegate {
    /// Holds the controller's view, and lets everything through that is not on the bar.
    final class Layer: UIView {
        fileprivate weak var tabs: SystemBar?
        /// The system's bar can be wider than the strip, over the page: there a press is the page's.
        var strip = CGRect.zero

        /// The controller is told too: what the system draws of a pressed entry is not in this view alone.
        override var isHidden: Bool { didSet { tabs?.isTabBarHidden = isHidden } }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard strip.contains(point), let hit = super.hitTest(point, with: event), let content = tabs?.selectedViewController?.viewIfLoaded else { return nil }
            return hit.isDescendant(of: content) || content.isDescendant(of: hit) ? nil : hit
        }
    }

    let layer = Layer()
    private let pressed: (UITabBarItem) -> Void
    private var items: [UITabBarItem] = []
    private weak var selected: UITabBarItem?
    private var isAsked = false

    init(pressed: @escaping (UITabBarItem) -> Void) {
        self.pressed = pressed
        super.init(nibName: nil, bundle: nil)
        // Never a bar at the top or a sidebar, also while the Duo opens.
        mode = .tabBar
        traitOverrides.horizontalSizeClass = .compact
        delegate = self
        layer.tabs = self
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        // Of the whole view: in the strip the bar does not take the tint of `tabBar`.
        view.tintColor = Look.shared.color(\.accent)
    }

    /// An item belongs to one bar, so the tabs have copies. Of more than five the system would put the last ones under an
    /// entry of its own, "More", which means nothing here: they are left out.
    func show(_ all: [UITabBarItem], selected: UITabBarItem?) {
        let items = Array(all.prefix(5))
        if self.items != items {
            self.items = items
            viewControllers = items.map { item in
                let nothing = UIViewController()
                nothing.view.backgroundColor = .clear
                nothing.tabBarItem = UITabBarItem(title: item.accessibilityLabel ?? item.title, image: item.image, tag: item.tag)
                return nothing
            }
        }
        for (tab, item) in zip(viewControllers ?? [], items) {
            tab.tabBarItem.title = item.accessibilityLabel ?? item.title
            tab.tabBarItem.image = item.image
            tab.tabBarItem.selectedImage = item.selectedImage
            tab.tabBarItem.badgeValue = item.badgeValue
            tab.tabBarItem.badgeColor = item.badgeColor
            tab.tabBarItem.setBadgeTextAttributes(item.badgeTextAttributes(for: .normal), for: .normal)
            tab.tabBarItem.accessibilityValue = item.accessibilityValue
            tab.tabBarItem.setTitleTextAttributes(item.titleTextAttributes(for: .normal), for: .normal)
        }
        self.selected = selected
        if !isAsked { select() }
    }

    func place(of index: Int, in view: UIView) -> CGRect? {
        guard let tabs = viewControllers, tabs.indices.contains(index), let place = tabs[index].tabBarItem.frame(in: view), !place.isEmpty else { return nil }
        return place
    }

    private func select() {
        if let index = items.firstIndex(where: { $0 === selected }), index != selectedIndex { selectedIndex = index }
    }

    /// The press decides: an entry that opens something over the page leaves the selection as it is.
    func tabBarController(_ controller: UITabBarController, shouldSelect tab: UIViewController) -> Bool {
        guard let index = viewControllers?.firstIndex(of: tab) else { return false }
        isAsked = true
        pressed(items[index])
        isAsked = false
        if selected === items[index] { return true }
        select()
        return false
    }
}

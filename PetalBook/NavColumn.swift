import UIKit

/// The entries of the bar, one above the other, in the strip beside the page of a closed iPhone Duo.
/// It draws the items of the system's bar, which stay the one record of what is selected, unread and dimmed.
final class NavColumn: UIStackView, UILargeContentViewerInteractionDelegate {
    private let pressed: (UITabBarItem) -> Void

    init(pressed: @escaping (UITabBarItem) -> Void) {
        self.pressed = pressed
        super.init(frame: .zero)
        axis = .vertical
        distribution = .fillEqually
        accessibilityIdentifier = "navColumn"
        // VoiceOver reads the entries as it does those of a tab bar.
        accessibilityTraits = .tabBar
        addInteraction(UILargeContentViewerInteraction(delegate: self))
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    var entries: [Entry] { arrangedSubviews.compactMap { $0 as? Entry } }

    func show(_ items: [UITabBarItem], selected: UITabBarItem?) {
        if entries.map(\.item) != items {
            entries.forEach { $0.removeFromSuperview() }
            for item in items {
                let entry = Entry(item)
                entry.addAction(UIAction { [weak self] _ in self?.pressed(item) }, for: .touchUpInside)
                addArrangedSubview(entry)
            }
        }
        for entry in entries { entry.show(selected: entry.item === selected) }
    }

    /// The finger may slide along the column while the large picture is shown, as on a tab bar.
    func largeContentViewerInteraction(_ interaction: UILargeContentViewerInteraction, didEndOn item: (any UILargeContentViewerItem)?, at point: CGPoint) {
        (item as? Entry)?.sendActions(for: .touchUpInside)
    }

    final class Entry: UIControl {
        let item: UITabBarItem
        private let icon = UIImageView()
        let title = UILabel()
        let badge = BadgeLabel()

        init(_ item: UITabBarItem) {
            self.item = item
            super.init(frame: .zero)
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
            icon.contentMode = .center
            title.text = item.title
            // Larger text, but no larger than the strip can hold; beyond that the large content viewer shows it.
            title.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .medium), maximumPointSize: 13)
            title.adjustsFontForContentSizeCategory = true
            title.adjustsFontSizeToFitWidth = true
            title.minimumScaleFactor = 0.7
            title.textAlignment = .center
            let stack = UIStackView(arrangedSubviews: [icon, title])
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 3
            stack.isUserInteractionEnabled = false
            for view in [stack, badge] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                title.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -4),
                badge.centerXAnchor.constraint(equalTo: icon.centerXAnchor, constant: 13),
                badge.centerYAnchor.constraint(equalTo: icon.topAnchor, constant: 3),
            ])
            isAccessibilityElement = true
            accessibilityLabel = item.title
            showsLargeContentViewer = true
            largeContentTitle = item.title
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.4 : 1 } }

        func show(selected: Bool) {
            // The bar says so of an item that it dims.
            let dimmed = item.accessibilityValue != nil
            icon.image = selected ? item.selectedImage : item.image
            largeContentImage = icon.image
            let color: UIColor = dimmed ? .tertiaryLabel : selected ? .brand : .secondaryLabel
            icon.tintColor = color
            title.textColor = color
            badge.text = item.badgeValue
            badge.isHidden = item.badgeValue == nil
            accessibilityTraits = selected ? [.button, .selected] : .button
            accessibilityValue = item.badgeValue.map { String(localized: "Unread: \($0)") } ?? item.accessibilityValue
        }
    }

    final class BadgeLabel: UILabel {
        override init(frame: CGRect) {
            super.init(frame: frame)
            font = .systemFont(ofSize: 11, weight: .semibold)
            textColor = .white
            textAlignment = .center
            backgroundColor = .systemRed
            layer.cornerRadius = 8
            clipsToBounds = true
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override var intrinsicContentSize: CGSize {
            CGSize(width: max(super.intrinsicContentSize.width + 9, 16), height: 16)
        }
    }
}

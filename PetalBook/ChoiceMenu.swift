import UIKit

/// One of the things an entry of the bar offers, as the web names it: `menu.choose`, Core's `docs/design/apps.md` §7.6.
struct Choice: Equatable {
    var id: String
    var label: String
    var detail: String?
    /// A name of SF Symbols. One the system does not know shows nothing.
    var symbol: String?
    var isDisabled = false
}

/// The system's menu at an entry of the bar. A bar's item has no menu of its own, so this button, which shows nothing and
/// takes no press, lies where the entry is and opens the menu for it.
final class ChoiceMenu: UIButton {
    enum Failure: Error { case notShown }
    private enum Phase { case closed, opening, open }

    private var phase = Phase.closed
    private var answer: CheckedContinuation<String?, any Error>?
    /// Which question it is: a choice of a menu that another has replaced answers nothing.
    private var turn = 0
    /// In a busy moment the menu came after more than one second, and by then the page had drawn its own.
    var limit = Duration.seconds(3)
    /// Of the opening that is under way: one of an earlier opening must not end a later one.
    private var timer: Task<Void, Never>?
    var isOpen: Bool { phase == .open }
    /// The system has said that its menu goes, and not yet that it has gone.
    private(set) var isGoing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsMenuAsPrimaryAction = true
        // As the web says, also where the menu opens upwards.
        preferredMenuElementOrder = .fixed
        isAccessibilityElement = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    /// The one that was chosen, or nil when the menu was closed without. Asked again meanwhile, the question before gets nil.
    func ask(_ choices: [Choice]) async throws -> String? {
        finish(.success(nil))
        guard window != nil else { throw Failure.notShown }
        turn += 1
        let turn = turn
        let menu = UIMenu(children: choices.map { choice in
            UIAction(title: choice.label, subtitle: choice.detail, image: choice.symbol.flatMap { UIImage(systemName: $0) },
                     attributes: choice.isDisabled ? .disabled : []) { [weak self] _ in
                if self?.turn == turn { self?.finish(.success(choice.id)) }
            }
        })
        return try await withCheckedThrowingContinuation {
            answer = $0
            self.menu = menu
            switch phase {
            case .closed: open()
            case .opening: break
            case .open: contextMenuInteraction?.updateVisibleMenu { _ in menu }
            }
        }
    }

    func dismiss() {
        finish(.success(nil))
        contextMenuInteraction?.dismissMenu()
    }

    private func open() {
        phase = .opening
        performPrimaryAction()
        // The system does not say that it shows none.
        timer?.cancel()
        timer = Task { [weak self, limit] in
            try? await Task.sleep(for: limit)
            guard let self, !Task.isCancelled, phase == .opening else { return }
            phase = .closed
            finish(.failure(Failure.notShown))
        }
    }

    private func finish(_ result: Result<String?, any Error>) {
        answer?.resume(with: result)
        answer = nil
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        (phase, isGoing) = (.open, false)
        // Given up while it was on its way.
        if answer == nil { interaction.dismissMenu() }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        // The system says at once that its menu goes, and 1.6 s later that it has gone (iOS 27.3). What was chosen is said
        // before this. Answered here, the entry can be pressed again meanwhile, and opens a new menu.
        isGoing = animator != nil
        animator?.addCompletion { [weak self] in self?.isGoing = false }
        phase = .closed
        finish(.success(nil))
    }
}

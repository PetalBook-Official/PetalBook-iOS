import UIKit
import WebKit

/// What the page asks with `alert`, `confirm` or `prompt`, in the system's own dialog. The page stands still until it has
/// its answer, and WebKit ends the app if there is none or a second one. So there is exactly one, whatever becomes of the
/// dialog: one that goes without a press, however that happens, is a cancel.
@MainActor final class WebQuestion {
    enum Kind { case alert, confirm, prompt(String?) }

    private var reply: (@MainActor @Sendable (String?) -> Void)?
    private weak var alert: UIAlertController?
    var isOpen: Bool { reply != nil }

    /// `reply` gets the text of a prompt, an empty one for a press on OK, and nil for a cancel.
    init(_ kind: Kind, _ message: String, over web: UIView, reply: @escaping @MainActor @Sendable (String?) -> Void) {
        self.reply = reply
        // Only the actions keep this object: when the dialog is gone, so is the question.
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if case .prompt(let text) = kind { alert.addTextField { $0.text = text } }
        if case .alert = kind {} else {
            alert.addAction(UIAlertAction(title: String(localized: "Cancel", bundle: Words.bundle), style: .cancel) { _ in self.answer(nil) })
        }
        alert.addAction(UIAlertAction(title: String(localized: "OK", bundle: Words.bundle), style: .default) { [weak alert] _ in
            self.answer(alert?.textFields?.first?.text ?? "")
        })
        self.alert = alert
        Task { await show(alert, over: web) }
    }

    deinit {
        guard let reply else { return }
        Task { @MainActor in reply(nil) }
    }

    /// How long a window in which nothing can be shown is waited for.
    static var limit = Duration.seconds(10)

    /// The page that asked is gone.
    func cancel() {
        guard isOpen else { return }
        answer(nil)
        alert?.presentingViewController?.dismiss(animated: true)
    }

    private func answer(_ text: String?) {
        let reply = reply
        self.reply = nil
        reply?(text)
    }

    /// In the window of the page, over whatever is open there. Nothing can be shown over what is just coming or going.
    private func show(_ alert: UIAlertController, over web: UIView) async {
        let limit = ContinuousClock.now + Self.limit
        while isOpen, ContinuousClock.now < limit, let root = web.window?.rootViewController {
            var top = root
            while let next = top.presentedViewController { top = next }
            if !top.isBeingPresented, !top.isBeingDismissed {
                top.present(alert, animated: true)
                // Refused while something is on its way that cannot be seen yet, as the window for a file.
                if alert.presentingViewController != nil { return }
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        answer(nil)
    }
}

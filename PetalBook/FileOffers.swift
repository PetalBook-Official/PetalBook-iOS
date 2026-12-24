import UIKit

/// The files the page gave, offered to be kept in the system's window, one after another. The system shows one thing at a
/// time and refuses the rest without a word, so a file is offered again until the person has kept it or said no.
@MainActor final class FileOffers: NSObject {
    private weak var page: WebPageModel?
    /// Each lies in a folder of its own.
    private var files: [URL] = []
    private var offering: UIDocumentPickerViewController?
    private var isAnswered = false

    init(page: WebPageModel) { self.page = page }

    func add(_ file: URL) {
        files.append(file)
        if files.count == 1 { Task { await offerAll() } }
    }

    private func offerAll() async {
        while let file = files.first {
            await offer(file)
            // Not there any more if it was kept. The folder goes only if nothing else is in it.
            try? FileManager.default.removeItem(at: file)
            rmdir(file.deletingLastPathComponent().path)
            files.removeFirst()
        }
    }

    private func offer(_ file: URL) async {
        isAnswered = false
        while !isAnswered, let page {
            if let root = page.webView.window?.rootViewController, root.presentedViewController == nil {
                let picker = UIDocumentPickerViewController(forExporting: [file])
                picker.delegate = self
                offering = picker
                root.present(picker, animated: true)
                picker.presentationController?.delegate = self
                // The first one can take a while to come. One that was refused never does.
                let limit = ContinuousClock.now + .seconds(5)
                while picker.presentingViewController == nil, ContinuousClock.now < limit { await pause(50) }
                while !isAnswered, picker.presentingViewController != nil { await pause(100) }
            }
            // The answer may come a little after the window has gone.
            await pause(500)
        }
        offering = nil
    }

    private func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private func answered(_ picker: UIViewController) {
        if picker === offering { isAnswered = true }
    }
}

extension FileOffers: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { answered(picker) }
    func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) { answered(picker) }
    /// Pulled down.
    func presentationControllerDidDismiss(_ presentation: UIPresentationController) { answered(presentation.presentedViewController) }
}

import UIKit

/// The files the page gave, offered to be kept in the system's window, one after another. The system shows one thing at a
/// time and refuses the rest without a word, so a file is offered again until the person has kept it or said no.
@MainActor final class FileOffers: NSObject {
    private weak var page: WebPageModel?
    /// Each lies in a folder of its own.
    private var files: [URL] = []
    /// The windows shown for the first of them. Any may answer: one that was late can still be used, and the answer to a
    /// slow save can come when the next one is there.
    private var windows: [UIViewController] = []
    private var isAnswered = false

    init(page: WebPageModel) { self.page = page }

    /// Where a file waits, in a new folder of its own. A name that is none, or that would lead out of the folder, is replaced.
    nonisolated static func place(for name: String?) throws -> URL {
        // Of the name alone: a URL would put "." and ".." into the folder the process is in.
        let last = ((name ?? "") as NSString).lastPathComponent
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name?.isEmpty != false || [".", "..", "/", ""].contains(last) ? "download" : last)
    }

    func add(_ file: URL) {
        files.append(file)
        if files.count == 1 { Task { await offerAll() } }
    }

    private func offerAll() async {
        while let file = files.first {
            await offer(file)
            // The folder goes only if nothing else is in it.
            try? FileManager.default.removeItem(at: file)
            rmdir(file.deletingLastPathComponent().path)
            files.removeFirst()
        }
    }

    private func offer(_ file: URL) async {
        isAnswered = false
        // The system ends the app if it is given a file that is not there.
        while !isAnswered, FileManager.default.fileExists(atPath: file.path), let page {
            if let root = page.webView.window?.rootViewController, root.presentedViewController == nil {
                // A copy: the file is ours to delete, and still there if an answer was missed.
                let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
                picker.delegate = self
                windows.append(picker)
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
        // Answered in another one than the last.
        for window in windows where !window.isBeingDismissed { window.presentingViewController?.dismiss(animated: true) }
        windows = []
    }

    private func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private func answered(_ picker: UIViewController) {
        if windows.contains(picker) { isAnswered = true }
    }
}

extension FileOffers: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { answered(picker) }
    func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) { answered(picker) }
    /// Pulled down.
    func presentationControllerDidDismiss(_ presentation: UIPresentationController) { answered(presentation.presentedViewController) }
}

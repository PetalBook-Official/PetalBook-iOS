import UIKit

/// The files the page gave, offered to be kept in the system's window, one after another. The system shows one thing at a
/// time and refuses the rest without a word, so a file is offered again until the person has kept it or said no.
/// Those of the app's places outlive the page that gave them: the other place offers what is left.
@MainActor final class FileOffers: NSObject {
    /// Nothing is offered any more once it is gone.
    private weak var owner: AnyObject?
    /// What the window is shown over. Nil while there is none.
    private let root: () -> UIViewController?
    /// Each lies in a folder of its own.
    private var files: [(file: URL, place: PlaceKind)] = []
    /// The windows shown for the first of them. Any may answer: one that was late can still be used, and the answer to a
    /// slow save can come when the next one is there.
    private var windows: [UIViewController] = []
    private var isAnswered = false

    init(owner: AnyObject, over root: @escaping () -> UIViewController?) {
        self.owner = owner
        self.root = root
    }

    /// Where a file waits, in a new folder of its own. A name that is none, or that would lead out of the folder, is replaced.
    nonisolated static func place(for name: String?) throws -> URL {
        // Of the name alone: a URL would put "." and ".." into the folder the process is in.
        let last = ((name ?? "") as NSString).lastPathComponent
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name?.isEmpty != false || [".", "..", "/", ""].contains(last) ? "download" : last)
    }

    func add(_ file: URL, of place: PlaceKind) {
        files.append((file, place))
        if files.count == 1 { Task { await offerAll() } }
    }

    /// The names of the folders in which files of this place wait.
    func folders(of place: PlaceKind) -> Set<String> {
        Set(files.filter { $0.place == place }.map { $0.file.deletingLastPathComponent().lastPathComponent })
    }

    /// The person they are of has gone. A window that shows one goes by itself.
    func remove(of place: PlaceKind) {
        for (file, whose) in files where whose == place { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    private func offerAll() async {
        while let file = files.first?.file {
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
        while !isAnswered, FileManager.default.fileExists(atPath: file.path), owner != nil {
            if let root = root(), root.presentedViewController == nil {
                // A copy: the file is ours to delete, and still there if an answer was missed.
                let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
                picker.delegate = self
                windows.append(picker)
                root.present(picker, animated: true)
                picker.presentationController?.delegate = self
                // The first one can take a while to come. One that was refused never does.
                let limit = ContinuousClock.now + .seconds(5)
                while picker.presentingViewController == nil, ContinuousClock.now < limit { await pause(50) }
                while !isAnswered, picker.presentingViewController != nil, FileManager.default.fileExists(atPath: file.path) { await pause(100) }
            }
            // The answer may come a little after the window has gone.
            await pause(500)
        }
        // Answered in another one than the last, or the file has gone.
        takeAway(windows)
        windows = []
    }

    /// The system refuses to dismiss what is still coming up, and one that is late comes after all.
    private func takeAway(_ windows: [UIViewController]) {
        guard !windows.isEmpty else { return }
        Task {
            for _ in 0..<100 {
                for window in windows where !window.isBeingPresented && !window.isBeingDismissed { window.presentingViewController?.dismiss(animated: true) }
                await pause(100)
            }
        }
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

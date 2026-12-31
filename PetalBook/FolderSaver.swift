import CryptoKit
import UIKit

/// Has the person say where folders are to go.
@MainActor protocol FolderSaver: AnyObject {
    func save(_ folders: [URL]) async -> Saved
}

enum Saved: Equatable {
    case saved, canceled, failed

    /// The files in a folder by their paths in it, each with what its content comes to.
    static func files(in folder: URL) -> [String: Data] {
        var all: [String: Data] = [:]
        let root = folder.resolvingSymlinksInPath().pathComponents.count
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) ?? .init() {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let content = try? Data(contentsOf: file, options: .mappedIfSafe)
            all[file.resolvingSymlinksInPath().pathComponents.dropFirst(root).joined(separator: "/")] = content.map { Data(SHA256.hash(data: $0)) } ?? Data()
        }
        return all
    }
}

/// With the system's window. What it says it has saved is looked at: the files may be deleted here next.
@MainActor final class SystemFolderSaver: NSObject, FolderSaver {
    var window: () -> UIWindow? = { nil }
    private var waiting: CheckedContinuation<[URL]?, Never>?
    /// The system's window that is waited for. The answer of an earlier one is not for this one.
    private var picker: UIViewController?

    func save(_ folders: [URL]) async -> Saved {
        guard waiting == nil, !folders.isEmpty, let asked = window(), let root = asked.rootViewController else { return .failed }
        // Something of the system's may just be going.
        for _ in 0..<40 where root.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard waiting == nil, root.presentedViewController == nil else { return .failed }
        let picker = UIDocumentPickerViewController(forExporting: folders, asCopy: true)
        picker.delegate = self
        let places = await withCheckedContinuation { continuation in
            waiting = continuation
            self.picker = picker
            root.present(picker, animated: true)
            picker.presentationController?.delegate = self
            watch(picker, in: asked)
        }
        guard let places else { return .canceled }
        return Self.isThere(folders, at: places) ? .saved : .failed
    }

    /// The system may give a folder another name than it had, but not other files.
    static func isThere(_ folders: [URL], at places: [URL]) -> Bool {
        guard places.count == folders.count else { return false }
        var there = places.map { place in
            let isOpen = place.startAccessingSecurityScopedResource()
            defer { if isOpen { place.stopAccessingSecurityScopedResource() } }
            return Saved.files(in: place)
        }
        return folders.allSatisfy { folder in
            let files = Saved.files(in: folder)
            guard let at = there.firstIndex(where: { found in files.allSatisfy { found[$0] == $1 } }) else { return false }
            there.remove(at: at)
            return true
        }
    }

    /// The system may take the app's window away while the app is in the background, and the one in it goes without a word. That
    /// is a cancel: a sign-out would else wait for good, with nothing to be written meanwhile. The page is still there, in
    /// the window that is made anew, and asks again.
    private func watch(_ picker: UIViewController, in asked: UIWindow) {
        Task { [weak self, weak picker, weak asked] in
            while let self, let picker, self.picker === picker {
                if isGone(asked) { return answer(nil, of: picker) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func isGone(_ asked: UIWindow?) -> Bool {
        guard let asked, let scene = asked.windowScene, scene.activationState != .unattached else { return true }
        // None is no sign of it: what lies over the whole window can take the app's view out of it.
        return window().map { $0 !== asked } ?? false
    }

    private func answer(_ places: [URL]?, of picker: UIViewController) {
        guard self.picker === picker else { return }
        self.picker = nil
        waiting?.resume(returning: places)
        waiting = nil
    }
}

extension SystemFolderSaver: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { answer(urls, of: picker) }
    func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) { answer(nil, of: picker) }
    /// Pulled down.
    func presentationControllerDidDismiss(_ presentation: UIPresentationController) { answer(nil, of: presentation.presentedViewController) }
}

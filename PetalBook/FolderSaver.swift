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

    func save(_ folders: [URL]) async -> Saved {
        guard waiting == nil, !folders.isEmpty, let root = window()?.rootViewController else { return .failed }
        // Something of the system's may just be going.
        for _ in 0..<40 where root.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard waiting == nil, root.presentedViewController == nil else { return .failed }
        let picker = UIDocumentPickerViewController(forExporting: folders, asCopy: true)
        picker.delegate = self
        let places = await withCheckedContinuation { continuation in
            waiting = continuation
            root.present(picker, animated: true)
            picker.presentationController?.delegate = self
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

    private func answer(_ places: [URL]?) {
        waiting?.resume(returning: places)
        waiting = nil
    }
}

extension SystemFolderSaver: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { answer(urls) }
    func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) { answer(nil) }
    /// Pulled down.
    func presentationControllerDidDismiss(_ presentation: UIPresentationController) { answer(nil) }
}

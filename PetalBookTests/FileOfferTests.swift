import SwiftUI
import Testing
import UIKit
import WebKit
@testable import PetalBook

/// The files a page gives, each offered in the system's window to keep it.
@MainActor @Suite(.serialized) final class FileOfferTests {
    let page: WebPageModel
    let window: UIWindow
    private let host: UIHostingController<ShellView>
    private var files: [URL] = []

    init() async throws {
        // Nothing listens on this port: only what a test puts into the page is there.
        page = WebPageModel(origin: Origin("http://localhost:9")!, configuration: .asksNobody, openExternal: { _ in })
        host = UIHostingController(rootView: ShellView(page: page, controller: ShellController(page: page, bridge: ShellBridge())))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        try await until("the first load fails") { page.failed && page.webView.window != nil }
    }

    isolated deinit {
        window.isHidden = true
        window.rootViewController = nil
        for file in files { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        for _ in 0..<120 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        try #require(done(), what, sourceLocation: place)
    }

    private func load() async throws {
        page.webView.loadHTMLString("<title>files</title>", baseURL: URL(string: "http://localhost:9"))
        try await until("the page is there") { page.webView.title == "files" && !page.webView.isLoading }
    }

    private func file(_ name: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try Data(name.utf8).write(to: file)
        files.append(file)
        return file
    }

    private func isThere(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
    private func isGone(_ file: URL) -> Bool { !FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) }

    private func offered(at place: SourceLocation = #_sourceLocation) async throws -> UIDocumentPickerViewController {
        try await until("a file is offered", at: place) {
            host.presentedViewController is UIDocumentPickerViewController && !host.presentedViewController!.isBeingPresented
        }
        return try #require(host.presentedViewController as? UIDocumentPickerViewController)
    }

    private func dismiss() async { await withCheckedContinuation { done in host.dismiss(animated: false) { done.resume() } } }

    private func cancel(_ picker: UIDocumentPickerViewController) async {
        await dismiss()
        picker.delegate?.documentPickerWasCancelled?(picker)
    }

    @Test func twoFilesAreOfferedOneAfterTheOther() async throws {
        let first = try file("a.txt"), second = try file("b.txt")
        page.kept(first)
        page.kept(second)
        await cancel(try await offered())
        try await until("the first is removed") { isGone(first) }
        #expect(isThere(second))
        await cancel(try await offered())
        try await until("the second is removed") { isGone(second) }
        try await Task.sleep(for: .seconds(1))
        #expect(host.presentedViewController == nil)
    }

    @Test func twoFilesThatArriveDuringAQuestionAreBothOffered() async throws {
        try await load()
        page.webView.evaluateJavaScript("confirm('Leave?')") { _, _ in }
        try await until("the question is there") { host.presentedViewController is UIAlertController && !host.presentedViewController!.isBeingPresented }
        let first = try file("a.txt"), second = try file("b.txt")
        page.kept(first)
        page.kept(second)
        try await Task.sleep(for: .milliseconds(500))
        await dismiss()
        for file in [first, second] {
            await cancel(try await offered())
            try await until("the file is removed") { isGone(file) }
        }
    }

    /// The system takes its time with the window for a file, and refuses anything else until it is there.
    @Test func aQuestionAskedAsAFileIsOfferedIsStillShown() async throws {
        try await load()
        for wait in [0, 30, 150, 400] {
            let first = try file("a.txt")
            page.kept(first)
            try await Task.sleep(for: .milliseconds(wait))
            var answer: Any?
            page.webView.evaluateJavaScript("confirm('Leave?')") { value, _ in answer = value }
            try await until("the question is there") {
                var top = host.presentedViewController
                while let next = top?.presentedViewController { top = next }
                return top is UIAlertController && !top!.isBeingPresented
            }
            #expect(answer == nil)
            page.question?.cancel()
            try await until("the page has its answer") { answer != nil }
            await cancel(try await offered())
            try await until("the file is removed") { isGone(first) }
        }
    }

    @Test func whatIsOpenOrOnItsWayDoesNotLoseAFile() async throws {
        let first = try file("a.txt")
        host.present(UIViewController(), animated: true)
        page.kept(first)
        try await Task.sleep(for: .seconds(1))
        #expect(isThere(first))
        await dismiss()
        // It goes with no word from the person: offered again.
        _ = try await offered()
        await dismiss()
        try await Task.sleep(for: .milliseconds(200))
        #expect(isThere(first))
        await cancel(try await offered())
        try await until("the file is removed") { isGone(first) }
    }

    /// The system ends the app for a window without its file.
    @Test func aFileThatIsGoneIsNotOfferedAgain() async throws {
        let first = try file("a.txt"), second = try file("b.txt")
        page.kept(first)
        _ = try await offered()
        try FileManager.default.removeItem(at: first)
        await dismiss()
        try await until("its folder is removed") { isGone(first) }
        page.kept(second)
        await cancel(try await offered())
        try await until("the second is removed") { isGone(second) }
        try await Task.sleep(for: .seconds(1))
        #expect(host.presentedViewController == nil)
    }

    /// The answer of a window can come when the next one is there already.
    @Test func anyWindowOfAFileMayAnswer() async throws {
        let first = try file("a.txt")
        page.kept(first)
        let early = try await offered()
        await dismiss()
        let late = try await offered()
        #expect(late !== early)
        early.delegate?.documentPicker?(early, didPickDocumentsAt: [first])
        try await until("the file is removed") { isGone(first) }
        try await until("the window that is not needed goes") { host.presentedViewController == nil }
    }

    @Test func aFileThatIsKeptLeavesNothingBehind() async throws {
        let first = try file("a.txt")
        page.kept(first)
        let picker = try await offered()
        await dismiss()
        picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [first])
        try await until("its folder is removed") { isGone(first) }
    }

    @Test(arguments: [("a.txt", "a.txt"), ("x/a.txt", "a.txt"), ("../a.txt", "a.txt"), ("..", "download"), (".", "download"),
                      ("/", "download"), ("", "download"), (nil, "download")] as [(String?, String)])
    func aFileStaysInAFolderOfItsOwn(_ name: String?, _ kept: String) throws {
        let file = try FileOffers.place(for: name)
        files.append(file)
        #expect(file.lastPathComponent == kept)
        let folder = file.deletingLastPathComponent()
        #expect(UUID(uuidString: folder.lastPathComponent) != nil)
        #expect(folder.deletingLastPathComponent().standardizedFileURL == URL.temporaryDirectory.standardizedFileURL)
    }

    @Test func twoDownloadsAtOnceStayApart() async throws {
        try await load()
        func there() -> [URL] {
            let folders = (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
            let all = folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            return all.filter { $0.lastPathComponent.hasPrefix("both-") }
        }
        // Of a run that failed.
        for old in there() { try FileManager.default.removeItem(at: old) }
        // One after the other: of two links followed in one turn of the script, WebKit follows the last alone.
        _ = try await page.webView.callAsyncJavaScript("""
            for (const name of ['both-a.txt', 'both-b.txt']) {
              const link = document.createElement('a')
              link.href = URL.createObjectURL(new Blob([name])); link.download = name
              document.body.append(link); link.click()
              await new Promise((done) => setTimeout(done, 200))
            }
            """, contentWorld: .page)
        try await until("both have arrived") { Set(there().map(\.lastPathComponent)) == ["both-a.txt", "both-b.txt"] }
        for left in [1, 0] {
            await cancel(try await offered())
            try await until("one after the other goes") { there().count == left }
        }
    }
}

import SwiftUI
import Testing
import UIKit
import WebKit
@testable import PetalBook

/// `alert`, `confirm` and `prompt` of the page.
@MainActor @Suite(.serialized) final class WebQuestionTests {
    let page: WebPageModel
    let window: UIWindow
    private let root = UIViewController()

    init() async throws {
        // Longer than `eventually` waits: a question must not be given up because the machine is slow.
        WebQuestion.limit = .seconds(600)
        // Nothing listens on this port: only what a test puts into the page is there.
        page = WebPageModel(origin: Origin("http://localhost:9")!, configuration: .asksNobody, openExternal: { _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.isHidden = false
        try await until("the first load fails") { page.failed }
        try await show()
    }

    isolated deinit {
        WebQuestion.limit = .seconds(10)
        window.isHidden = true
        window.rootViewController = nil
    }

    private func show(_ html: String = "<p>a", from address: URL? = URL(string: "http://localhost:9")) async throws {
        page.webView.frame = root.view.bounds
        root.view.addSubview(page.webView)
        let title = UUID().uuidString
        page.webView.loadHTMLString("<title>\(title)</title>" + html, baseURL: address)
        try await until("the page is there") { page.webView.title == title && !page.webView.isLoading }
    }

    private func until(_ what: Comment, at place: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
        try await eventually(what, at: place) { done() }
    }

    /// What the page's script came to. Nil while it waits.
    private final class Script { var result: String? }

    private func run(_ script: String) -> Script {
        let run = Script()
        page.webView.evaluateJavaScript("String(\(script))") { value, error in run.result = value as? String ?? "\(String(describing: error))" }
        return run
    }

    private var top: UIViewController {
        var top: UIViewController = root
        while let next = top.presentedViewController { top = next }
        return top
    }

    private func asked() async throws -> UIAlertController {
        try await until("the question is there") { top is UIAlertController && !top.isBeingPresented && !top.isBeingDismissed }
        return try #require(top as? UIAlertController)
    }

    private func press(_ index: Int, of alert: UIAlertController) async {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let action = alert.actions[index]
        let handler = action.value(forKey: "handler").map { unsafeBitCast($0 as AnyObject, to: Handler.self) }
        await withCheckedContinuation { done in alert.presentingViewController!.dismiss(animated: false) { done.resume() } }
        handler?(action)
    }

    @Test func aConfirmIsAskedAndAnswered() async throws {
        for (index, answer) in [(1, "true"), (0, "false")] {
            let script = run("confirm('Leave without saving?')")
            let alert = try await asked()
            #expect(alert.title == nil)
            #expect(alert.message == "Leave without saving?")
            #expect(alert.actions.map(\.title) == [String(localized: "Cancel", bundle: Words.bundle), String(localized: "OK", bundle: Words.bundle)])
            #expect(alert.actions.map(\.style) == [.cancel, .default])
            #expect(script.result == nil)
            await press(index, of: alert)
            try await until("the page has its answer") { script.result != nil }
            #expect(script.result == answer)
        }
    }

    @Test func anAlertIsShown() async throws {
        let script = run("alert('Saved.')")
        let alert = try await asked()
        #expect(alert.message == "Saved.")
        #expect(alert.actions.map(\.title) == [String(localized: "OK", bundle: Words.bundle)])
        await press(0, of: alert)
        try await until("the page goes on") { script.result != nil }
        #expect(script.result == "undefined")
    }

    @Test func aPromptGivesItsText() async throws {
        for (index, answer) in [(1, "New"), (0, "null")] {
            let script = run("prompt('Name?', 'Old')")
            let alert = try await asked()
            #expect(alert.message == "Name?")
            #expect(alert.textFields?.first?.text == "Old")
            alert.textFields?.first?.text = "New"
            await press(index, of: alert)
            try await until("the page has its answer") { script.result != nil }
            #expect(script.result == answer)
        }
    }

    @Test func oneQuestionAfterAnother() async throws {
        let script = run("[confirm('One?'), confirm('Two?')]")
        for question in ["One?", "Two?"] {
            try await until("the next question is there") { (top as? UIAlertController)?.message == question }
            await press(1, of: try await asked())
        }
        try await until("the page has its answers") { script.result != nil }
        #expect(script.result == "true,true")
    }

    @Test func onlyOurOwnPageMayAsk() async throws {
        // A frame of our own origin, and a page of none.
        try await show("<iframe srcdoc=\"<script>parent.told = [confirm('Frame?'), prompt('Frame?', 'a')] + ''</script>\"></iframe>")
        let frame = run("window.told")
        try await until("the frame has its answer") { frame.result != nil }
        #expect(frame.result == "false,")
        #expect(top === root)
        // The app lets no such page in: this looks at what is left if one came all the same.
        page.webView.navigationDelegate = nil
        try await show(from: nil)
        let other = run("confirm('Other?')")
        try await until("the other page has its answer") { other.result != nil }
        #expect(other.result == "false")
        #expect(top === root)
    }

    @Test func aPageOnNoScreenIsAnswered() async throws {
        page.webView.removeFromSuperview()
        let script = run("confirm('Leave?')")
        try await until("the page has its answer") { script.result != nil }
        #expect(script.result == "false")
        #expect(top === root)
    }

    @Test func aPageThatIsReplacedTakesItsQuestionAlong() async throws {
        let script = run("confirm('Leave?')")
        _ = try await asked()
        page.startOver(at: URL(string: "http://localhost:9")!)
        try await until("the question is gone") { top === root }
        try await until("the old page has its answer") { script.result != nil }
        #expect(script.result == "false")
        try await until("the first load of the new one fails") { page.failed }
        try await show()
        let next = run("confirm('Again?')")
        await press(1, of: try await asked())
        try await until("the new page has its answer") { next.result != nil }
        #expect(next.result == "true")
    }

    /// Taken back in the moment it comes.
    @Test func aQuestionTakenBackAtOnceDoesNotStay() async throws {
        for wait in [0, 40, 200] {
            let script = run("confirm('Leave?')")
            try await until("it is asked") { page.question != nil }
            // Taken back at different moments of its coming.
            try await Task.sleep(for: .milliseconds(wait))
            page.question?.cancel()
            try await until("the page has its answer") { script.result != nil }
            #expect(script.result == "false")
            // One that was still on its way has come by now, and must go too.
            try await Task.sleep(for: .seconds(1))
            try await until("no question stays") { top === root }
        }
    }

    #if DEBUG
    @Test func aPageThatEndsTakesItsQuestionAlong() async throws {
        _ = run("confirm('Leave?')")
        _ = try await asked()
        #expect(DebugSceneDelegate.endWebProcess(of: page.webView))
        try await until("the question is gone") { top === root }
    }
    #endif

    @Test func aQuestionComesOverWhatIsOpen() async throws {
        let sheet = UIViewController()
        await withCheckedContinuation { done in root.present(sheet, animated: false) { done.resume() } }
        let script = run("confirm('Leave?')")
        #expect(try await asked().presentingViewController === sheet)
        // It goes, and the question with it, unanswered.
        root.dismiss(animated: false)
        try await until("the page has its answer") { script.result != nil }
        #expect(script.result == "false")
    }

    /// The system shows one thing at a time: a file that arrives during a question is offered after it.
    @Test func aDownloadDuringAQuestionIsStillOffered() async throws {
        let shell = ShellController(page: page, bridge: ShellBridge())
        let host = UIHostingController(rootView: ShellView(page: page, controller: shell))
        window.rootViewController = host
        try await until("the page is on the screen") { page.webView.window != nil }
        let script = run("confirm('Leave?')")
        try await until("the question is there") { host.presentedViewController is UIAlertController && !host.presentedViewController!.isBeingPresented }
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        try Data("a".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        page.kept(file)
        // Time for the file to try while the question is up.
        try await Task.sleep(for: .milliseconds(500))
        await press(1, of: try #require(host.presentedViewController as? UIAlertController))
        try await until("the page has its answer") { script.result != nil }
        #expect(script.result == "true")
        try await until("the file is offered") { host.presentedViewController?.isBeingPresented == false }
        #expect(!(host.presentedViewController is UIAlertController))
        await withCheckedContinuation { done in host.dismiss(animated: false) { done.resume() } }
    }

    @Test func aQuestionWaitsForWhatIsOnItsWay() async throws {
        for opens in [true, false] {
            let sheet = UIViewController()
            if opens {
                root.present(sheet, animated: true)
            } else {
                await withCheckedContinuation { done in root.present(sheet, animated: false) { done.resume() } }
                root.dismiss(animated: true)
            }
            let script = run("confirm('Leave?')")
            let alert = try await asked()
            #expect(alert.presentingViewController === (opens ? sheet : root))
            await press(1, of: alert)
            try await until("the page has its answer") { script.result != nil }
            #expect(script.result == "true")
            if opens { await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } } }
        }
    }
}

extension WKWebViewConfiguration {
    /// Asks nobody whether an address is a known fraud. WebKit shows a page's question only once it has that answer,
    /// which a slow machine gets after the test, and WebKit seems to end the app when the page has gone by then.
    @MainActor static var asksNobody: WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        return configuration
    }
}

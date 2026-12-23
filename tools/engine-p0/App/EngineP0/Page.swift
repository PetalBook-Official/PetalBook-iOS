import WebKit

/// A page that sends a request with a body to the engine, by the way the real app would: a scheme of the app's own.
@MainActor final class Page: NSObject, WKURLSchemeHandler {
    let web: WKWebView

    override init() {
        let configuration = WKWebViewConfiguration()
        let relay = Relay()
        configuration.setURLSchemeHandler(relay, forURLScheme: "petalbook")
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: configuration)
        super.init()
        relay.page = self
        web.load(URLRequest(url: URL(string: "petalbook://app/")!))
    }

    /// The handler belongs to the configuration, which would keep the page forever.
    private final class Relay: NSObject, WKURLSchemeHandler {
        weak var page: Page?
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) { page?.webView(webView, start: task) }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { page?.webView(webView, stop: task) }
    }

    private var stopped = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!, id = ObjectIdentifier(task)
        stopped.remove(id)
        guard url.path().hasPrefix("/device/api/") else { return answer(task, 200, "text/html", Data("<!doctype html><title>P0</title>".utf8)) }
        let method = task.request.httpMethod ?? "GET", body = task.request.httpBody ?? Data()
        Task {
            let (status, data) = await Task.detached { Engine.handle(method, url.path(), body) }.value
            if stopped.remove(id) == nil { answer(task, status, "application/json", data) }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

    private func answer(_ task: any WKURLSchemeTask, _ status: Int, _ type: String, _ data: Data) {
        task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": type + "; charset=utf-8", "Content-Length": "\(data.count)"])!)
        task.didReceive(data)
        task.didFinish()
    }

    /// Sends text, and gives what the engine read back from the file.
    func send(_ text: String) async throws -> [String: Any] {
        for _ in 0..<200 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        let answer = try await web.callAsyncJavaScript("""
            const start = performance.now()
            const r = await fetch('/device/api/pages/7', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ body: text }) })
            const got = await r.json()
            return JSON.stringify({ op: 'page', status: r.status, same: got.body === text, bytes: got.bytes ?? 0, ms: performance.now() - start, error: got.error })
            """, arguments: ["text": text], contentWorld: .page) as? String ?? "{}"
        return try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any] ?? [:]
    }

    static let sample = "From the page 页面 🌷\n" + String(repeating: "A line of the page. 页面里的一行。\n", count: 2000)
}

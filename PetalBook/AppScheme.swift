import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves `petalbook://app/`: the files of the interface, `/api/…` from the server, and `/device/api/…` from the engine on
/// this device. Which of them a page gets is of its place: `carrier`.
@MainActor final class AppScheme: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "petalbook"
    nonisolated static let start = URL(string: "petalbook://app/")!

    /// Core's policy for its page (`client/webui/webui.go`), without the captcha's parts.
    private static let policy = "default-src 'self'; script-src 'self'; frame-src 'self'; img-src 'self' data: blob: https: http:; "
        + "style-src 'self' 'unsafe-inline'; font-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"

    /// The header with the secret of a sign-in that is under way. The page is not told of it, and cannot set it.
    nonisolated static let signInHeader = "PetalBook-Signin"

    private struct Forwarded {
        let task: any WKURLSchemeTask
        let transfer: URLSessionDataTask
        /// The web view that asked.
        let page: ObjectIdentifier
        /// That it was sent with.
        let secret: String?
        /// An answer that may say that the server no longer knows the sign-in: the page is told once it is read.
        var held: (answer: HTTPURLResponse, body: Data)?
    }

    /// The sign-in that is under way, as far as the page's requests go.
    struct Attempt: Equatable {
        let secret: String
        /// The session that was made in it, once there is one: the page is then the new person's.
        var session: String?
    }
    var attempt: Attempt?
    /// The last session that was made in a sign-in, also after the server forgot the sign-in.
    var signInSession: String?
    /// The engine, and whether it takes nothing new just now. Nil: there is none for whoever the page is.
    var engine: () async -> Engine? = { nil }
    var isEngineHeld: () -> Bool = { false }
    /// For the account's page: the engine of the pages without an account, once there are some.
    var localEngine: () async -> Engine? = { nil }
    /// How many writes of the page's `engine` is at.
    private(set) var writing = 0
    private var asked: [ObjectIdentifier: (work: Task<Void, Never>, page: ObjectIdentifier)] = [:]
    /// Web views that were given up. What they still ask is not answered.
    private let left = NSHashTable<WKWebView>.weakObjects()
    /// What was fetched for somebody who signed out is not kept.
    var person = 0 { didSet { personGoes() } }
    /// Told of it, to give up what is under way.
    var personGoes: () -> Void = {}

    let place: PlaceKind
    private let server: URL
    let cookies: ServerCookies
    /// Asked for before the cookies were there.
    private var early: [(task: any WKURLSchemeTask, page: ObjectIdentifier)] = []
    /// How many of the pages' requests still wait for an answer.
    var waiting: Int { asked.count + early.count + byTask.count }
    /// Of the interface that is shown; another folder only when a new interface does not start.
    var files: URL
    private var byTransfer: [Int: Forwarded] = [:]
    private var byTask: [ObjectIdentifier: Int] = [:]
    /// Keeps this object for as long as the app runs, as its one page needs it.
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = cookies.storage
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    /// `store` keeps the cookies: the page's own, or they are gone with this object.
    init(server: URL, files: URL, store: WKWebsiteDataStore = .nonPersistent(), place: PlaceKind = .account) {
        self.place = place
        self.server = server
        self.files = files
        cookies = ServerCookies(store)
    }

    enum Route: Equatable {
        case server, device
        /// The pages without an account, as the account's page asks for them.
        case local
        case file(String), none

        /// An answer of the server or of an engine: never a page, nor a frame.
        var isData: Bool { self == .server || self == .device || self == .local }
    }

    /// The server's part of the address, a file of the interface, or nothing of ours.
    static func route(_ url: URL) -> Route {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == "app", url.port == nil else { return .none }
        let path = url.path(percentEncoded: false)
        // Judged as the server would read it: `/x/../api` is not a file, `/api/../x` not the server's.
        // By bytes: a mark that joins the slash before it makes one character with it.
        let parts = path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self).lowercased() }
        if parts.contains(where: { $0 == ".." || $0 == "." }) || path.contains("\0") { return .none }
        // The app's own, with credentials the page never sees. However it is written: something on the way to the server may
        // not mind the case, or a second slash.
        if parts.first == "oauth" || parts.starts(with: ["api", "app"]) { return .none }
        if path.hasPrefix("/api/") { return .server }
        // Nothing else that looks like it: the engine reads the address as it is.
        if parts.first == "device" {
            func begins(_ start: String) -> Bool { path.hasPrefix(start) && url.path().hasPrefix(start) }
            return begins("/device/api/") ? .device : begins("/device/local/api/") ? .local : .none
        }
        #if DEBUG
        if path.hasPrefix("/probe/") { return .server }
        #endif
        return .file(path)
    }

    /// Who answers a request.
    enum Carrier: Equatable {
        case server
        /// The engine of the place.
        case engine
        case localEngine
        case file(String)
        /// Nobody, as the page is in this place: nothing is sent.
        case refused
        case none
    }

    /// Core's `docs/api.md`, "Which engine a request reaches".
    static func carrier(_ url: URL, _ method: String, in place: PlaceKind) -> Carrier {
        switch route(url) {
        case .file(let path): return .file(path)
        case .none: return .none
        case .device: return .engine
        case .server: return place == .account ? .server : .refused
        case .local:
            guard place == .account else { return .refused }
            if ["GET", "HEAD"].contains(method) { return .localEngine }
            // The record of what was copied to an account is all that the account's page writes there.
            let parts = url.path().split(separator: "/", omittingEmptySubsequences: false)
            return method == "PUT" && parts.count == 6 && parts[4] == "handover" && !parts[5].isEmpty ? .localEngine : .refused
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard !left.contains(webView) else { return }
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let page = ObjectIdentifier(webView)
        #if DEBUG
        if url.path() == "/probe-native/memory" { return answer(task, status: 200, type: "application/json", Data(MemoryMeter.shared.report().utf8)) }
        #endif
        switch Self.carrier(url, task.request.httpMethod ?? "GET", in: place) {
        case .server: forward(task, page)
        case .engine: ask(task, page, isLocal: false)
        case .localEngine: ask(task, page, isLocal: true)
        case .file(let path): serve(path, to: task)
        case .refused: refuse(task)
        case .none: answer(task, status: 404, type: "text/plain", Data())
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        // A task that was stopped must not be told anything more: WebKit raises an exception.
        early.removeAll { $0.task === task }
        if let asked = asked.removeValue(forKey: ObjectIdentifier(task)) { return asked.work.cancel() }
        guard let id = byTask.removeValue(forKey: ObjectIdentifier(task)) else { return }
        byTransfer.removeValue(forKey: id)?.transfer.cancel()
    }

    /// The web view goes, and WebKit need not say so for each of its tasks: from here on none of them is told anything, which
    /// would end the app. What was being written goes on, as the page may have said it on its way out.
    func leave(_ webView: WKWebView) {
        left.add(webView)
        let page = ObjectIdentifier(webView)
        early.removeAll { $0.page == page }
        asked = asked.filter { $0.value.page != page }
        for (id, forwarded) in byTransfer where forwarded.page == page {
            byTransfer[id] = nil
            byTask[ObjectIdentifier(forwarded.task)] = nil
            if ["GET", "HEAD"].contains(forwarded.task.request.httpMethod ?? "GET") { forwarded.transfer.cancel() }
        }
    }

    // MARK: Files

    private func serve(_ path: String, to task: any WKURLSchemeTask) {
        let file = files.appending(path: Self.isPage(path) ? "/index.html" : path)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return answer(task, status: 404, type: "text/plain", Data())
        }
        answer(task, status: 200, type: Self.type(of: file), data)
    }

    /// One of the web app's own pages, not a file. As in Core's `clientRoutes` (`client/webui/webui.go`): the names
    /// of spaces, folders, tags and pages may have a dot.
    static func isPage(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let first = parts.first, let last = parts.last else { return true }
        return ["s", "f", "t", "p"].contains(first) || !last.contains(".")
    }

    static func type(of file: URL) -> String {
        switch file.pathExtension {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "webmanifest": "application/manifest+json"
        case "woff2": "font/woff2"
        default: UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    private func answer(_ task: any WKURLSchemeTask, status: Int, type: String, _ data: Data, more: [String: String] = [:]) {
        let headers = ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-cache",
                       "Content-Security-Policy": Self.policy, "X-Content-Type-Options": "nosniff"].merging(more) { $1 }
        task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    /// In the server's words, and below `/device/` with an engine's mark, so that the page takes it for an answer.
    private func refuse(_ task: any WKURLSchemeTask) {
        let isDevice = task.request.url.map { Self.route($0) != .server } ?? false
        answer(task, status: 404, type: "application/json", Data(#"{"error":"not_found","message":"No such endpoint."}"#.utf8), more: isDevice ? ["PetalBook-API": "1"] : [:])
    }

    // MARK: The device

    private func find(isLocal: Bool) async -> Engine? { isLocal ? await localEngine() : await engine() }

    /// Of a page of ours alone, in the window itself. A frame with somebody else's content has another origin, or none.
    static func mayAskDevice(_ request: URLRequest) -> Bool {
        guard let page = request.mainDocumentURL, page.scheme?.lowercased() == scheme, page.host()?.lowercased() == "app" else { return false }
        return ["Origin", "Referer"].allSatisfy {
            guard let said = request.value(forHTTPHeaderField: $0) else { return true }
            return said == "petalbook://app" || said.hasPrefix("petalbook://app/")
        }
    }

    /// The request as the engine gets it: the address as it was written, and no credential. Each engine is asked below
    /// `/device/api/`.
    static func engineRequest(for original: URLRequest) -> Engine.Request? {
        guard let url = original.url else { return nil }
        let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
        let header = (original.allHTTPHeaderFields ?? [:]).filter { !own.contains($0.key.lowercased()) }
        var path = url.path(percentEncoded: true)
        if route(url) == .local { path = "/device" + path.dropFirst("/device/local".count) }
        return .init(method: original.httpMethod ?? "GET", path: path + query, header: header)
    }

    private func ask(_ task: any WKURLSchemeTask, _ page: ObjectIdentifier, isLocal: Bool) {
        guard Self.mayAskDevice(task.request), let request = Self.engineRequest(for: task.request) else {
            return answer(task, status: 404, type: "text/plain", Data())
        }
        let id = ObjectIdentifier(task), body = task.request.httpBody, stream = Handed(task.request.httpBodyStream)
        let isWrite = !["GET", "HEAD"].contains(request.method)
        let work = Task {
            /// WebKit raises an exception when a task is told something after it was stopped.
            @MainActor func end(_ tell: () -> Void) {
                if asked[id] != nil, !Task.isCancelled { asked[id] = nil; tell() }
            }
            do {
                // Whole, or not at all.
                var content = body
                if isWrite, content == nil { content = try await stream.read() }
                try Task.checkCancellation()
                guard let engine = await find(isLocal: isLocal) else {
                    return end { if isLocal || place == .local { refuse(task) } else { answer(task, status: 404, type: "text/plain", Data()) } }
                }
                if isWrite, !isLocal, isEngineHeld() {
                    return end { answer(task, status: 503, type: "application/json", Data(#"{"error":"busy","message":"a sign-out is under way"}"#.utf8), more: ["PetalBook-API": "1"]) }
                }
                try Task.checkCancellation()
                // Counted from here on, with nothing in between: a sign-out waits for these.
                let counts = isWrite && !isLocal
                if counts { writing += 1 }
                defer { if counts { writing -= 1 } }
                let reply = isWrite ? try await Self.write(request, content ?? Data(), engine) : try await engine.handle(request)
                guard asked[id] != nil, let url = task.request.url,
                      let head = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.header) else { return }
                task.didReceive(head)
                while let part = try await reply.body.read() {
                    guard asked[id] != nil else { return }
                    task.didReceive(part)
                }
                end { task.didFinish() }
            } catch {
                end { task.didFailWithError(URLError(.cannotLoadFromNetwork)) }
            }
        }
        // Before it begins: that is only once this has returned.
        asked[id] = (work, page)
    }

    /// What was handed over is written to the end, also when the page no longer waits or the app is left.
    private static func write(_ request: Engine.Request, _ body: Data, _ engine: Engine) async throws -> Engine.Response {
        let time = BackgroundTime("write")
        defer { time.end() }
        return try await Task { try await engine.handle(request, body) }.value
    }

    /// The body of a request as WebKit gives it when it is not in memory. Only one reads it.
    private struct Handed: @unchecked Sendable {
        let stream: InputStream?
        init(_ stream: InputStream?) { self.stream = stream }

        func read() async throws -> Data {
            guard stream != nil else { return Data() }
            return try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    let stream = self.stream!
                    var all = Data(), part = [UInt8](repeating: 0, count: 64 << 10)
                    stream.open()
                    defer { stream.close() }
                    while true {
                        let count = stream.read(&part, maxLength: part.count)
                        if count < 0 { return done.resume(throwing: stream.streamError ?? URLError(.cannotDecodeRawData)) }
                        if count == 0 { return done.resume(returning: all) }
                        all.append(contentsOf: part[..<count])
                    }
                }
            }
        }
    }

    // MARK: The server

    /// What the page says of these is not passed on.
    private static let own: Set = ["origin", "referer", "cookie", "host", "authorization", signInHeader.lowercased()]

    /// The same request at the server's address, as if from the server's own page.
    static func request(for original: URLRequest, server: URL, secret: String? = nil) -> URLRequest? {
        guard let url = original.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = server.scheme
        parts.host = server.host()
        parts.port = server.port
        guard let target = parts.url else { return nil }
        var request = URLRequest(url: target)
        request.httpMethod = original.httpMethod
        for (name, value) in original.allHTTPHeaderFields ?? [:] where !own.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let secret, target.path().hasPrefix("/api/") { request.setValue(secret, forHTTPHeaderField: signInHeader) }
        if original.value(forHTTPHeaderField: "Origin") != nil {
            request.setValue(server.absoluteString, forHTTPHeaderField: "Origin")
        }
        if let stream = original.httpBodyStream { request.httpBodyStream = stream } else { request.httpBody = original.httpBody }
        return request
    }

    /// An answer of the server as a file. WebKit's own download knows no scheme but http(s) and blob.
    func download(_ url: URL) async throws -> URL {
        let from = Self.carrier(url, "GET", in: place)
        if from == .engine || from == .localEngine { return try await downloadFromDevice(url, isLocal: from == .localEngine) }
        guard from == .server, let request = Self.request(for: URLRequest(url: url), server: server) else { throw URLError(.badURL) }
        await cookies.ready()
        let whose = person
        let (temporary, response) = try await session.download(for: request)
        guard whose == person else {
            try? FileManager.default.removeItem(at: temporary)
            throw CancellationError()
        }
        cookies.keep()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let file = try FileOffers.place(for: http.suggestedFilename)
        do { try FileManager.default.moveItem(at: temporary, to: file) } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
        return file
    }

    /// A file of a space that is on the device: the engine has it, with or without a network.
    private func downloadFromDevice(_ url: URL, isLocal: Bool) async throws -> URL {
        guard let request = Self.engineRequest(for: URLRequest(url: url)), let engine = await find(isLocal: isLocal) else { throw URLError(.badURL) }
        let whose = person
        let reply = try await engine.handle(request)
        defer { reply.body.close() }
        guard reply.status == 200 else { throw URLError(.badServerResponse) }
        let head = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: reply.header)
        let file = try FileOffers.place(for: head?.suggestedFilename)
        do {
            guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else { throw URLError(.cannotCreateFile) }
            let to = try FileHandle(forWritingTo: file)
            defer { try? to.close() }
            while let part = try await reply.body.read() { try to.write(contentsOf: part) }
            // Somebody else signed in meanwhile: it is not theirs to be offered.
            guard whose == person else { throw CancellationError() }
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
        return file
    }

    // MARK: Files to send

    /// A file that is to be sent to another app, written to `file` as it comes, with the page's session and from whoever
    /// answers the page. Returns its size. No redirect is followed, and no more than `limit` bytes are taken.
    func fetch(_ url: URL, to file: URL, limit: Int) async throws -> Int {
        do { return try await fetched(url, to: file, limit: limit) } catch { throw SendOut.refusal(error) }
    }

    private func fetched(_ url: URL, to file: URL, limit: Int) async throws -> Int {
        let from = Self.carrier(url, "GET", in: place), whose = person
        let size: Int
        switch from {
        case .server:
            guard let request = Self.request(for: URLRequest(url: url), server: server) else { throw ShellBridge.Refusal.denied }
            await cookies.ready()
            defer { cookies.keep() }
            size = try await FileFetch(file: file, limit: limit).run(request, cookies: cookies.storage)
        case .engine, .localEngine:
            guard let request = Self.engineRequest(for: URLRequest(url: url)),
                  let engine = await find(isLocal: from == .localEngine) else { throw ShellBridge.Refusal.failed }
            let reply = try await engine.handle(request)
            defer { reply.body.close() }
            if reply.status != 200 {
                let body = (try? await reply.body.read()) ?? nil
                throw SendOut.refusal(status: reply.status, body: body ?? Data()) ?? .failed
            }
            let to = try FileFetch.create(file)
            defer { try? to.close() }
            var count = 0
            while let part = try await reply.body.read() {
                try Task.checkCancellation()
                count += part.count
                guard count <= limit else { throw ShellBridge.Refusal.tooLarge }
                try to.write(contentsOf: part)
            }
            size = count
        default:
            throw ShellBridge.Refusal.denied
        }
        // Somebody else signed in meanwhile: it is not theirs to send.
        guard whose == person else { throw ShellBridge.Refusal.failed }
        return size
    }

    private func forward(_ task: any WKURLSchemeTask, _ page: ObjectIdentifier) {
        guard cookies.isReady else {
            early.append((task, page))
            if early.count == 1 {
                Task {
                    await cookies.ready()
                    let all = early
                    early = []
                    for one in all { forward(one.task, one.page) }
                }
            }
            return
        }
        send(task, page, secret: attempt?.secret)
    }

    private func send(_ task: any WKURLSchemeTask, _ page: ObjectIdentifier, secret: String?) {
        guard let request = Self.request(for: task.request, server: server, secret: secret) else { return task.didFailWithError(URLError(.badURL)) }
        let transfer = session.dataTask(with: request)
        byTransfer[transfer.taskIdentifier] = Forwarded(task: task, transfer: transfer, page: page, secret: secret)
        byTask[ObjectIdentifier(task)] = transfer.taskIdentifier
        transfer.resume()
    }

    /// What the page is told: never a cookie or where a redirect goes, and the length and coding only as they still are.
    nonisolated static func headers(for response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        let coded = response.value(forHTTPHeaderField: "Content-Encoding") != nil
        for case let (name as String, value as String) in response.allHeaderFields {
            let lower = name.lowercased()
            if ["set-cookie", "set-cookie2", "location", "content-encoding", "transfer-encoding", "connection"].contains(lower) { continue }
            if coded && lower == "content-length" { continue }
            headers[name] = value
        }
        return headers
    }

    private static func setsSession(_ response: HTTPURLResponse) -> Bool {
        guard let url = response.url, let fields = response.allHeaderFields as? [String: String] else { return false }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).contains(where: Account.isSession)
    }

    private func tell(_ id: Int, _ http: HTTPURLResponse) {
        guard let task = byTransfer[id]?.task, let url = task.request.url,
              let told = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: Self.headers(for: http))
        else { return }
        task.didReceive(told)
    }

    /// The server no longer knows the sign-in, as after its own restart, and refuses whatever comes with its secret. A read is
    /// just made without it. Anything else is the page's to ask again: what makes a session needs another sign-in first.
    private func isResent(_ id: Int, _ forwarded: Forwarded, _ body: Data) -> Bool {
        guard (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String == "signin_expired" else { return false }
        if attempt?.secret == forwarded.secret { attempt = nil }
        guard forwarded.task.request.httpMethod ?? "GET" == "GET" else { return false }
        byTransfer[id] = nil
        send(forwarded.task, forwarded.page, secret: nil)
        return true
    }

    private func finish(_ id: Int, _ error: (any Error)?) {
        guard let forwarded = byTransfer.removeValue(forKey: id) else { return }
        byTask.removeValue(forKey: ObjectIdentifier(forwarded.task))
        if let error { forwarded.task.didFailWithError(error) } else { forwarded.task.didFinish() }
    }
}

// The session's queue is the main one.
extension AppScheme: URLSessionDataDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        let goesOn = MainActor.assumeIsolated {
            // Also of an answer the page no longer waits for.
            cookies.keep()
            guard let forwarded = byTransfer[id], let http = response as? HTTPURLResponse else { return true }
            if let secret = forwarded.secret, secret == attempt?.secret, Self.setsSession(http) {
                attempt?.session = cookies.session?.value
                signInSession = attempt?.session
            }
            // Also when another request found it out first.
            if forwarded.secret != nil, http.statusCode == 409 {
                byTransfer[id]?.held = (http, Data())
                return true
            }
            tell(id, http)
            return true
        }
        completionHandler(goesOn ? .allow : .cancel)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        MainActor.assumeIsolated {
            if byTransfer[id]?.held != nil { byTransfer[id]?.held?.body.append(data) } else { byTransfer[id]?.task.didReceive(data) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let id = task.taskIdentifier
        MainActor.assumeIsolated {
            if error == nil, let forwarded = byTransfer[id], let held = forwarded.held, isResent(id, forwarded, held.body) { return }
            if let held = byTransfer[id]?.held, error == nil {
                tell(id, held.answer)
                byTransfer[id]?.task.didReceive(held.body)
            }
            finish(id, error)
        }
    }
}

/// One download of `AppScheme.fetch`, in a session of its own: it is stopped as soon as it is over the limit.
private final class FileFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: URL
    private let limit: Int
    /// The end can come before anybody waits for it, when the fetch is given up as it begins. Both are told under the lock.
    private let lock = NSLock()
    private var done: CheckedContinuation<Int, any Error>?
    private var result: Result<Int, any Error>?
    /// All of the following is of the session's queue, which is serial.
    private var to: FileHandle?
    private var count = 0
    private var refused: (any Error)?

    init(file: URL, limit: Int) {
        self.file = file
        self.limit = limit
    }

    static func create(_ file: URL) throws -> FileHandle {
        try Data().write(to: file)
        return try FileHandle(forWritingTo: file)
    }

    func run(_ request: URLRequest, cookies: HTTPCookieStorage) async throws -> Int {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = cookies
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try Task.checkCancellation()
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                lock.withLock {
                    if let result { waiting.resume(with: result) } else { done = waiting }
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw ShellBridge.Refusal.failed }
            if let refusal = SendOut.refusal(status: http.statusCode) { throw refusal }
            guard response.expectedContentLength <= Int64(limit) else { throw ShellBridge.Refusal.tooLarge }
            to = try Self.create(file)
            completionHandler(.allow)
        } catch {
            refused = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard refused == nil else { return }
        do {
            count += data.count
            guard count <= limit else { throw ShellBridge.Refusal.tooLarge }
            try to?.write(contentsOf: data)
        } catch {
            refused = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? to?.close()
        let end: Result<Int, any Error> = (refused ?? error).map { .failure($0) } ?? .success(count)
        lock.withLock {
            if let done { done.resume(with: end) } else { result = end }
            done = nil
        }
    }
}

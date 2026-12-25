import Foundation
import Network
import PetalBookEngine
import Synchronization

/// Makes the requests of the engines to their server with the system's network: `engine/bind/transport.go` is the other
/// side. No cookies, nothing kept on the disk, no redirect followed. The headers hold tokens: they are for no log.
///
/// The first copy of a space and attachments wait for a network that costs nothing by the byte. The engine is told so as a
/// server would say that it is busy: that copy waits, and everything else goes on.
final class EngineNetwork: NSObject, Sendable {
    static let shared = EngineNetwork()

    private struct Head: Decodable {
        var Method, URL: String
        var Header: [String: String]
        var Length: Int64
    }

    private struct Answer: Encodable {
        var Status: Int
        var Header: [String: String]
    }

    private struct Exchange {
        var task: URLSessionDataTask?
        /// The engine reads slowly: the answer is held back.
        var isHeld = false
        /// It said to go on before it was held back.
        var goesOn = false
    }

    private struct Now {
        var exchanges: [Int64: Exchange] = [:]
        var isMetered = false, isOnline = true
        var back: @Sendable () -> Void = {}
    }

    /// Up to so much is read whole before it is sent, so that the system can send it again by itself.
    static let small: Int64 = 1 << 20

    private let now = Mutex(Now())
    private let monitor = NWPathMonitor()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let session = Mutex<URLSession?>(nil)

    override private init() {
        super.init()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.set(isOnline: path.status == .satisfied, isMetered: path.isExpensive || path.isConstrained)
        }
        monitor.start(queue: .global(qos: .utility))
    }

    /// Is called when there is a network again, or one that costs nothing.
    func whenBack(_ back: @escaping @Sendable () -> Void) { now.withLock { $0.back = back } }

    /// What the system says of the network, or a test.
    func set(isOnline: Bool, isMetered: Bool) {
        let back: (@Sendable () -> Void)? = now.withLock {
            let isBetter = isOnline && (!$0.isOnline || $0.isMetered && !isMetered)
            ($0.isOnline, $0.isMetered) = (isOnline, isMetered)
            return isBetter ? $0.back : nil
        }
        back?()
    }

    var held: Int { now.withLock { $0.exchanges.count } }

    /// Attachments, and the changes of a space from the begin: those are asked for with no commit that is here.
    static func waits(_ url: URL) -> Bool {
        let parts = url.path().split(separator: "/")
        guard parts.count == 5, parts.starts(with: ["api", "app", "spaces"]) else { return false }
        if parts[4] == "files" { return true }
        let names = Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
        return parts[4] == "changes" && names.isDisjoint(with: ["since", "contents"])
    }

    private func current() -> URLSession {
        session.withLock {
            if let session = $0 { return session }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.httpCookieAcceptPolicy = .never
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            // The engine ends what stands still, sooner than this.
            configuration.timeoutIntervalForRequest = 900
            let new = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            $0 = new
            return new
        }
    }

    // MARK: What the engine says

    func send(_ number: Int64, _ head: Data) {
        guard let head = try? JSONDecoder().decode(Head.self, from: head), let url = URL(string: head.URL) else {
            return PBEnd(number, "a request that cannot be read")
        }
        if Self.waits(url), now.withLock({ $0.isMetered }) {
            answer(number, .init(Status: 503, Header: ["PetalBook-API": "1", "Retry-After": "30", "Content-Type": "application/json"]))
            let body = Data(#"{"error":"waits_for_wifi","message":"it waits for a network that is not metered"}"#.utf8)
            _ = body.withUnsafeBytes { PBData(number, UnsafeMutableRawPointer(mutating: $0.baseAddress!), Int64($0.count)) }
            return PBEnd(number, nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = head.Method
        for (name, value) in head.Header { request.setValue(value, forHTTPHeaderField: name) }
        now.withLock { $0.exchanges[number] = Exchange() }
        guard head.Length != 0 else { return begin(number, request) }
        // Reading the body waits for the disk.
        let made = request
        Thread.detachNewThread { [self] in
            if head.Length > 0, head.Length <= Self.small { sendWhole(number, made, head.Length) } else { sendInParts(number, made, head.Length) }
        }
    }

    private func begin(_ number: Int64, _ request: URLRequest) {
        let task = current().dataTask(with: request)
        task.taskDescription = String(number)
        let isWanted = now.withLock {
            guard $0.exchanges[number] != nil else { return false }
            $0.exchanges[number]?.task = task
            return true
        }
        if isWanted { task.resume() } else { task.cancel() }
    }

    private func sendWhole(_ number: Int64, _ request: URLRequest, _ length: Int64) {
        var body = Data(), part = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = PBSendMore(number, &part, Int64(part.count))
            if count == 0, body.count == length { break }
            guard count > 0 else {
                now.withLock { $0.exchanges[number] = nil }
                return PBEnd(number, "the body broke off")
            }
            body.append(contentsOf: part[..<Int(count)])
        }
        var request = request
        request.httpBody = body
        begin(number, request)
    }

    /// The engine sees from what is read of a body that it moves.
    private func sendInParts(_ number: Int64, _ request: URLRequest, _ length: Int64) {
        var input: InputStream?, output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 256 << 10, inputStream: &input, outputStream: &output)
        guard let input, let output else { return PBEnd(number, "no stream") }
        var request = request
        request.httpBodyStream = input
        if length > 0 { request.setValue(String(length), forHTTPHeaderField: "Content-Length") }
        output.open()
        begin(number, request)
        defer { output.close() }
        var part = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = Int(PBSendMore(number, &part, Int64(part.count)))
            if count == 0 { return }
            // A body that ends early must not look like a whole one.
            guard count > 0 else { return stop(number, telling: "the body broke off") }
            var written = 0
            while written < count {
                // Not `write` alone: it waits forever when nobody reads any more.
                while !output.hasSpaceAvailable {
                    guard now.withLock({ $0.exchanges[number] != nil }), output.streamStatus != .error else { return }
                    usleep(2000)
                }
                let more = part.withUnsafeBufferPointer { output.write($0.baseAddress! + written, maxLength: count - written) }
                guard more > 0 else { return }
                written += more
            }
        }
    }

    func stop(_ number: Int64, telling why: String? = nil) {
        now.withLock { $0.exchanges.removeValue(forKey: number) }?.task?.cancel()
        if let why { PBEnd(number, why) }
    }

    func more(_ number: Int64) {
        now.withLock {
            guard let exchange = $0.exchanges[number] else { return }
            if exchange.isHeld {
                $0.exchanges[number]?.isHeld = false
                exchange.task?.resume()
            } else {
                $0.exchanges[number]?.goesOn = true
            }
        }
    }

    private func answer(_ number: Int64, _ answer: Answer) {
        // Strings and a number always can be written.
        PBAnswer(number, String(decoding: try! JSONEncoder().encode(answer), as: UTF8.self))
    }

    private static func number(_ task: URLSessionTask) -> Int64 { task.taskDescription.flatMap(Int64.init) ?? 0 }
}

extension EngineNetwork: URLSessionDataDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        answer(Self.number(dataTask), .init(Status: http.statusCode, Header: AppScheme.headers(for: http)))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let number = Self.number(dataTask)
        for part in data.regions where !part.isEmpty {
            let goesOn = part.withUnsafeBytes { PBData(number, UnsafeMutableRawPointer(mutating: $0.baseAddress!), Int64($0.count)) }
            if goesOn != 0 { continue }
            now.withLock {
                guard let exchange = $0.exchanges[number] else { return }
                $0.exchanges[number]?.goesOn = false
                if !exchange.goesOn, !exchange.isHeld {
                    $0.exchanges[number]?.isHeld = true
                    dataTask.suspend()
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let number = Self.number(task)
        now.withLock { $0.exchanges[number] = nil }
        if let error = error as NSError? { PBEnd(number, "\(error.domain) \(error.code)") } else { PBEnd(number, nil) }
    }
}

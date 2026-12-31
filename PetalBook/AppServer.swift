import Foundation

/// The app's own requests to the server, which the page neither makes nor sees: no cookies but those that are named, nothing
/// kept on the disk, and no redirect followed.
struct AppServer: Sendable {
    struct Answer: Sendable {
        let status: Int
        let body: Data
        let cookies: [HTTPCookie]

        func read<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder().decode(type, from: body) }
        /// The server's word for a refusal. Nil: this is not the server's answer, but that of something on the way.
        var error: String? { read(Refused.self)?.error }
        private struct Refused: Decodable { let error: String }
    }

    let url: URL
    private let session: URLSession

    init(_ url: URL, timeout: TimeInterval = 20) {
        self.url = url
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// As the server writes its own address.
    var origin: String {
        let text = url.absoluteString
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
    var client: String { "\(origin)/oauth/clients/ios" }

    func post(_ path: String, form: [(String, String)]) async throws -> Answer {
        try await send("POST", path, ("application/x-www-form-urlencoded", Data(Self.form(form).utf8)), [:])
    }

    static func form(_ all: [(String, String)]) -> String { all.map { "\(escaped($0))=\(escaped($1))" }.joined(separator: "&") }

    func post(_ path: String, json: [String: String] = [:], headers: [String: String]) async throws -> Answer {
        try await send("POST", path, ("application/json", JSONEncoder().encode(json)), headers)
    }

    func get(_ path: String, headers: [String: String]) async throws -> Answer { try await send("GET", path, nil, headers) }

    /// PUT and DELETE. Without `json` there is no body.
    func request(_ method: String, _ path: String, json: [String: String]?, headers: [String: String]) async throws -> Answer {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try await send(method, path, json.map { try ("application/json", encoder.encode($0)) }, headers)
    }

    private func send(_ method: String, _ path: String, _ body: (type: String, data: Data)?, _ headers: [String: String]) async throws -> Answer {
        guard let address = URL(string: origin + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: address)
        request.httpMethod = method
        if let body {
            request.httpBody = body.data
            request.setValue(body.type, forHTTPHeaderField: "Content-Type")
        }
        request.setValue(Self.identity, forHTTPHeaderField: "PetalBook-Client")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let fields = http.allHeaderFields as? [String: String] ?? [:]
        return Answer(status: http.statusCode, body: data, cookies: HTTPCookie.cookies(withResponseHeaderFields: fields, for: address))
    }

    /// `docs/api.md` of Core, "Client information".
    private static let identity = "ios/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") (os ios)"

    private static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))!
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

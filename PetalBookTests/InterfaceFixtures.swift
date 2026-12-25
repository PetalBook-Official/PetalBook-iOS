import Compression
import CryptoKit
import Foundation
import Network
@testable import PetalBook

/// A small HTTP server on this device alone, for as long as one test runs.
final class TestServer: @unchecked Sendable {
    /// `made` answers each request by itself, with a status, more lines of the head, and a body.
    enum Answer {
        case data(Data), redirect(String), cut(Data, of: Int), never, dropped
        case made(@Sendable (_ request: String) -> (Int, String, String))
        /// With this body, once the test says so. Everything else is answered meanwhile.
        case late(DispatchSemaphore, String, Int = 200)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test server")
    private var answers: [String: Answer] = [:]
    private var requests: [(path: String, head: String)] = []
    private let cookie: String

    init(cookie: String = "given=1; Path=/") async throws {
        self.cookie = cookie
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] in
                guard case .ready = $0 else { return }
                listener.stateUpdateHandler = nil
                started.resume()
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var asked: [String] { queue.sync { requests.map(\.path) } }
    var heads: [String] { queue.sync { requests.map(\.head) } }
    func set(_ path: String, _ answer: Answer?) { queue.sync { answers[path] = answer } }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            let all = before + (data ?? Data()), head = String(decoding: all, as: UTF8.self)
            // The body comes after the head, often by itself.
            let parts = head.components(separatedBy: "\r\n\r\n")
            let length = parts[0].split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if !isComplete, error == nil, parts.count < 2 || parts.dropFirst().joined(separator: "\r\n\r\n").utf8.count < length { return receive(connection, all) }
            let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            requests.append((path, head))
            func reply(_ status: String, _ more: String = "", length: Int, _ body: Data = Data()) {
                let top = "HTTP/1.1 \(status)\r\nContent-Length: \(length)\r\nSet-Cookie: \(cookie)\r\n\(more)Connection: close\r\n\r\n"
                connection.send(content: Data(top.utf8) + body, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
            switch answers[path] {
            case .data(let data): reply("200 OK", length: data.count, data)
            case .redirect(let to): reply("302 Found", "Location: \(to)\r\n", length: 0)
            case .cut(let data, let size): reply("200 OK", length: size, data)
            case .never: break
            case .dropped: connection.cancel()
            case .made(let make):
                let (status, more, body) = make(head)
                reply("\(status) Made", more, length: body.utf8.count, Data(body.utf8))
            case .late(let gate, let body, let status):
                DispatchQueue.global().async {
                    gate.wait()
                    gate.signal()
                    reply("\(status) Late", length: body.utf8.count, Data(body.utf8))
                }
            case nil: reply("404 Not Found", length: 0)
            }
        }
    }
}

/// Writes archives, also such as no honest program would.
struct ZipMaker {
    struct Entry {
        var name: String, content = Data(), mode: UInt32 = 0o100644, deflated = false
        /// What the entry says of itself where that is not true.
        var size: Int?, localName: String?, flags: UInt16 = 0, isGarbled = false
    }

    static func make(_ entries: [Entry]) -> Data {
        var archive = Data(), directory = Data()
        for entry in entries {
            let packed = entry.isGarbled ? Data(repeating: 0xff, count: 20) : entry.deflated ? deflate(entry.content) : entry.content
            let name = Data(entry.name.utf8), local = Data((entry.localName ?? entry.name).utf8)
            let size = UInt32(entry.size ?? entry.content.count), offset = UInt32(archive.count)
            let common = { (name: Data) in
                le(UInt16(20)) + le(entry.flags) + le(UInt16(entry.deflated ? 8 : 0)) + le(UInt32(0)) + le(UInt32(0))
                    + le(UInt32(packed.count)) + le(size) + le(UInt16(name.count)) + le(UInt16(0))
            }
            archive += le(UInt32(0x0403_4b50)) + common(local) + local + packed
            directory += le(UInt32(0x0201_4b50)) + le(UInt16(3 << 8 | 20)) + common(name) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0))
                + le(entry.mode << 16) + le(offset) + name
        }
        let count = UInt16(entries.count)
        return archive + directory + le(UInt32(0x0605_4b50)) + le(UInt32(0)) + le(count) + le(count)
            + le(UInt32(directory.count)) + le(UInt32(archive.count)) + le(UInt16(0))
    }

    static func deflate(_ data: Data) -> Data {
        var packed = Data()
        let filter = try! OutputFilter(.compress, using: .zlib) { if let part = $0 { packed.append(part) } }
        try! filter.write(data)
        try! filter.finalize()
        return packed
    }

    private static func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}

extension FileManager {
    func files(in folder: URL) -> Set<String> {
        let base = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let all = enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return Set(all.filter { !$0.hasDirectoryPath }.map { String($0.resolvingSymlinksInPath().path(percentEncoded: false).dropFirst(base.count)).trimmingPrefix("/").description })
    }
}

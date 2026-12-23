import Foundation

/// The C functions of the library. NO_ENGINE leaves them out, so that the linker leaves out the whole library: for the
/// size and the start of an app without it.
#if NO_ENGINE
enum Engine {
    static func run(_ op: String, pages: Int) -> [String: Any] { ["op": op, "error": "built without the engine"] }
    static func saveStart() {}
    static func saveStop() -> String { "" }
    static func handle(_ method: String, _ path: String, _ body: Data) -> (Int, Data) { (501, Data()) }
}
#else
import EngineP0Library

enum Engine {
    static let folder: String = {
        let folder = URL.applicationSupportDirectory.appending(path: "engine-p0")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.path
    }()

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String {
        guard let p else { return "" }
        defer { P0Free(p) }
        return String(cString: p)
    }

    private static func with<T>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>]) -> T) -> T {
        let c = strings.map { strdup($0)! }
        defer { c.forEach { free($0) } }
        return body(c)
    }

    static func run(_ op: String, pages: Int) -> [String: Any] {
        let text = with([folder, op]) { take(P0Run($0[0], $0[1], Int32(pages))) }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? ["op": op, "error": text]
    }

    static func saveStart() { with([folder]) { P0SaveStart($0[0]) } }
    static func saveStop() -> String { take(P0SaveStop()) }

    static func handle(_ method: String, _ path: String, _ body: Data) -> (Int, Data) {
        var status: Int32 = 0
        let text = with([folder, method, path]) { c in
            body.withUnsafeBytes { take(P0Handle(c[0], c[1], c[2], UnsafeMutableRawPointer(mutating: $0.baseAddress), Int32($0.count), &status)) }
        }
        return (Int(status), Data(text.utf8))
    }
}
#endif

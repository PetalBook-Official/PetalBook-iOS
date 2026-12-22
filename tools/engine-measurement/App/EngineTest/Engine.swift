import Foundation

/// The C functions of the Go library. With NO_ENGINE, which size.sh uses, there
/// is no library and nothing is measured.
enum Engine {
#if NO_ENGINE
    static func ops() -> [String] { [] }
    static func run(_ config: [String: Any]) -> [String: Any] { [:] }
    static func stress(_ config: [String: Any]) -> String { "built without the engine" }
    static func stop() {}
    static func unfinished(_ dir: String) -> Bool { false }
    static func check(_ dir: String) -> [String: Any] { [:] }
    static func progress() -> String { "" }
#else
    private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
        guard let pointer else { return "" }
        defer { EngineFree(pointer) }
        return String(cString: pointer)
    }

    private static func object(_ text: String) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? ["error": text]
    }

    private static func call(_ value: Any, _ body: (UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>?) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
        let c = strdup(String(decoding: data, as: UTF8.self))!
        defer { free(c) }
        return take(body(c))
    }

    static func ops() -> [String] { object(take(EngineOps())) as? [String] ?? [] }
    static func run(_ config: [String: Any]) -> [String: Any] { object(call(config) { EngineRun($0) }) as? [String: Any] ?? [:] }
    static func stress(_ config: [String: Any]) -> String { call(config) { EngineStress($0) } }
    static func stop() { EngineStop() }
    static func unfinished(_ dir: String) -> Bool {
        let c = strdup(dir)!
        defer { free(c) }
        return EngineUnfinished(c) != 0
    }
    static func check(_ dir: String) -> [String: Any] {
        let c = strdup(dir)!
        defer { free(c) }
        return object(take(EngineCheck(c))) as? [String: Any] ?? [:]
    }
    static func progress() -> String { take(EngineProgress()) }
#endif
}

import Foundation
import OSLog

/// The engine's warnings and errors in the system's log. `engine/bind/log.go` lets nothing of the person's into them.
enum EngineLog {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "engine")

    static func write(_ isError: Bool, _ line: String) {
        if isError { log.error("\(line, privacy: .public)") } else { log.warning("\(line, privacy: .public)") }
    }
}

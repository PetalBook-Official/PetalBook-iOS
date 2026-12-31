import Foundation
import SQLite3
import Testing

/// The databases named `local.db` below a folder.
func databases(in folder: URL) throws -> [URL] {
    let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
    let found = all.filter { $0.lastPathComponent == "local.db" }
    try #require(!found.isEmpty)
    return found
}

/// Writes the version into them, and leaves them as a closed app does: with no log beside them.
func setVersion(_ version: Int, in folder: URL) throws {
    for file in try databases(in: folder) {
        let path = file.path(percentEncoded: false)
        var database: OpaquePointer?
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        let written = sqlite3_exec(database, "PRAGMA user_version = \(version)", nil, nil, nil)
        try #require(sqlite3_close(database) == SQLITE_OK)
        try #require(written == SQLITE_OK)
        for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + end) }
    }
}

/// All that the folder holds, byte for byte.
func contents(of folder: URL) throws -> [String: Data] {
    let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? []
    var held: [String: Data] = [:]
    for file in all where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        held[file.path(percentEncoded: false)] = try Data(contentsOf: file)
    }
    try #require(!held.isEmpty)
    return held
}

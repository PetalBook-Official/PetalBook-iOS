import Foundation
import Testing
@testable import EngineP0

/// Whether it runs at all. The numbers of a simulator say nothing about a phone.
@MainActor @Suite(.serialized) struct EngineP0Tests {
    private func run(_ op: String, _ pages: Int) throws -> [String: Any] {
        var result = Engine.run(op, pages: pages)
        try #require(result["error"] == nil, "\(result)")
        result["each"] = nil
        print("P0", String(decoding: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
        return result
    }

    @Test(arguments: [1000, 10_000]) func indexSearchAndSave(pages: Int) throws {
        for op in ["generate", "index", "open", "search", "save"] {
            let result = try run(op, pages)
            if op == "open" { #expect(result["count"] as? Int == pages) }
        }
    }

    @Test func answeredSavesAreThere() async throws {
        _ = try run("generate", 1000)
        Engine.saveStart()
        try await Task.sleep(for: .seconds(3))
        #expect(Engine.saveStop() == "")
        let result = try run("check", 1000)
        #expect((result["acked"] as? Int ?? 0) > 0 && (result["problems"] as? [String]) == [])
    }

    @Test func thePageSendsABody() async throws {
        _ = try run("generate", 1000)
        let result = try await Page().send(Page.sample)
        print("P0", result)
        #expect(result["status"] as? Int == 200 && result["same"] as? Bool == true)
    }

    @Test func openingASpaceNeedsGit() throws {
        let result = try run("git", 0)
        #expect(result["refused"] is String)
    }
}

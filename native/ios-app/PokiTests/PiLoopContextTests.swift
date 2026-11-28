import Foundation
import PiSwiftAI
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class PiLoopContextTests: XCTestCase {
    func testLongTaskBoundsToolReplayAndKeepsRecentObservationsAndStablePrefixes() async throws {
        let steps = 128
        let server = try FakeCompletions(replies: (1...steps).map {
            FakeCompletions.tool("look", ["step": $0])
        } + [FakeCompletions.text("Finished all pages.")])
        let model = Model(id: "context-fixture", name: "Context fixture", api: .openAICompletions,
                          provider: "poki-custom", baseUrl: "http://127.0.0.1:\(server.port)/v1",
                          reasoning: false, input: [.text, .image],
                          cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                          contextWindow: 200_000, maxTokens: 100)
        let tool = ToolSpec(name: "look", description: "Read a page.", schema: [
            "type": "object", "properties": ["step": ["type": "integer"]], "required": ["step"],
        ])
        var performed = 0
        func output(_ step: Int) -> String {
            "Page \(step): \(step.isMultiple(of: 5) ? "Action failed" : "Read succeeded")\n"
                + String(repeating: "accessibility element \(step)\n", count: 350)
                + "\nEnd of page \(step)"
        }
        func picture(_ step: Int) -> String { Data("screenshot-\(step)".utf8).base64EncodedString() }
        let loop = PiLoop(provider: .custom, model: model, tools: [tool], sessionId: "context-session") { _ in
            performed += 1
            return PokiCore.ToolAnswer(text: output(performed), jpeg: Data("screenshot-\(performed)".utf8),
                                       isError: performed.isMultiple(of: 5))
        }

        let outcome = await loop.run("Read all 128 pages.", instructions: "Keep reading.", maxTurns: 140) { _ in }

        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(performed, steps)
        let requests = server.requests
        XCTAssertEqual(requests.count, 129, "The full task must run before its replay size is measured")
        guard requests.count == 129 else { return }
        let messages = try requests.map { try XCTUnwrap($0["messages"] as? [[String: Any]]) }
        let replay = messages.map { request in
            request.filter { $0["role"] as? String == "tool" }
                .compactMap { $0["content"] as? String }.reduce(0) { $0 + $1.count }
        }
        let firstHalf = replay.prefix(65).reduce(0, +)
        let total = replay.reduce(0, +)
        print("Tool replay: 64 steps=\(firstHalf) chars; 128 steps=\(total) chars; peak=\(replay.max() ?? 0) chars")
        XCTAssertLessThan(Double(total), Double(firstHalf) * 2.3, "Doubling a long task should roughly double replay")
        XCTAssertLessThan(replay.max() ?? 0, 80_000, "Old UI trees must leave the request window")
        XCTAssertLessThanOrEqual(messages.last!.filter { $0["role"] as? String == "tool" }.count, 11)
        let finalBody = String(decoding: try JSONSerialization.data(withJSONObject: requests.last!), as: UTF8.self)
        for step in 125...128 {
            XCTAssertTrue(messages.last!.contains { $0["content"] as? String == output(step) }, "Keep recent output \(step) intact")
            XCTAssertTrue(finalBody.contains(picture(step)), "Keep recent screenshot \(step) intact")
        }
        // No batch boundary falls between the fifth and sixth completed calls.
        XCTAssertEqual(try canonical(Array(messages[6].prefix(messages[5].count))), try canonical(messages[5]),
                       "An appended observation must not rewrite the preceding request prefix")
        let rawResults = loop.messages.compactMap { message -> ToolResultMessage? in
            if case .toolResult(let result) = message { return result }
            return nil
        }
        XCTAssertEqual(rawResults.count, 128, "Request compaction must not erase the session transcript")
        XCTAssertTrue(rawResults.first!.content.contains { if case .text(let text) = $0 { return text.text == output(1) }; return false })
    }

    private func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

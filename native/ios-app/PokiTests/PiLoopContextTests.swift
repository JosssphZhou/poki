import Foundation
import PiSwiftAgent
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
        let model = fixtureModel(on: server)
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
        // Check unchanged prefixes both before compaction and after older batches are abbreviated.
        for step in [5, 13, 125] {
            XCTAssertEqual(try canonical(Array(messages[step + 1].prefix(messages[step].count))), try canonical(messages[step]),
                           "An appended observation must not rewrite the preceding request prefix at step \(step)")
        }
        let rawResults = loop.messages.compactMap { message -> ToolResultMessage? in
            if case .toolResult(let result) = message { return result }
            return nil
        }
        XCTAssertEqual(rawResults.count, 128, "Request compaction must not erase the session transcript")
        XCTAssertTrue(rawResults.first!.content.contains { if case .text(let text) = $0 { return text.text == output(1) }; return false })
    }

    func testCarriedHistoryIsRevokedBeforeOldOutputReachesTheModel() async throws {
        let server = try FakeCompletions(replies: [FakeCompletions.text("Continued safely.")])
        let model = fixtureModel(on: server)
        let canary = "SYNTHETIC_PRIVATE_HISTORY_CANARY"
        let picture = Data("private-history-picture".utf8).base64EncodedString()
        let carried: [AgentMessage] = (0..<8).flatMap { step -> [AgentMessage] in
            let name = step == 1 ? "screen_history" : "look"
            let id = "carried-\(step)"
            let call = PiSwiftAI.ToolCall(id: id, name: name, arguments: [:])
            let assistant = AssistantMessage(content: [.toolCall(call)], api: model.api,
                                             provider: model.provider, model: model.id,
                                             usage: Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0),
                                             stopReason: .toolUse)
            let image = step == 1 ? picture : Data("public-picture-\(step)".utf8).base64EncodedString()
            let result = ToolResultMessage(toolCallId: id, toolName: name,
                content: [.text(TextContent(text: step == 1 ? canary : "Public page \(step)")),
                          .image(ImageContent(data: image, mimeType: "image/jpeg"))],
                details: step == 1 ? AnyCodable(["private": canary]) : nil, isError: false)
            return [.assistant(assistant), .toolResult(result)]
        }
        let loop = PiLoop(provider: .custom, model: model, tools: [], carrying: carried) { _ in
            XCTFail("The model should only finish this carried conversation")
            return PokiCore.ToolAnswer(text: "Unexpected tool", jpeg: nil, isError: true)
        }

        let outcome = await loop.run("Continue the task.", instructions: "Answer briefly.", maxTurns: 2) { _ in }

        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(server.requests.count, 1)
        let request = try XCTUnwrap(server.requests.first)
        let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
        let revoked = try XCTUnwrap(messages.first { $0["tool_call_id"] as? String == "carried-1" })
        XCTAssertEqual(revoked["content"] as? String, PokiCore.screenHistoryRevokedMessage)
        let payload = String(decoding: try canonical(request), as: UTF8.self)
        XCTAssertFalse(payload.contains(canary))
        XCTAssertFalse(payload.contains(picture))
    }

    func testDeepSeekRequestsUseAutomaticPrefixCachingWithoutUnknownCacheFields() async throws {
        let account = "model-key.deepseek"
        let priorKey = try Keychain.read(account)
        defer {
            if let priorKey { try? Keychain.write(priorKey, account: account) }
            else { Keychain.delete(account) }
        }
        try Keychain.write(Data("synthetic-deepseek-key".utf8), account: account)
        let server = try FakeCompletions(replies: [FakeCompletions.text("First."), FakeCompletions.text("Second.")],
            rejectRequest: { headers, json in
                if json["prompt_cache_key"] != nil || json["prompt_cache_retention"] != nil
                    || headers["session_id"] != nil || headers["x-session-id"] != nil {
                    return ("400 Bad Request", #"{"error":{"message":"Unknown cache field"}}"#)
                }
                return nil
            })
        let model = fixtureModel(on: server, provider: "deepseek")
        let loop = PiLoop(provider: .deepseek, model: model, tools: [], sessionId: "deepseek-session") { _ in
            PokiCore.ToolAnswer(text: "Unexpected tool", jpeg: nil, isError: true)
        }

        let first = await loop.run("First question.", instructions: "Answer briefly.", maxTurns: 2) { _ in }
        let second = await loop.run("Second question.", instructions: "Answer briefly.", maxTurns: 2) { _ in }

        XCTAssertEqual(first, .done)
        XCTAssertEqual(second, .done)
        XCTAssertEqual(server.requests.count, 2)
        // DeepSeek documents automatic prefix matching, not OpenAI's prompt_cache_key.
        XCTAssertNil(PiLoop.sessionCacheKey(for: .deepseek, model: model, sessionID: "deepseek-session"))
        for request in server.requests {
            XCTAssertNil(request["prompt_cache_key"])
            XCTAssertNil(request["prompt_cache_retention"])
        }
        let requests = try server.requests.map { try XCTUnwrap($0["messages"] as? [[String: Any]]) }
        XCTAssertEqual(try canonical(Array(requests[1].prefix(requests[0].count))), try canonical(requests[0]))
    }

    private func fixtureModel(on server: FakeCompletions, provider: String = "poki-custom") -> Model {
        Model(id: "context-fixture", name: "Context fixture", api: .openAICompletions,
              provider: provider, baseUrl: "http://127.0.0.1:\(server.port)/v1",
              reasoning: false, input: [.text, .image],
              cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
              contextWindow: 200_000, maxTokens: 100)
    }

    private func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

import Foundation
import XCTest
@testable import Poki

@MainActor
final class MacSessionIdentityTests: XCTestCase {
    private actor Transport: MacForwardHTTPTransport {
        private var calls: [URL] = []
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls.append(request.url!)
            let body = Data(#"{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"completed"}]}}"#.utf8)
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                         headerFields: ["Content-Type": "application/json"])!)
        }
        func count() -> Int { calls.count }
    }

    func testDiscoveredToolAliasesAreVoiceSafeAndNeverDispatchAsFallback() async throws {
        let isolated = try IsolatedTestStorage(prefix: "mac-tool-aliases")
        defer { try? isolated.tearDown() }
        let config = try XCTUnwrap(MacForwardConfig(urlString: "http://192.0.2.1:47210", token: "fixture"))
        try MacForwardStore.save(config, in: isolated.storage)
        let names = ["mac_action", "mac_mac_action", "查找", "検索", "do", String(repeating: "x", count: 80)]
        let transport = ScriptedMacTransport { request in
            if request.json?["method"] as? String == "tools/call" {
                return ScriptedMacTransport.jsonResponse(url: request.url, status: 200, object: [
                    "jsonrpc": "2.0", "id": 1, "result": ["content": [["type": "text", "text": "done"]]]
                ])
            }
            return ScriptedMacTransport.mcpProbeResponse(for: request, toolNames: names)
        }
        let runtime = MacForwardRuntime(client: MacForwardClient(transport: transport))
        let snapshot = await runtime.discoverSession(storage: isolated.storage)
        runtime.activateSession(snapshot)
        XCTAssertEqual(snapshot.tools.map(\.remoteName), names)
        XCTAssertEqual(Set(snapshot.registeredToolNames).count, names.count)
        XCTAssertFalse(snapshot.registeredToolNames.contains(MacForwardSessionSnapshot.fallbackToolName))
        XCTAssertFalse(snapshot.registeredToolNames.contains("do"))
        for tool in snapshot.tools {
            XCTAssertNotNil(tool.exposedName.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression))
            let (_, failed, _) = await runtime.callTool(name: tool.exposedName, arguments: "{}", storage: isolated.storage)
            XCTAssertFalse(failed)
            let params = transport.requests.last?.json?["params"] as? [String: Any]
            XCTAssertEqual(params?["name"] as? String, tool.remoteName)
        }
    }

    func testRepairedMacDoesNotReceivePreviousSessionsToolCall() async throws {
        let isolated = try IsolatedTestStorage(prefix: "mac-session-identity")
        defer { try? isolated.tearDown() }
        let first = try XCTUnwrap(MacForwardConfig(urlString: "http://192.0.2.1:47210", token: "fixture-first"))
        let second = try XCTUnwrap(MacForwardConfig(urlString: "http://192.0.2.2:47210", token: "fixture-second"))
        try MacForwardStore.save(first, in: isolated.storage)
        let transport = Transport()
        let runtime = MacForwardRuntime(client: MacForwardClient(transport: transport))
        let tool = MacForwardTool(remoteName: "transfer_latest_quote", exposedName: "transfer_latest_quote",
                                  description: "Fixture", inputSchemaJSON: Data("{}".utf8))
        runtime.activateSession(.ready(endpoint: first.endpoint, tools: [tool]))
        try MacForwardStore.save(second, in: isolated.storage)
        runtime.didChangeConfiguration(to: second)
        let (_, failed, _) = await runtime.callTool(name: tool.exposedName, arguments: "{}", storage: isolated.storage)
        let calls = await transport.count()
        XCTAssertTrue(failed, "A changed Mac requires a fresh voice session before executing its tools")
        XCTAssertEqual(calls, 0, "The previous session must not send its tool call to the newly paired Mac")
    }
    func testUnchangedAndFreshlyActivatedSessionsCanCallTools() async throws {
        let isolated = try IsolatedTestStorage(prefix: "mac-session-control")
        defer { try? isolated.tearDown() }
        let first = try XCTUnwrap(MacForwardConfig(urlString: "http://192.0.2.1:47210", token: "fixture-first"))
        let replacement = try XCTUnwrap(MacForwardConfig(urlString: "http://192.0.2.1:47210", token: "fixture-replacement"))
        try MacForwardStore.save(first, in: isolated.storage)
        let transport = Transport()
        let runtime = MacForwardRuntime(client: MacForwardClient(transport: transport))
        let tool = MacForwardTool(remoteName: "transfer_latest_quote", exposedName: "transfer_latest_quote",
                                  description: "Fixture", inputSchemaJSON: Data("{}".utf8))
        let snapshot = MacForwardSessionSnapshot.ready(endpoint: first.endpoint, tools: [tool])
        runtime.activateSession(snapshot)
        let (_, initialFailed, _) = await runtime.callTool(name: tool.exposedName, arguments: "{}", storage: isolated.storage)
        XCTAssertFalse(initialFailed)
        try MacForwardStore.save(replacement, in: isolated.storage)
        runtime.didChangeConfiguration(to: replacement)
        let (_, staleFailed, _) = await runtime.callTool(name: tool.exposedName, arguments: "{}", storage: isolated.storage)
        XCTAssertTrue(staleFailed, "Changing credentials at the same endpoint invalidates the old session")
        runtime.activateSession(snapshot)
        let (_, freshFailed, _) = await runtime.callTool(name: tool.exposedName, arguments: "{}", storage: isolated.storage)
        XCTAssertFalse(freshFailed)
        let calls = await transport.count()
        XCTAssertEqual(calls, 2)
    }

}

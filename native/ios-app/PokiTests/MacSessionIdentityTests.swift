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


    private struct ReconnectingTransport: MacForwardHTTPTransport {
        let reactivate: @MainActor @Sendable () -> Void
        let fail: Bool

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let response = ScriptedMacTransport { request in
                ScriptedMacTransport.mcpProbeResponse(for: request, toolNames: ["old_tool"])
            }
            let result = try await response.send(request)
            if response.requests.first?.json?["method"] as? String == "tools/list" {
                await reactivate()
                if fail { throw URLError(.cannotConnectToHost) }
            }
            return result
        }
    }

    func testOldFallbackCannotReplaceRestartedSessionOnSuccessOrFailure() async throws {
        let isolated = try IsolatedTestStorage(prefix: "mac-fallback-restart")
        defer { try? isolated.tearDown() }
        let config = try XCTUnwrap(MacForwardConfig(urlString: "http://192.0.2.1:47210", token: "fixture"))
        try MacForwardStore.save(config, in: isolated.storage)
        let tool = MacForwardTool(remoteName: "new_tool", exposedName: "new_tool",
                                  description: "Fixture", inputSchemaJSON: Data("{}".utf8))
        let fresh = MacForwardSessionSnapshot.ready(endpoint: config.endpoint, tools: [tool])
        for fail in [false, true] {
            let runtime = MacForwardRuntime()
            runtime.client = MacForwardClient(transport: ReconnectingTransport(reactivate: { [weak runtime] in
                runtime?.activateSession(fresh)
            }, fail: fail))
            runtime.activateSession(.unavailable(endpoint: config.endpoint, error: .protocolError("offline")))
            let (_, failed, _) = await runtime.callTool(name: MacForwardSessionSnapshot.fallbackToolName,
                                                        arguments: "{}", storage: isolated.storage)
            XCTAssertTrue(failed)
            XCTAssertEqual(runtime.sessionSnapshot, fresh)
            XCTAssertTrue(runtime.handlesTool("new_tool"))
        }
    }
}

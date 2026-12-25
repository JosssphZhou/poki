import XCTest
@testable import PokiCore

final class SessionComputerLifecycleTests: XCTestCase {
    func testDeletingAClientSessionDropsOnlyItsComputerMetadata() async throws {
        let (core, _, _) = makeCore()
        func initialize(_ computer: String) async throws -> String {
            let body: JSON = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "Synthetic client"],
                "_meta": ["poki/client": ["kind": "computer", "id": .string(computer), "name": .string(computer)]],
            ]]
            let response = await core.handle(RelayRequest(id: computer, method: "POST", headers: [:], body: body.serialized()))
            return try XCTUnwrap(response.headers["mcp-session-id"])
        }
        let first = try await initialize("first-computer")
        let second = try await initialize("second-computer")
        XCTAssertEqual(core.sessionComputers.value[first]?.id, "first-computer")
        XCTAssertEqual(core.sessionComputers.value[second]?.id, "second-computer")
        let deleted = await core.handle(RelayRequest(id: "delete-first", method: "DELETE", headers: ["mcp-session-id": first], body: ""))
        XCTAssertEqual(deleted.status, 200)
        XCTAssertNil(core.sessionComputers.value[first], "Ended sessions must not accumulate computer metadata")
        XCTAssertNil(core.clientNames.value[first])
        XCTAssertEqual(core.sessionComputers.value[second]?.id, "second-computer")
        _ = await core.handle(RelayRequest(id: "delete-second", method: "DELETE", headers: ["mcp-session-id": second], body: ""))
        XCTAssertTrue(core.sessionComputers.value.isEmpty)
    }
    func testDeletedSessionsAreRejectedBeforeAnyHostToolDispatch() async throws {
        let accessStates: [Bool?] = [nil, false, true]
        for access in accessStates {
            let (core, _, _) = makeCore { $0.computerAccess = { _ in access } }
            let calls = LockedBox(0)
            core.setHostTools([HostTool(name: "probe", description: "Synthetic dispatch probe", schemaJSON: "{}") { _, _, _ in
                calls.update { $0 += 1 }
                return PokiCore.ToolAnswer(text: "probe dispatched", jpeg: nil, isError: false)
            }])
            let hello: JSON = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
                "_meta": ["poki/client": ["kind": "computer", "id": "synthetic-computer", "name": "Synthetic computer"]],
            ]]
            let initialized = await core.handle(RelayRequest(id: "hello", method: "POST", headers: [:], body: hello.serialized()))
            let session = try XCTUnwrap(initialized.headers["mcp-session-id"])
            let tool: JSON = ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "probe"]]
            let before = await core.handle(RelayRequest(id: "before", method: "POST", headers: ["mcp-session-id": session], body: tool.serialized()))
            XCTAssertEqual(before.status, 200)
            XCTAssertEqual(calls.value, access == true ? 1 : 0)
            _ = await core.handle(RelayRequest(id: "delete", method: "DELETE", headers: ["mcp-session-id": session], body: ""))
            XCTAssertNil(core.sessionComputers.value[session])
            let after = await core.handle(RelayRequest(id: "after", method: "POST", headers: ["mcp-session-id": session], body: tool.serialized()))
            XCTAssertEqual(after.status, 404, "Ended sessions must initialize again")
            let stale = ["mcp-session-id": session]
            let batch = await core.handle(RelayRequest(id: "batch", method: "POST", headers: stale,
                                                       body: JSON.array([tool]).serialized()))
            XCTAssertEqual(batch.status, 404)
            XCTAssertEqual(calls.value, access == true ? 1 : 0, "Deleted session must not dispatch a host tool")
            for (method, status) in [("GET", 405), ("DELETE", 200)] {
                let response = await core.handle(RelayRequest(id: method, method: method, headers: stale, body: ""))
                XCTAssertEqual(response.status, status)
            }
            let fresh = await core.handle(RelayRequest(id: "fresh", method: "POST", headers: stale, body: hello.serialized()))
            XCTAssertNotEqual(try XCTUnwrap(fresh.headers["mcp-session-id"]), session)
            let (restarted, _, _) = makeCore()
            let resumed = await restarted.handle(RelayRequest(id: "resume", method: "POST", headers: stale, body: tool.serialized()))
            XCTAssertEqual(resumed.status, 200)
        }
    }

    func testPriorSessionResumesAndStaleHeaderRespectsMethodDispatch() async throws {
        let (core, _, _) = makeCore()
        let calls = LockedBox(0)
        core.setHostTools([HostTool(name: "probe", description: "Synthetic dispatch probe", schemaJSON: "{}") { _, _, _ in
            calls.update { $0 += 1 }
            return PokiCore.ToolAnswer(text: "probe dispatched", jpeg: nil, isError: false)
        }])
        let tool: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "probe"]]
        for body in [tool, JSON.array([tool])] {
            let resumed = await core.handle(RelayRequest(id: "stale", method: "POST", headers: ["mcp-session-id": "unknown-session"], body: body.serialized()))
            XCTAssertEqual(resumed.status, 200)
        }
        XCTAssertEqual(calls.value, 2)
        let stale = ["mcp-session-id": "unknown-session"]
        for (method, status) in [("GET", 405), ("DELETE", 200)] {
            let response = await core.handle(RelayRequest(id: method, method: method, headers: stale, body: ""))
            XCTAssertEqual(response.status, status)
        }
        let hello: JSON = ["jsonrpc": "2.0", "id": 2, "method": "initialize"]
        let initialized = await core.handle(RelayRequest(id: "hello", method: "POST", headers: stale, body: hello.serialized()))
        let session = try XCTUnwrap(initialized.headers["mcp-session-id"])
        let accepted = await core.handle(RelayRequest(id: "new", method: "POST", headers: ["mcp-session-id": session], body: tool.serialized()))
        XCTAssertEqual(accepted.status, 200)
        XCTAssertEqual(calls.value, 3)
    }

}

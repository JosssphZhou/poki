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
}

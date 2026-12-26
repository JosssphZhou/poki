import Foundation

struct MCPConnectorAccount { let id = UUID() }
struct MCPConnector {}
enum MCPConnectorError: Error {
    case offline
    static func words(_ error: Error) -> String { "failed" }
}

@MainActor final class MCPConnectors {
    static let shared = MCPConnectors()
    var results: [UUID: String] = [:]
    func reached(_ id: UUID, tools: [String]) { results[id] = tools.first }
    func failed(_ id: UUID, _ words: String) { results[id] = words }
}

actor McpClient {
    private var pending: [CheckedContinuation<[String], Error>] = []
    var waiting: Int { pending.count }
    func listAllTools() async throws -> [String] {
        try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func finish(_ result: Result<[String], Error>) {
        pending.removeLast().resume(with: result)
    }
    func close() {}
}

actor MCPSessions {
    func client(for account: MCPConnectorAccount, connector: MCPConnector) async throws -> McpClient {
        if let client = clients[account.id] { return client }
        let client = McpClient()
        clients[account.id] = client
        return client
    }
    func pending(_ id: UUID, count: Int = 1) async -> McpClient {
        while true {
            if let client = clients[id], await client.waiting == count { return client }
            await Task.yield()
        }
    }
    // SESSION_METHODS
}

@main struct Check {
    @MainActor static func main() async {
        let sessions = MCPSessions()
        for mode in ["success", "failure", "closed", "overlap", "latestFailure"] {
            let account = MCPConnectorAccount()
            let old = Task { await sessions.refresh(account, connector: MCPConnector()) }
            let first = await sessions.pending(account.id)
            if mode != "overlap" { await sessions.close(account.id) }
            if mode != "closed" {
                let fresh = Task { await sessions.refresh(account, connector: MCPConnector()) }
                let next = await sessions.pending(account.id, count: mode == "overlap" ? 2 : 1)
                if mode == "latestFailure" {
                    await next.finish(.failure(MCPConnectorError.offline))
                } else {
                    await next.finish(.success(["current"]))
                }
                await fresh.value
            }
            await first.finish(mode == "failure" ? .failure(MCPConnectorError.offline) : .success(["stale"]))
            await old.value
            print("\(mode):", MCPConnectors.shared.results[account.id] ?? "empty")
        }
    }
}

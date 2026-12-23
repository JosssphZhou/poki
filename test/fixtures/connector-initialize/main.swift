import Foundation

final class InitializeStub: URLProtocol, @unchecked Sendable {
    static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main struct Check {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InitializeStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for body in ["<html>OK</html>", "{}", #"{"jsonrpc":"2.0","id":1,"error":{"code":-32600,"message":"Bad initialize"}}"#] {
            InitializeStub.body = Data(body.utf8)
            do {
                _ = try await ConnectorProbe.run(URL(string: "https://fixture.invalid/mcp")!, session: session) { _, _ in }
                preconditionFailure("An HTTP 200 without MCP server info passed: \(body)")
            } catch ConnectorProbe.Failure.notMCP(200) {} catch { preconditionFailure("Wrong error: \(error)") }
        }
        InitializeStub.body = Data(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"Fixture"}}}"#.utf8)
        let probe = try await ConnectorProbe.run(URL(string: "https://fixture.invalid/mcp")!, session: session) { _, _ in }
        precondition(probe.serverName == "Fixture")
        InitializeStub.body = Data(#"{"result":{"serverInfo":{"name":"Fixture","title":" "}}}"#.utf8)
        let blankTitle = try await ConnectorProbe.run(URL(string: "https://fixture.invalid/mcp")!, session: session) { _, _ in }
        precondition(blankTitle.serverName == "Fixture")
        print("PASS: connector-initialize")
    }
}

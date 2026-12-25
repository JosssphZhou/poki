import Foundation
struct McpImplementation {init(name:String,version:String){}}
struct MCPConnectorAccount:Sendable {let id:UUID}
struct MCPConnector:Sendable {enum Sign {case none,token,oauth};var id=UUID();var url="https://fixture.invalid/mcp";var headerNames:[String]?=nil;var sign:Sign = .none;var clientID:String?=nil}
protocol McpAuthProvider:Sendable {}
struct Tokens {var tokens:String?}
enum MCPCredentials {static func header(_ name:String,connector:UUID)->String?{nil};static func token(_ id:UUID)->String?{nil};static func oauth(_ id:UUID)->Tokens?{nil};static func clientSecret(_ id:UUID)->String?{nil}}
struct MCPKeychainOAuthStore {init(_ id:UUID){}}
struct McpOAuthClientMetadata {init(redirectURIs:[String],applicationType:String,clientName:String,clientURI:String){}}
struct McpOAuthProvider {init(serverURL:URL,redirectURL:URL,clientMetadata:McpOAuthClientMetadata,clientID:String?,clientSecret:String?,store:MCPKeychainOAuthStore,onRedirect:@escaping @Sendable(URL) async throws->URL){}}
struct McpOAuthAuthAdapter:McpAuthProvider {init(provider:McpOAuthProvider){}}
struct StreamableHTTPTransport {init(url:URL,headers:[String:String],authProvider:(any McpAuthProvider)?,openGetStream:Bool){}}
struct CancellationToken:Sendable {}
struct AnyCodable:Sendable {}
struct McpToolResult:Sendable {}
struct McpSessionExpiredError:Error {}
enum MCPConnectorError:Error {case badAddress,signedOut;static func words(_ error:Error)->String{"failure"}}
@MainActor final class MCPConnectors {static let shared=MCPConnectors();func reached(_ id:UUID,tools:[String]){};func failed(_ id:UUID,_ words:String){}}
actor ConnectControl {
 static let shared=ConnectControl();var count=0;var calls:[UUID]=[];var waiting:[CheckedContinuation<Void,Never>]=[]
 func begin() async {count += 1;await withCheckedContinuation{waiting.append($0)}}
 func recordCall(_ id:UUID) {calls.append(id)}
 func release(){let all=waiting;waiting=[];for c in all{c.resume()}}
}
final class McpClient:@unchecked Sendable {
 let identifier=UUID()
 var expiresCalls=false
 private var didExpire=false
 private let lock=NSLock();private var connected=false
 init(requestTimeoutMs:Int,clientInfo:McpImplementation){}
 func markReady() {lock.withLock{connected=true}}
 var pauseProbe = false
 func isConnected() async->Bool {
  if pauseProbe { await ConnectControl.shared.begin() }
  return lock.withLock{connected}
 }
 func connect(transport:StreamableHTTPTransport) async throws {await ConnectControl.shared.begin();lock.withLock{connected=true}}
 func close() async {lock.withLock{connected=false}}
 func listAllTools() async throws->[String]{[]}
 func callTool(name:String,arguments:[String:AnyCodable],signal:CancellationToken?) async throws->McpToolResult {
  await ConnectControl.shared.recordCall(identifier)
  let expire=lock.withLock {if expiresCalls {didExpire=true;return true};return false}
  if expire {throw McpSessionExpiredError()}
  return McpToolResult()
 }
}

extension MCPSessions {
 func publish(_ id: UUID, _ client: McpClient) { clients[id] = client }
 func checkFailedWaiter(_ id: UUID) async {
  let slot = Connecting(id: UUID(), task: Task { throw CancellationError() })
  connecting[id] = slot
  do { _ = try await connected(slot, for: id); preconditionFailure() } catch {}
  precondition(connecting[id] == nil)
 }
 func seedResolvedPending(_ account:UUID,client:McpClient) {
  connecting[account]=Connecting(id:UUID(),task:Task {client})
 }
}

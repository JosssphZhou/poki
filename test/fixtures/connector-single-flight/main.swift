import Foundation
@main struct Check {
 static func main() async throws {
  let sessions=MCPSessions();let account=MCPConnectorAccount(id:UUID());let connector=MCPConnector()
  let first=Task {try await sessions.client(for:account,connector:connector)}
  for _ in 0..<10000 {if await ConnectControl.shared.count >= 1 {break};await Task.yield()}
  let second=Task {try await sessions.client(for:account,connector:connector)}
  try await Task.sleep(nanoseconds:100_000_000)
  await ConnectControl.shared.release()
  let a=try await first.value;let b=try await second.value
  precondition(a === b,"Concurrent requests opened different sessions")
  let count=await ConnectControl.shared.count;precondition(count==1)
  let cached = try await sessions.client(for:account,connector:connector)
  precondition(cached === a, "Connected client was not reused")
  await sessions.close(account.id)
  let closing=Task {try await sessions.client(for:account,connector:connector)}
  for _ in 0..<10000 {if await ConnectControl.shared.count >= 2 {break};await Task.yield()}
  await sessions.close(account.id);await ConnectControl.shared.release()
  do {_ = try await closing.value;preconditionFailure("Closed connection was revived")}catch is CancellationError {}
  let retrySessions=MCPSessions();let retryAccount=MCPConnectorAccount(id:UUID())
  let expired=McpClient(requestTimeoutMs:1,clientInfo:McpImplementation(name:"fixture",version:"1"));expired.expiresCalls=true;expired.markReady()
  await retrySessions.seedResolvedPending(retryAccount.id,client:expired)
  let oldCount=await ConnectControl.shared.count
  let retry=Task {try await retrySessions.call("fixture",arguments:[:],account:retryAccount,connector:connector,signal:nil)}
  let simultaneous=Task {try await retrySessions.call("fixture",arguments:[:],account:retryAccount,connector:connector,signal:nil)}
  for _ in 0..<10000 {if await ConnectControl.shared.count > oldCount {break};await Task.yield()}
  await ConnectControl.shared.release();_ = try await retry.value;_ = try await simultaneous.value
  let calls=await ConnectControl.shared.calls
  let fresh=calls.filter{$0 != expired.identifier}
  precondition(fresh.count==2 && Set(fresh).count==1,"Concurrent expiry did not share one fresh session")
  let finalCount=await ConnectControl.shared.count
  precondition(finalCount==oldCount+1,"Concurrent expiry opened duplicate retry sessions")
  await retrySessions.close(retryAccount.id)
  let stale = McpClient(requestTimeoutMs:1,clientInfo:MCPSessions.client)
  stale.pauseProbe = true
  await sessions.publish(account.id, stale)
  let probes = await ConnectControl.shared.count
  let delayed = Task { try await sessions.client(for:account,connector:connector) }
  while await ConnectControl.shared.count == probes { await Task.yield() }
  let replacement = McpClient(requestTimeoutMs:1,clientInfo:MCPSessions.client)
  replacement.markReady()
  await sessions.publish(account.id, replacement)
  await ConnectControl.shared.release()
  let resumed = try await delayed.value
  precondition(resumed === replacement)
  await sessions.close(account.id)
  let unpublished = McpClient(requestTimeoutMs:1,clientInfo:MCPSessions.client)
  unpublished.markReady()
  await sessions.seedResolvedPending(account.id, client:unpublished)
  await sessions.close(account.id)
  for _ in 0..<10000 {
   if !(await unpublished.isConnected()) { break }
   await Task.yield()
  }
  let leaked = await unpublished.isConnected()
  precondition(!leaked)
  await sessions.checkFailedWaiter(account.id)
  print("PASS: connector-single-flight")
 }
}

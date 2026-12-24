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
  print("PASS: connector-single-flight")
 }
}

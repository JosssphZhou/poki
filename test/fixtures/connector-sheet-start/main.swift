import Foundation
@main struct Check {
 @MainActor static func main() async throws {
  let sheet = MCPSignInSheet(); var finished = false
  let task = Task { do { _ = try await sheet.present(URL(string:"https://fixture.invalid/auth")!)} catch {}; finished = true }
  try await Task.sleep(nanoseconds:100_000_000)
  let finishedBeforeCancellation = finished
  sheet.cancel(); await task.value
  precondition(finishedBeforeCancellation,"start() false left sign-in suspended")
  print("PASS: connector-sheet-start")
 }
}

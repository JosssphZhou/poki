import Foundation
@main struct Check {
 static func main() {
  for text in ["Cookie: sid=alpha; cid=bravo", "Authorization: Bearer abc", "x-api-key: \"a key with spaces\""] {
   let out = LocalModelErrorDiagnosticLog.scrubErrorText(text)
   for secret in ["alpha", "bravo", "abc", "a key with spaces"] { precondition(!out.contains(secret), "Credential remained: \(out)") }
  }
  let out = LocalModelErrorDiagnosticLog.scrubErrorText("failed for abc", apiKey:"abc")
  precondition(!out.contains("abc"), "Short custom key remained")
  for (key,raw,secret) in [("oo","Cookie: sid=session-alpha-123","session-alpha-123"),("key","x-api-key: header-fixture-secret","header-fixture-secret"),("token","https://fixture.invalid/?token=query-fixture-secret","query-fixture-secret")] {
   let scrubbed=LocalModelErrorDiagnosticLog.scrubErrorText(raw,apiKey:key)
   precondition(!scrubbed.contains(secret),"Key replacement damaged credential labels: \(scrubbed)")
  }
  print("PASS: diagnostic-header-redaction")
 }
}

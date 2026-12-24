import Foundation
@main struct Check {
 static func main() {
  for text in ["Cookie: sid=alpha; cid=bravo", "Authorization: Bearer abc", "x-api-key: \"a key with spaces\""] {
   let out = LocalModelErrorDiagnosticLog.scrubErrorText(text)
   for secret in ["alpha", "bravo", "abc", "a key with spaces"] { precondition(!out.contains(secret), "Credential remained: \(out)") }
  }
  let out = LocalModelErrorDiagnosticLog.scrubErrorText("failed for abc", apiKey:"abc")
  precondition(!out.contains("abc"), "Short custom key remained")
  print("PASS: diagnostic-header-redaction")
 }
}

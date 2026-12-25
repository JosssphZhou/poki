import Foundation
@main struct Check {
 static func main() {
  for text in [#"Cookie: "alpha"; cid=bravo"#, "Cookie: sid=alpha; cid=bravo", "Authorization: Bearer abc", "x-api-key: \"a key with spaces\""] {
   let out = LocalModelErrorDiagnosticLog.scrubErrorText(text)
   for secret in ["alpha", "bravo", "abc", "a key with spaces"] { precondition(!out.contains(secret), "Credential remained: \(out)") }
  }
  for key in ["sk-1234:secretSuffix", "sk-1234+secretSuffix", "AIza1234567890:secretSuffix"] {
   let output = LocalModelErrorDiagnosticLog.scrubErrorText("bad credential " + key, apiKey: key)
   precondition(!output.contains("secretSuffix"))
  }
  for key in ["a", "e", "none"] {
   let raw = "a failure with none [redacted]"
   precondition(LocalModelErrorDiagnosticLog.scrubErrorText(raw, apiKey: key) == raw)
  }
  let json = #"{"headers":{"x-api-key":"private\"value","Cookie":"one=alpha; two=bravo"},"error":{"message":"still useful"}}"#
  let result = LocalModelErrorDiagnosticLog.scrubErrorText(json)
  precondition(result.contains("still useful") && !result.contains("private") && !result.contains("value") && !result.contains("bravo"))
  for (key,raw,secret) in [("oo","Cookie: sid=session-alpha-123","session-alpha-123"),("key","x-api-key: header-fixture-secret","header-fixture-secret"),("token","https://fixture.invalid/?token=query-fixture-secret","query-fixture-secret")] {
   let scrubbed=LocalModelErrorDiagnosticLog.scrubErrorText(raw,apiKey:key)
   precondition(!scrubbed.contains(secret),"Key replacement damaged credential labels: \(scrubbed)")
  }
  print("PASS: diagnostic-header-redaction")
 }
}

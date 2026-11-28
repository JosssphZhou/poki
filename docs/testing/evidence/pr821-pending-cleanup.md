# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Fixed Simulator pending-cleanup run

Raw local log SHA-256: `0c09da2d3ca48e05a2b25e6cbe7a94ab5164f319ba5dc1442ca64d1854cc20d1`

```text
Test Suite 'Selected tests' started at 2026-11-28 23:16:48.151.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 23:16:48.151.
Test Suite 'ComposerDraftFlowUITests' started at 2026-11-28 23:16:48.151.
Test Case '-[PokiUITests.ComposerDraftFlowUITests testSameDraftSurvivesFullAppConversationChange]' started.
Test Case '-[PokiUITests.ComposerDraftFlowUITests testSameDraftSurvivesFullAppConversationChange]' passed (18.971 seconds).
Test Suite 'ComposerDraftFlowUITests' passed at 2026-11-28 23:17:07.123.
Test Suite 'PokiUITests.xctest' passed at 2026-11-28 23:17:07.124.
Test Suite 'Selected tests' passed at 2026-11-28 23:17:07.124.
** TEST SUCCEEDED **
```

## Generation guard removed failing baseline

Raw local log SHA-256: `5abb894aad52f16c87243208acb07ef00ce3d90e83c73fc798f2c6c6b7c1c28e`

```text
Test Suite 'Selected tests' started at 2026-11-28 23:18:26.022.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 23:18:26.023.
Test Suite 'ComposerDraftFlowUITests' started at 2026-11-28 23:18:26.023.
Test Case '-[PokiUITests.ComposerDraftFlowUITests testSameDraftSurvivesFullAppConversationChange]' started.
native/ios-app/PokiUITests/ComposerDraftFlowUITests.swift:32: error: -[PokiUITests.ComposerDraftFlowUITests testSameDraftSurvivesFullAppConversationChange] : XCTAssertEqual failed: ("Optional("")") is not equal to ("Optional("31415926")")
Test Case '-[PokiUITests.ComposerDraftFlowUITests testSameDraftSurvivesFullAppConversationChange]' failed (19.096 seconds).
Test Suite 'ComposerDraftFlowUITests' failed at 2026-11-28 23:18:45.120.
Test Suite 'PokiUITests.xctest' failed at 2026-11-28 23:18:45.120.
Test Suite 'Selected tests' failed at 2026-11-28 23:18:45.120.
** TEST FAILED **
```

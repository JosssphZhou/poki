# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Physical iPhone 16 Pro - iOS 27.3

Raw local log SHA-256: `1c5e10a6351394a66abbf7483d2c7ca315f96527fb851442b70859ec6e03dcbf`

```text
Source revision: b437a895e9020973454416467ecd1c8fe70056e2
Test Suite 'Selected tests' started at 2026-11-28 12:53:47.080.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 12:53:47.081.
Test Suite 'RecentAppMentionUITests' started at 2026-11-28 12:53:47.081.
Test Case '-[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion]' started.
Test Case '-[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion]' passed (41.672 seconds).
Test Suite 'RecentAppMentionUITests' passed at 2026-11-28 12:54:28.762.
Test Suite 'PokiUITests.xctest' passed at 2026-11-28 12:54:28.762.
Test Suite 'Selected tests' passed at 2026-11-28 12:54:28.763.
** TEST SUCCEEDED **
```

## Controlled old write behavior - Simulator

Raw local log SHA-256: `ef6dace18916fa6ea864633fb3dbe24fe70aa5ff4a40f443934779849a5b6f83`

```text
Test Suite 'Selected tests' started at 2026-11-28 12:42:57.186.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 12:42:57.186.
Test Suite 'RecentAppMentionUITests' started at 2026-11-28 12:42:57.186.
Test Case '-[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion]' started.
native/ios-app/PokiUITests/RecentAppMentionUITests.swift:35: error: -[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion] : XCTAssertEqual failed: ("446cd66ea2a631a4a7a44377c541d0937e6b34d9bf1439234dc30da4a2cb633c") is not equal to ("95cb9b4f84ceff132cc7a875d8c192bf4997016a939ee64141c1fd628c0e8738") - A fresh non-fixture launch must retain both original recent-app histories
Test Case '-[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion]' failed (21.383 seconds).
Test Suite 'RecentAppMentionUITests' failed at 2026-11-28 12:43:18.571.
Test Suite 'PokiUITests.xctest' failed at 2026-11-28 12:43:18.571.
Test Suite 'Selected tests' failed at 2026-11-28 12:43:18.571.
** TEST FAILED **
```

## Isolated writes - Simulator

Raw local log SHA-256: `f8f39bfa5ea55cfb59e6579fc922ec617da224a9fc5b614c0cc2964f4e3dedef`

```text
Test Suite 'Selected tests' started at 2026-11-28 12:45:29.891.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 12:45:29.891.
Test Suite 'RecentAppMentionUITests' started at 2026-11-28 12:45:29.891.
Test Case '-[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion]' started.
Test Case '-[PokiUITests.RecentAppMentionUITests testTypingMentionWithDuplicateRecentsShowsOneNotesSuggestion]' passed (21.678 seconds).
Test Suite 'RecentAppMentionUITests' passed at 2026-11-28 12:45:51.571.
Test Suite 'PokiUITests.xctest' passed at 2026-11-28 12:45:51.572.
Test Suite 'Selected tests' passed at 2026-11-28 12:45:51.572.
** TEST SUCCEEDED **
```

# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Settings flow fixed Simulator run

Raw local log SHA-256: `e7a9b436efffeb853beae1d8a8be7c9769c6f52f49f1a57df538489ee236c0ff`

```text
Test Suite 'Selected tests' started at 2026-11-28 23:29:33.086.
Test Suite 'PokiTests.xctest' started at 2026-11-28 23:29:33.087.
Test Suite 'SensesSuggestionsTests' started at 2026-11-28 23:29:33.087.
Test Case '-[PokiTests.SensesSuggestionsTests testOnDeviceFollowUpPromptKeepsCapturedScreenText]' started.
Test Case '-[PokiTests.SensesSuggestionsTests testOnDeviceFollowUpPromptKeepsCapturedScreenText]' passed (0.003 seconds).
Test Case '-[PokiTests.SensesSuggestionsTests testOnlineFollowUpPromptKeepsTitlesAndOmitsCapturedScreenText]' started.
Test Case '-[PokiTests.SensesSuggestionsTests testOnlineFollowUpPromptKeepsTitlesAndOmitsCapturedScreenText]' passed (0.000 seconds).
Test Suite 'SensesSuggestionsTests' passed at 2026-11-28 23:29:33.092.
Executed 2 tests, with 0 failures (0 unexpected) in 0.004 (0.005) seconds
Test Suite 'PokiTests.xctest' passed at 2026-11-28 23:29:33.092.
Executed 2 tests, with 0 failures (0 unexpected) in 0.004 (0.006) seconds
Test Suite 'Selected tests' passed at 2026-11-28 23:29:33.092.
Executed 2 tests, with 0 failures (0 unexpected) in 0.004 (0.006) seconds
Test Suite 'Selected tests' started at 2026-11-28 23:29:35.165.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 23:29:35.166.
Test Suite 'SensesHomeClearUITests' started at 2026-11-28 23:29:35.166.
Test Case '-[PokiUITests.SensesHomeClearUITests testFreshHomeSuggestionSurvivesLateOldResult]' started.
Test Case '-[PokiUITests.SensesHomeClearUITests testFreshHomeSuggestionSurvivesLateOldResult]' passed (25.835 seconds).
Test Suite 'SensesHomeClearUITests' passed at 2026-11-28 23:30:01.002.
Test Suite 'PokiUITests.xctest' passed at 2026-11-28 23:30:01.003.
Test Suite 'Selected tests' passed at 2026-11-28 23:30:01.003.
** TEST SUCCEEDED **
```

## Stale-result guard removed failing baseline

Raw local log SHA-256: `0c3a7de98aa42a59e927e796bc3b9454beee5b81c8a9f68c445211c033b2f1c5`

```text
Test Suite 'Selected tests' started at 2026-11-28 23:31:47.020.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 23:31:47.021.
Test Suite 'SensesHomeClearUITests' started at 2026-11-28 23:31:47.021.
Test Case '-[PokiUITests.SensesHomeClearUITests testFreshHomeSuggestionSurvivesLateOldResult]' started.
native/ios-app/PokiUITests/SensesHomeClearUITests.swift:44: error: -[PokiUITests.SensesHomeClearUITests testFreshHomeSuggestionSurvivesLateOldResult] : XCTAssertTrue failed - The late old result must leave the fresh suggestion visible
native/ios-app/PokiUITests/SensesHomeClearUITests.swift:45: error: -[PokiUITests.SensesHomeClearUITests testFreshHomeSuggestionSurvivesLateOldResult] : XCTAssertFalse failed
Test Case '-[PokiUITests.SensesHomeClearUITests testFreshHomeSuggestionSurvivesLateOldResult]' failed (26.368 seconds).
Test Suite 'SensesHomeClearUITests' failed at 2026-11-28 23:32:13.391.
Test Suite 'PokiUITests.xctest' failed at 2026-11-28 23:32:13.391.
Test Suite 'Selected tests' failed at 2026-11-28 23:32:13.391.
** TEST FAILED **
```

## Test scope and isolation

The UI regression opens the conversations drawer, enters the normal Settings page, opens Screen History, taps Clear History and Everything, verifies the deletion disables the clear action, then closes Settings and returns Home. It never calls clearEverything or refresh from test controls. The only remaining overlay releases the held old model result.

The test uses a UUID-owned temporary HistoryStore folder and a separate UserDefaults suite for HomeShortcutStore and initial capture settings. It does not erase the ordinary history database or forget ordinary saved shortcuts. The fixture bypasses system authentication using a test HistoryLock boundary; this is Simulator flow evidence, not physical authentication acceptance. Learned-memory clearing is covered separately, so this fixture does not clear the owner's learned memories.

Home now refreshes suggestions when Settings closes, using the usual throttled refresh path. The stale-result guard was removed only for the controlled failing baseline and restored afterward.

## Screenshots or screen recording

Controlled baseline with stale-result guard removed (late old result replaces the fresh suggestion):

![Controlled failing baseline](../../images/senses-settings-late-result-before.png)

Fixed path (fresh suggestion remains after the same late result):

![Fixed Settings-to-Home flow](../../images/senses-settings-late-result-after.png)

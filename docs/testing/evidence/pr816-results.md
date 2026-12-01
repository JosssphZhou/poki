# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Existing physical-device run

Raw local log SHA-256: `413fa680f2e0da9bc8ae72914e9bc71b4f405229ba0190586799ca5b5ac8b308`

```text
Source revision: a0bba124b8e5b063b850fe23d83b96318c5b86b6
Test Suite 'Selected tests' started at 2026-11-28 12:57:33.042.
Test Suite 'PokiTests.xctest' started at 2026-11-28 12:57:33.043.
Test Suite 'PokiTests.xctest' passed at 2026-11-28 12:57:33.043.
Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
Test Suite 'Selected tests' passed at 2026-11-28 12:57:33.043.
Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
** TEST SUCCEEDED **
```

## Cutoff regression fixed Simulator run

Raw local log SHA-256: `b2e5d197ae1d62730895b6ec9de6e8539ea4daae0023d45e73a9449d59b5d680`

```text
Test Suite 'Selected tests' started at 2026-11-28 23:02:31.434.
Test Suite 'PokiTests.xctest' started at 2026-11-28 23:02:31.436.
Test Suite 'SensesMemoryCancellationTests' started at 2026-11-28 23:02:31.436.
Test Case '-[PokiTests.SensesMemoryCancellationTests testClearDuringHabitReadInvalidatesWholeRefreshAndAllowsFreshLearning]' started.
Test Case '-[PokiTests.SensesMemoryCancellationTests testClearDuringHabitReadInvalidatesWholeRefreshAndAllowsFreshLearning]' passed (0.062 seconds).
Test Case '-[PokiTests.SensesMemoryCancellationTests testClearDuringReadDoesNotAskModelOrRewriteClearedFile]' started.
Test Case '-[PokiTests.SensesMemoryCancellationTests testClearDuringReadDoesNotAskModelOrRewriteClearedFile]' passed (0.006 seconds).
Test Case '-[PokiTests.SensesMemoryCancellationTests testClearWhileModelAnswersDoesNotRestoreTopics]' started.
Test Case '-[PokiTests.SensesMemoryCancellationTests testClearWhileModelAnswersDoesNotRestoreTopics]' passed (0.002 seconds).
Test Case '-[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff]' started.
Test Case '-[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff]' passed (0.002 seconds).
Test Case '-[PokiTests.SensesMemoryCancellationTests testNewLearningHonorsForgetAllFloor]' started.
Test Case '-[PokiTests.SensesMemoryCancellationTests testNewLearningHonorsForgetAllFloor]' passed (0.136 seconds).
Test Case '-[PokiTests.SensesMemoryCancellationTests testUninterruptedLearningPersistsTopics]' started.
Test Case '-[PokiTests.SensesMemoryCancellationTests testUninterruptedLearningPersistsTopics]' passed (0.011 seconds).
Test Suite 'SensesMemoryCancellationTests' passed at 2026-11-28 23:02:31.657.
Executed 6 tests, with 0 failures (0 unexpected) in 0.218 (0.221) seconds
Test Suite 'PokiTests.xctest' passed at 2026-11-28 23:02:31.658.
Executed 6 tests, with 0 failures (0 unexpected) in 0.218 (0.222) seconds
Test Suite 'Selected tests' passed at 2026-11-28 23:02:31.658.
Executed 6 tests, with 0 failures (0 unexpected) in 0.218 (0.224) seconds
** TEST SUCCEEDED **
```

## Cutoff removed controlled failing baseline

Raw local log SHA-256: `ca536d93dafa7df8ed4bedae4809e05c527165abfa3a8ca72c06b9fc8c898e5c`

```text
Test Suite 'Selected tests' started at 2026-11-28 23:07:16.910.
Test Suite 'PokiTests.xctest' started at 2026-11-28 23:07:16.910.
Test Suite 'SensesMemoryCancellationTests' started at 2026-11-28 23:07:16.910.
Test Case '-[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff]' started.
native/ios-app/PokiTests/SensesMemoryCancellationTests.swift:29: error: -[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff] : XCTAssertGreaterThanOrEqual failed: ("2026-11-25 15:07:36 +0000") is less than ("2026-11-28 15:07:16 +0000")
native/ios-app/PokiTests/SensesMemoryCancellationTests.swift:31: error: -[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff] : XCTAssertFalse failed
native/ios-app/PokiTests/SensesMemoryCancellationTests.swift:33: error: -[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff] : XCTAssertEqual failed: ("["You grow tomatoes"]") is not equal to ("["You grow roses"]")
Test Case '-[PokiTests.SensesMemoryCancellationTests testFreshLearningFiltersOldAndNewSummariesByClearCutoff]' failed (0.268 seconds).
Test Suite 'SensesMemoryCancellationTests' failed at 2026-11-28 23:07:17.179.
Test Suite 'PokiTests.xctest' failed at 2026-11-28 23:07:17.179.
Test Suite 'Selected tests' failed at 2026-11-28 23:07:17.179.
** TEST FAILED **
```

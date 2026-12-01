# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Pre-fix completion behavior

Raw local log SHA-256: `15f052f96ef590e0abb47b3cb48e9325496c6f9fbd2e929d49943faaed4bc3b8`

```text
Test Suite 'Selected tests' started at 2026-11-29 23:12:04.822.
Test Suite 'PokiTests.xctest' started at 2026-11-29 23:12:04.822.
Test Suite 'BacktapeDownloadLifecycleTests' started at 2026-11-29 23:12:04.822.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testCurrentDownloadStillPublishesReady]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testCurrentDownloadStillPublishesReady]' passed (0.192 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testOldCancellationDoesNotClearReplacementDownload]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testOldCancellationDoesNotClearReplacementDownload]' failed (0.194 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess]' started.
native/ios-app/PokiTests/BacktapeDownloadLifecycleTests.swift:64: error: -[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess] : XCTAssertEqual failed: ("ready") is not equal to ("missing")
native/ios-app/PokiTests/BacktapeDownloadLifecycleTests.swift:65: error: -[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess] : XCTAssertEqual failed: ("1") is not equal to ("0")
native/ios-app/PokiTests/BacktapeDownloadLifecycleTests.swift:66: error: -[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess] : XCTAssertEqual failed: ("1") is not equal to ("0")
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess]' failed (0.044 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload]' started.
native/ios-app/PokiTests/BacktapeDownloadLifecycleTests.swift:100: error: -[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload] : XCTAssertEqual failed: ("ready") is not equal to ("missing")
native/ios-app/PokiTests/BacktapeDownloadLifecycleTests.swift:101: error: -[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload] : XCTAssertEqual failed: ("1") is not equal to ("0")
native/ios-app/PokiTests/BacktapeDownloadLifecycleTests.swift:102: error: -[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload] : XCTAssertEqual failed: ("1") is not equal to ("0")
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload]' failed (0.006 seconds).
Test Suite 'BacktapeDownloadLifecycleTests' failed at 2026-11-29 23:12:05.261.
Executed 4 tests, with 7 failures (0 unexpected) in 0.437 (0.439) seconds
Test Suite 'PokiTests.xctest' failed at 2026-11-29 23:12:05.262.
Executed 4 tests, with 7 failures (0 unexpected) in 0.437 (0.439) seconds
Test Suite 'Selected tests' failed at 2026-11-29 23:12:05.262.
Executed 4 tests, with 7 failures (0 unexpected) in 0.437 (0.440) seconds
** TEST FAILED **
```

## Fixed Simulator lifecycle tests

Raw local log SHA-256: `34457688d1aebb0295db937492cb1da00a554139a0c1dfa98384b7fdfea68fc0`

```text
Test Suite 'Selected tests' started at 2026-11-29 23:13:26.439.
Test Suite 'PokiTests.xctest' started at 2026-11-29 23:13:26.440.
Test Suite 'BacktapeDownloadLifecycleTests' started at 2026-11-29 23:13:26.440.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testCurrentCancellationStillAllowsResumingDownload]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testCurrentCancellationStillAllowsResumingDownload]' passed (0.190 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testCurrentDownloadStillPublishesReady]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testCurrentDownloadStillPublishesReady]' passed (0.006 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testOldCancellationDoesNotClearReplacementDownload]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testOldCancellationDoesNotClearReplacementDownload]' passed (0.035 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testRemovedDownloadCannotPublishReadyAfterReturningSuccess]' passed (0.010 seconds).
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload]' started.
Test Case '-[PokiTests.BacktapeDownloadLifecycleTests testSwitchAwayAndBackStillRejectsOldDownload]' passed (0.007 seconds).
Test Suite 'BacktapeDownloadLifecycleTests' passed at 2026-11-29 23:13:26.690.
Executed 5 tests, with 0 failures (0 unexpected) in 0.248 (0.250) seconds
Test Suite 'PokiTests.xctest' passed at 2026-11-29 23:13:26.690.
Executed 5 tests, with 0 failures (0 unexpected) in 0.248 (0.250) seconds
Test Suite 'Selected tests' passed at 2026-11-29 23:13:26.690.
Executed 5 tests, with 0 failures (0 unexpected) in 0.248 (0.251) seconds
** TEST SUCCEEDED **
```

The tests exercise BacktapeModel.download/remove/choice/cancel using a suspended download dependency, a UUID-owned preferences suite and a temporary model directory. No model weights, inference, real provider request or physical-device state is used.

With the pre-fix completion checks, removing a model then returning a successful old download republished Ready; an old cancellation overwrote a replacement's Downloading state; and switching away and back accepted an obsolete completion. Those four pre-fix tests had seven failing assertions. The fixed five-test selection also verifies ordinary success and cancel/resume.

Completion, progress-meter and post-download file commit checks are now scoped to the model epoch; cancellation is checked before starting and after the URLSession download. The lifecycle assertions validate completion ownership. The actual URLSession file-transfer path and MLX GPU inference were not exercised by the injected download fixture.

# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Missing cleanup real-file baseline

Raw local log SHA-256: `99fb3920a77d2fb1d50d470688ebec23a10faec29f54c9f30c73aa7f4a01c28a`

```text
Test Suite 'All tests' started at 2026-11-30 00:17:43.058.
Test Suite 'PokiTests.xctest' started at 2026-11-30 00:17:43.059.
Test Suite 'BacktapeDownloadFileTests' started at 2026-11-30 00:17:43.059.
Test Case '-[PokiTests.BacktapeDownloadFileTests testCancelledCompletedTransferIsRemovedAndExistingModelSurvives]' started.
Tests/PokiTests/BacktapeDownloadFileTests.swift:27: error: -[PokiTests.BacktapeDownloadFileTests testCancelledCompletedTransferIsRemovedAndExistingModelSurvives] : XCTAssertFalse failed
Test Case '-[PokiTests.BacktapeDownloadFileTests testCancelledCompletedTransferIsRemovedAndExistingModelSurvives]' failed (0.043 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testCurrentValidTransferMovesToModelFile]' started.
Test Case '-[PokiTests.BacktapeDownloadFileTests testCurrentValidTransferMovesToModelFile]' passed (0.001 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testFailedMoveRemovesTransferWithoutOverwritingModelFile]' started.
Tests/PokiTests/BacktapeDownloadFileTests.swift:57: error: -[PokiTests.BacktapeDownloadFileTests testFailedMoveRemovesTransferWithoutOverwritingModelFile] : XCTAssertFalse failed
Test Case '-[PokiTests.BacktapeDownloadFileTests testFailedMoveRemovesTransferWithoutOverwritingModelFile]' failed (0.001 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testInvalidTransferIsRemovedWithoutCreatingModelFile]' started.
Tests/PokiTests/BacktapeDownloadFileTests.swift:65: error: -[PokiTests.BacktapeDownloadFileTests testInvalidTransferIsRemovedWithoutCreatingModelFile] : XCTAssertFalse failed
Test Case '-[PokiTests.BacktapeDownloadFileTests testInvalidTransferIsRemovedWithoutCreatingModelFile]' failed (0.001 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testStaleCompletedTransferIsRemovedAndExistingModelSurvives]' started.
Tests/PokiTests/BacktapeDownloadFileTests.swift:39: error: -[PokiTests.BacktapeDownloadFileTests testStaleCompletedTransferIsRemovedAndExistingModelSurvives] : XCTAssertFalse failed
Test Case '-[PokiTests.BacktapeDownloadFileTests testStaleCompletedTransferIsRemovedAndExistingModelSurvives]' failed (0.001 seconds).
Test Suite 'BacktapeDownloadFileTests' failed at 2026-11-30 00:17:43.105.
Executed 5 tests, with 4 failures (0 unexpected) in 0.045 (0.046) seconds
Test Suite 'PokiTests.xctest' failed at 2026-11-30 00:17:43.105.
Executed 5 tests, with 4 failures (0 unexpected) in 0.045 (0.046) seconds
Test Suite 'All tests' failed at 2026-11-30 00:17:43.105.
Executed 5 tests, with 4 failures (0 unexpected) in 0.045 (0.047) seconds
```

## Fixed exact-source host regression

Raw local log SHA-256: `d959907c298642667216f314678ef3729b4c1701caea331784dcaf1c11467ea1`

```text
Test Suite 'All tests' started at 2026-11-30 00:19:35.647.
Test Suite 'PokiTests.xctest' started at 2026-11-30 00:19:35.648.
Test Suite 'BacktapeDownloadFileTests' started at 2026-11-30 00:19:35.648.
Test Case '-[PokiTests.BacktapeDownloadFileTests testCancelledCompletedTransferIsRemovedAndExistingModelSurvives]' started.
Test Case '-[PokiTests.BacktapeDownloadFileTests testCancelledCompletedTransferIsRemovedAndExistingModelSurvives]' passed (0.002 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testCurrentValidTransferMovesToModelFile]' started.
Test Case '-[PokiTests.BacktapeDownloadFileTests testCurrentValidTransferMovesToModelFile]' passed (0.001 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testFailedMoveRemovesTransferWithoutOverwritingModelFile]' started.
Test Case '-[PokiTests.BacktapeDownloadFileTests testFailedMoveRemovesTransferWithoutOverwritingModelFile]' passed (0.001 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testInvalidTransferIsRemovedWithoutCreatingModelFile]' started.
Test Case '-[PokiTests.BacktapeDownloadFileTests testInvalidTransferIsRemovedWithoutCreatingModelFile]' passed (0.000 seconds).
Test Case '-[PokiTests.BacktapeDownloadFileTests testStaleCompletedTransferIsRemovedAndExistingModelSurvives]' started.
Test Case '-[PokiTests.BacktapeDownloadFileTests testStaleCompletedTransferIsRemovedAndExistingModelSurvives]' passed (0.001 seconds).
Test Suite 'BacktapeDownloadFileTests' passed at 2026-11-30 00:19:35.652.
Executed 5 tests, with 0 failures (0 unexpected) in 0.005 (0.005) seconds
Test Suite 'PokiTests.xctest' passed at 2026-11-30 00:19:35.653.
Executed 5 tests, with 0 failures (0 unexpected) in 0.005 (0.005) seconds
Test Suite 'All tests' passed at 2026-11-30 00:19:35.653.
Executed 5 tests, with 0 failures (0 unexpected) in 0.005 (0.006) seconds
```

## Scope

The actual installDownload method was copied verbatim from BacktapeModel.swift into a minimal host Swift package, retaining its MainActor isolation; the committed BacktapeDownloadFileTests source was used unchanged. Tests use real files in unique temporary directories. The baseline fails four cleanup assertions. The fixed method passes all five cases: cancellation, stale generation, invalid byte count, failed move with an existing destination, and successful commit. Existing destination contents remain unchanged in the rejected/move-failed cases.

The production fetch path delegates immediately after URLSession returns to this method, which registers temporary-file cleanup before checking cancellation, generation or payload validity. The cleanup only targets the returned temporary URL; a successful move leaves the destination intact.

This follow-up is local macOS exact-source file-I/O evidence, not a new Simulator or physical-device run. The attempted Simulator test stopped before execution because its PiSwift package manifest was missing from the local dependency cache. The production/test files also passed Swift parsing. The previously recorded five Simulator lifecycle tests remain evidence for their earlier revision; they were not rerun here. No model weights were downloaded.

# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Old unconditional save - Simulator

Raw local log SHA-256: `1cb1f20e92f0249ee947e5af1667270f9df52e6f53314a26cc30df848d07c84d`

```text
Test Suite 'Selected tests' started at 2026-11-28 13:07:32.004.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 13:07:32.005.
Test Suite 'MemoryPageEditorUITests' started at 2026-11-28 13:07:32.005.
Test Case '-[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft]' started.
native/ios-app/PokiUITests/MemoryPageEditorUITests.swift:28: error: -[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft] : XCTAssertTrue failed
native/ios-app/PokiUITests/MemoryPageEditorUITests.swift:33: error: -[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft] : Failed to tap "OK" Button: No matches found for Descendants matching type Alert from input {(
Test Case '-[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft]' failed (25.854 seconds).
Test Suite 'MemoryPageEditorUITests' failed at 2026-11-28 13:07:57.862.
Test Suite 'PokiUITests.xctest' failed at 2026-11-28 13:07:57.862.
Test Suite 'Selected tests' failed at 2026-11-28 13:07:57.862.
** TEST FAILED **
```

## Fixed complete-draft comparison - Simulator

Raw local log SHA-256: `195aedf907d230aadbef484946b027386a87705df3f39c86c8dcf6040e96eca3`

```text
Test Suite 'Selected tests' started at 2026-11-28 13:05:05.516.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 13:05:05.516.
Test Suite 'MemoryPageEditorUITests' started at 2026-11-28 13:05:05.517.
Test Case '-[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft]' started.
Test Case '-[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft]' passed (19.814 seconds).
Test Suite 'MemoryPageEditorUITests' passed at 2026-11-28 13:05:25.332.
Test Suite 'PokiUITests.xctest' passed at 2026-11-28 13:05:25.332.
Test Suite 'Selected tests' passed at 2026-11-28 13:05:25.333.
** TEST SUCCEEDED **
```

## Physical iPhone 16 Pro - iOS 27.3

Raw local log SHA-256: `d7d4a07801cb3a7157e7022b463178d25a1ae39e372d19b339ff23ca75683b60`

```text
Source revision: c99f7947a89c78e8eb239babe32a8e52f0256d43
Test Suite 'Selected tests' started at 2026-11-28 13:16:01.356.
Test Suite 'PokiUITests.xctest' started at 2026-11-28 13:16:01.359.
Test Suite 'MemoryPageEditorUITests' started at 2026-11-28 13:16:01.359.
Test Case '-[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft]' started.
Test Case '-[PokiUITests.MemoryPageEditorUITests testConflictingSaveKeepsEditorDraft]' passed (29.546 seconds).
Test Suite 'MemoryPageEditorUITests' passed at 2026-11-28 13:16:30.914.
Test Suite 'PokiUITests.xctest' passed at 2026-11-28 13:16:30.914.
Test Suite 'Selected tests' passed at 2026-11-28 13:16:30.914.
** TEST SUCCEEDED **
```

## Latest upstream merge - PokiCore

Raw local log SHA-256: `79bc03ab7c67e539b60307c8310ffcc7cad5805ff5de54d8cbe8a701754bb9f7`

```text
Test Suite 'Selected tests' started at 2026-11-28 22:58:26.104.
Test Suite 'PokiCoreTests.xctest' started at 2026-11-28 22:58:26.105.
Test Suite 'MemoryPagesTests' started at 2026-11-28 22:58:26.105.
Test Case '-[PokiCoreTests.MemoryPagesTests testAnAgentCannotDropALockedLineOrWriteALockedPage]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testAnAgentCannotDropALockedLineOrWriteALockedPage]' passed (0.001 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testAnAgentWritesAWholePageAndKeepsTheLinesThatStillHold]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testAnAgentWritesAWholePageAndKeepsTheLinesThatStillHold]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testConflictingPageEditDoesNotPersistOrNotify]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testConflictingPageEditDoesNotPersistOrNotify]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testNewPageDraftCannotOverwritePageCreatedAfterOpening]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testNewPageDraftCannotOverwritePageCreatedAfterOpening]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testNotesFromBeforePagesBecomeTheLinesOfTheirAppsPages]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testNotesFromBeforePagesBecomeTheLinesOfTheirAppsPages]' passed (0.001 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testOwnerDraftDoesNotOverwriteConcurrentPageChanges]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testOwnerDraftDoesNotOverwriteConcurrentPageChanges]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testOwnerTextAndLockEditRecordsFinalPageAndCanBeUndone]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testOwnerTextAndLockEditRecordsFinalPageAndCanBeUndone]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testPageEditPersistsAndRejectedDraftLeavesDiskUnchanged]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testPageEditPersistsAndRejectedDraftLeavesDiskUnchanged]' passed (0.001 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testPageUndoStillWorksAfterReloadAndUnrelatedUpdates]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testPageUndoStillWorksAfterReloadAndUnrelatedUpdates]' passed (0.001 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testTextEditKeepsConcurrentPageLock]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testTextEditKeepsConcurrentPageLock]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testTheBriefShowsLinesUnderTheirPageAndNamesTheOtherPages]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testTheBriefShowsLinesUnderTheirPageAndNamesTheOtherPages]' passed (0.001 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testTheToolReadsAPageWithItsAppsSkillsAndWritesIt]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testTheToolReadsAPageWithItsAppsSkillsAndWritesIt]' passed (0.001 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testTwoEditorsCannotBothReplaceTheSameSnapshot]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testTwoEditorsCannotBothReplaceTheSameSnapshot]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoEmptiedPageDoesNotReplaceRecreatedPage]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoEmptiedPageDoesNotReplaceRecreatedPage]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoEmptyPageAndThenEarlierEditInOrder]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoEmptyPageAndThenEarlierEditInOrder]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPageAdditionDoesNotRemoveLaterMemories]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPageAdditionDoesNotRemoveLaterMemories]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPageEditDoesNotReplaceANewerWrite]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPageEditDoesNotReplaceANewerWrite]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPageWriteKeepsLaterLock]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPageWriteKeepsLaterLock]' passed (0.000 seconds).
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPutsAWrittenPageBack]' started.
Test Case '-[PokiCoreTests.MemoryPagesTests testUndoPutsAWrittenPageBack]' passed (0.001 seconds).
Test Suite 'MemoryPagesTests' passed at 2026-11-28 22:58:26.116.
Executed 19 tests, with 0 failures (0 unexpected) in 0.009 (0.010) seconds
Test Suite 'PokiCoreTests.xctest' passed at 2026-11-28 22:58:26.116.
Executed 19 tests, with 0 failures (0 unexpected) in 0.009 (0.010) seconds
Test Suite 'Selected tests' passed at 2026-11-28 22:58:26.116.
Executed 19 tests, with 0 failures (0 unexpected) in 0.009 (0.011) seconds
```

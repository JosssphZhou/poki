import XCTest
@testable import PokiCore

final class GateCancellationTests: XCTestCase {
    func testAlreadyCancelledCallerDoesNotAcquireAnIdleGate() async {
        let gate = Gate()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await gate.enter(waiting: 1)
        }
        let entered = await caller.value
        XCTAssertFalse(entered, "Cancellation must apply to the idle fast path as well as queued waiters")
        if entered { gate.leave() }
        XCTAssertTrue(gate.tryEnter(), "The rejected caller must leave the gate available")
        gate.leave()
    }

    func testAlreadyCancelledCallerDoesNotTakeTheCurrentHoldersGate() async {
        let gate = Gate()
        XCTAssertTrue(gate.tryEnter())
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await gate.enter(waiting: 1)
        }
        let entered = await caller.value
        XCTAssertFalse(entered)
        XCTAssertFalse(gate.tryEnter(), "Rejecting a waiter must preserve the current holder")
        gate.leave()
        XCTAssertTrue(gate.tryEnter())
        gate.leave()
    }
    func testCancelledSplitViewOwnerCanFinishAndReleaseThePaneForAnotherTask() async {
        let (core, wda, _) = makeCore(FakeWDA(dynamicSize: true, paneSelection: true))
        wda.set("POST /poki/pane") { _ in
            (200, ["value": ["identity": "left/duo", "bundleId": "com.apple.Preferences", "otherBundleId": "nz.zheha.poki", "x": 0, "y": 0]])
        }
        let reserved = await core.prepareWorkspace(session: "first")
        XCTAssertTrue(reserved)
        let read = await core.call("look", ["pane": "left"], session: "first", local: true)
        XCTAssertFalse(read.isError, read.text)
        let cleanup = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await core.finishTask(localSession: "first")
        }
        await cleanup.value
        let next = await core.prepareWorkspace(session: "second")
        XCTAssertTrue(next, "Cancelled teardown must release selected pane and workspace owner")
    }

    func testCancelledDeclinedAuthorizationDiscardsWorkspace() async {
        let (core, _, _) = makeCore(FakeWDA(dynamicSize: true, paneSelection: true))
        let reserved = await core.prepareWorkspace(session: "declined")
        XCTAssertTrue(reserved)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await core.discardWorkspace(session: "declined")
        }.value
        XCTAssertFalse(core.computer.ownsTask(session: "declined"))
        let next = await core.prepareWorkspace(session: "next")
        XCTAssertTrue(next)
    }
}

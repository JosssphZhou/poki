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
}

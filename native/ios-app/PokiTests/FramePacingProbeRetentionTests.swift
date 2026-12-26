import XCTest
@testable import Poki

@MainActor
final class FramePacingProbeRetentionTests: XCTestCase {
    func testSlowInitialWriteCannotOverwriteNewerPhase() async {
        let started = expectation(description: "Startup snapshot saved")
        let phase = expectation(description: "Phase snapshot saved")
        let probe = FramePacingProbe(writeSnapshot: { snapshot in
            if snapshot.contains("phase=scroll") {
                phase.fulfill()
            } else {
                Thread.sleep(forTimeInterval: 0.1)
                started.fulfill()
            }
        })
        probe.start(notificationCenter: NotificationCenter())
        probe.markPhase("scroll")
        probe.stop()

        await fulfillment(of: [started, phase], timeout: 3, enforceOrder: true)
    }

    func testProbeKeepsOnlyTheRecentLogWindow() {
        let probe = FramePacingProbe()
        probe.start(notificationCenter: NotificationCenter())
        defer { probe.stop() }

        for index in 0..<240 {
            probe.note("synthetic diagnostic \(index)")
        }

        XCTAssertEqual(probe.lines.count, 120)
        XCTAssertEqual(probe.lines.first, "synthetic diagnostic 120")
        XCTAssertEqual(probe.lines.last, "synthetic diagnostic 239")
    }
}

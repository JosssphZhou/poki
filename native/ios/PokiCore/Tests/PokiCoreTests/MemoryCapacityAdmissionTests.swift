import XCTest
@testable import PokiCore

final class MemoryCapacityAdmissionTests: XCTestCase {
    private func skill(_ name: String, locked: Bool = false) -> Skill {
        Skill(name: name, description: name, app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
              savedBy: SkillStore.owner, created: Date(), updated: Date(), locked: locked ? true : nil)
    }

    func testSaveReportsRejectionWhenLockedSkillsLeaveNoRoom() throws {
        let store = SkillStore(url: nil)
        for i in 0..<SkillStore.maxSkills { XCTAssertTrue(store.save(skill("Locked \(i)", locked: true))) }
        let history = store.changes
        XCTAssertFalse(store.save(skill("Rejected")))
        XCTAssertNil(store.skill(named: "Rejected"))
        XCTAssertEqual(store.changes, history)
        XCTAssertTrue(store.save(skill("Owner locked addition", locked: true)))
        XCTAssertNotNil(store.skill(named: "Owner locked addition"))
    }

    func testRememberReportsRejectionWithoutRecordingAnUnsavedNote() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        for i in 0..<SkillStore.maxNotes { store.remember("Locked \(i)", by: "Poki", locked: true) }
        let before = try Data(contentsOf: url)
        XCTAssertNil(store.remember("Rejected", by: "Poki"))
        XCTAssertNil(store.note("Rejected"))
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertNotNil(store.remember("Owner locked addition", by: SkillStore.owner, locked: true))
        XCTAssertNotNil(SkillStore(url: url).note("Owner locked addition"))
    }
}

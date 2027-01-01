import XCTest
@testable import PokiCore

final class EditedSkillUndoConflictTests: XCTestCase {
    private func skill(_ description: String) -> Skill {
        Skill(name: "Trip", description: description, app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
              savedBy: SkillStore.owner, created: Date(), updated: Date())
    }

    func testEarlierSaveCannotOverwriteLaterEditAfterReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        XCTAssertTrue(store.save(skill("Original")))
        XCTAssertTrue(store.save(skill("First edit")))
        let earlier = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.update("Trip", by: SkillStore.owner) { $0.description = "Latest" })
        let latest = try XCTUnwrap(store.changes.first)
        let reopened = SkillStore(url: url)
        XCTAssertFalse(reopened.undo(earlier.id))
        XCTAssertEqual(reopened.skill(named: "Trip")?.description, "Latest")
        XCTAssertTrue(reopened.undo(latest.id))
        XCTAssertTrue(reopened.undo(earlier.id))
        XCTAssertEqual(SkillStore(url: url).skill(named: "Trip")?.description, "Original")
    }

    func testRenameAndUpdateCannotReplaceAReusedName() throws {
        let store = SkillStore(url: nil)
        XCTAssertTrue(store.save(skill("Original")))
        XCTAssertTrue(store.rename("Trip", to: "Travel", by: SkillStore.owner))
        let rename = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.update("Travel", by: SkillStore.owner) { $0.description = "Edited" })
        let edit = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.forget("Travel"))
        var replacement = skill("Replacement")
        replacement.name = "Travel"
        XCTAssertTrue(store.save(replacement))
        XCTAssertFalse(store.undo(edit.id))
        XCTAssertFalse(store.undo(rename.id))
        XCTAssertEqual(store.skill(named: "Travel")?.description, "Replacement")
    }

    func testToolEditCanBeUndoneAfterReplayAndOwnerLock() async throws {
        let store = SkillStore(url: nil)
        XCTAssertTrue(store.save(skill("Original")))
        let (core, _, _) = makeCore(FakeWDA()) { $0.memory = store }
        let result = await core.call("skills", ["action": "edit", "name": "Trip", "description": "Edited"])
        XCTAssertFalse(result.isError, result.text)
        let edit = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.update("Trip") { $0.runs += 1 })
        store.setLocked("Trip", true)
        XCTAssertTrue(store.undo(edit.id))
        XCTAssertEqual(store.skill(named: "Trip")?.description, "Original")
        XCTAssertTrue(store.skill(named: "Trip")?.isLocked == true)
    }
}

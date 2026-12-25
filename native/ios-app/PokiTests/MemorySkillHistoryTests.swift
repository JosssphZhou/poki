import PokiCore
import XCTest
@testable import Poki

@MainActor
final class MemorySkillHistoryTests: XCTestCase {
    func testSkillNamedAfterANoteIDHasAnIndependentLock() throws {
        let store = RoutineStore(url: nil)
        let note = try XCTUnwrap(store.remember("Private note", by: RoutineStore.owner, locked: true))
        let now = Date()
        let skill = Skill(name: note.id, description: "Separate skill", app: nil, steps: [],
                          params: [:], expect: [], read: [], runs: 0, ok: 0, failuresInARow: 0,
                          lastStop: nil, lastMs: nil, savedBy: RoutineStore.owner,
                          created: now, updated: now, locked: true)
        XCTAssertTrue(store.save(skill))
        let library = MemoryLibrary(store: store)
        let id = try XCTUnwrap(library.items.first { $0.kind == .skill }?.id)
        library.setLocked(id, false)
        XCTAssertTrue(try XCTUnwrap(store.note(note.id)).isLocked)
        XCTAssertFalse(try XCTUnwrap(store.skill(named: note.id)).isLocked)
        library.setLocked(id, true)
        library.edit(id, text: note.id, app: nil, locked: false)
        XCTAssertTrue(try XCTUnwrap(store.note(note.id)).isLocked)
        XCTAssertFalse(try XCTUnwrap(store.skill(named: note.id)).isLocked)

        library.setLocked(id, true)
        XCTAssertTrue(store.forgetNote(note.id, by: RoutineStore.owner))
        // A stale note row can still be tapped before the queued reload.
        library.setLocked(note.id, false)
        XCTAssertTrue(try XCTUnwrap(store.skill(named: note.id)).isLocked)
    }

    func testConflictingRenameDoesNotUnlockTheOtherSkill() throws {
        let store = RoutineStore(url: nil)
        let now = Date()
        for name in ["First", "Taken"] {
            let skill = Skill(name: name, description: name, app: nil, steps: [],
                              params: [:], expect: [], read: [], runs: 0, ok: 0, failuresInARow: 0,
                              lastStop: nil, lastMs: nil, savedBy: RoutineStore.owner,
                              created: now, updated: now, locked: true)
            XCTAssertTrue(store.save(skill))
        }
        let library = MemoryLibrary(store: store)
        let id = try XCTUnwrap(library.items.first { $0.text == "First" }?.id)
        let before = store.skills
        library.edit(id, text: "TAKEN", app: nil, locked: false)
        XCTAssertEqual(store.skills, before)

        library.edit(id, text: "Available", app: nil, locked: false)
        XCTAssertFalse(try XCTUnwrap(store.skill(named: "Available")).isLocked)
        XCTAssertTrue(try XCTUnwrap(store.skill(named: "Taken")).isLocked)
    }

    func testRepairedAndRenamedSkillIsVisibleAndUndoneInOneStep() async throws {
        let store = RoutineStore(url: nil)
        let now = Date()
        let original = Skill(name: "Old skill", description: "Original description", app: nil,
                             steps: [SkillStep(action: ["button": "home"])], params: [:], expect: [], read: [],
                             runs: 3, ok: 1, failuresInARow: 2,
                             lastStop: SkillStop(step: 1, why: "Old failure", at: now), lastMs: 42,
                             savedBy: "Poki", created: now, updated: now)
        XCTAssertTrue(store.save(original))
        let library = MemoryLibrary(store: store)
        XCTAssertTrue(library.items.isEmpty)
        XCTAssertTrue(library.changes.isEmpty)

        var config = CoreConfig()
        config.memory = store
        let core = PokiCore(config: config, host: AppCoreHost())
        let arguments: JSON = ["action": "edit", "name": "Old skill",
                               "rename": "Repaired skill", "description": "Repaired description",
                               "steps": "[{\"action\":{\"button\":\"lock\"}}]"]
        let result = await core.callTool("skills", arguments: String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self))
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("edited"), result.text)
        library.reload()
        XCTAssertEqual(library.items.map(\.text), ["Repaired skill"])
        XCTAssertEqual(store.changes.count, 2)
        let record = try XCTUnwrap(store.changes.first)
        XCTAssertEqual(record.routine, original)
        let change = try XCTUnwrap(library.changes.first { $0.id == record.id })
        XCTAssertEqual(change.action, .edited)
        XCTAssertEqual(change.item.text, "Repaired skill")
        XCTAssertFalse(change.item.stale)
        library.undo(change)
        XCTAssertNil(store.skill(named: "Repaired skill"))
        var restored = original
        restored.locked = true
        XCTAssertEqual(store.skill(named: "Old skill"), restored)
        XCTAssertTrue(store.changes.first?.undone == true)
        XCTAssertTrue(library.items.isEmpty)
    }

    func testStaleCurrentAndForgottenSkillsStayHidden() {
        let store = RoutineStore(url: nil)
        let now = Date()
        let skill = Skill(name: "Hidden skill", description: "Original", app: nil, steps: [],
                          params: [:], expect: [], read: [], runs: 0, ok: 0, failuresInARow: 0,
                          lastStop: nil, lastMs: nil, savedBy: "Poki", created: now, updated: now)
        XCTAssertTrue(store.save(skill))
        let library = MemoryLibrary(store: store)
        XCTAssertFalse(library.changes.isEmpty)
        XCTAssertTrue(store.update("Hidden skill", by: "Poki") { $0.description = "Edited" })
        // Run bookkeeping can make the current skill stale even though its edit snapshot was usable.
        XCTAssertTrue(store.update("Hidden skill") { $0.failuresInARow = 2 })
        library.reload()
        XCTAssertTrue(library.items.isEmpty)
        XCTAssertTrue(library.changes.isEmpty)
        XCTAssertTrue(store.forget("Hidden skill", by: "Poki"))
        library.reload()
        XCTAssertFalse(library.changes.contains { $0.action == .forgot })
    }
}

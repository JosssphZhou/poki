import XCTest
@testable import PokiCore

final class LockedPageNoteTests: XCTestCase {
    func testAgentsCannotAddOrForgetLinesInLockedPages() throws {
        for app: String? in [nil, "com.example.app"] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("memory.json")
            let store = SkillStore(url: url)
            let note = try XCTUnwrap(store.remember("Existing fact", by: "Poki", app: app))
            store.setPageLocked(app, true)
            let reopened = SkillStore(url: url)
            for agent in ["Poki", "Dream"] {
                XCTAssertNil(reopened.remember("Rejected fact", by: agent, app: app?.uppercased()))
                XCTAssertFalse(reopened.forgetNote(note.id, by: agent))
            }
            XCTAssertEqual(reopened.page(app)?.text, "Existing fact")
            XCTAssertTrue(reopened.page(app)?.isLocked ?? false)
            XCTAssertNotNil(reopened.remember("Elsewhere", by: "Poki", app: "com.other.app"))
        }
    }

    func testAgentImportRespectsPageLocksButStillImportsOtherAreas() throws {
        let store = SkillStore(url: nil)
        store.writePage(app: "com.example.app", text: "Existing fact", by: "Poki")
        store.setPageLocked("com.example.app", true)
        let backup = """
        {"schema":"poki.agent-backup/2","skills":[],"runs":[],"notes":[
        {"id":"one","text":"Rejected import","by":"Poki","at":"2026-11-01T10:00:00Z","app":"COM.EXAMPLE.APP"},
        {"id":"two","text":"Allowed import","by":"Poki","at":"2026-11-01T10:00:00Z","app":"com.other.app"}]}
        """
        try store.importData(Data(backup.utf8), by: "Poki")
        XCTAssertEqual(store.page("com.example.app")?.text, "Existing fact")
        XCTAssertEqual(store.page("com.other.app")?.text, "Allowed import")
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        XCTAssertTrue(store.page("com.example.app")?.text.contains("Rejected import") ?? false)
    }

    func testTrimmingOtherAreasPreservesLinesOfLockedPages() throws {
        for importing in [false, true] {
            let store = SkillStore(url: nil)
            let note = try XCTUnwrap(store.remember("Protected fact", by: "Poki", app: "com.example.app"))
            store.setPageLocked("com.example.app", true)
            let incoming = importing ? SkillStore(url: nil) : store
            for index in 0..<SkillStore.maxNotes {
                incoming.remember("Other fact \(index)", by: "Poki", app: "com.other.app")
            }
            if importing { try store.importData(incoming.exportData(), by: "Poki") }
            XCTAssertNotNil(store.note(note.id))
            XCTAssertEqual(store.page("com.example.app")?.text, "Protected fact")
            XCTAssertEqual(store.notes.count, SkillStore.maxNotes)
        }
    }

    func testOwnerCanStillChangeLinesInALockedPage() throws {
        let store = SkillStore(url: nil)
        let note = try XCTUnwrap(store.remember("Existing fact", by: "Poki"))
        store.setPageLocked(nil, true)
        XCTAssertNotNil(store.remember("Owner fact", by: SkillStore.owner))
        XCTAssertTrue(store.forgetNote(note.id, by: SkillStore.owner))
        XCTAssertEqual(store.page(nil)?.text, "Owner fact")
        XCTAssertTrue(store.page(nil)?.isLocked ?? false)
    }
}

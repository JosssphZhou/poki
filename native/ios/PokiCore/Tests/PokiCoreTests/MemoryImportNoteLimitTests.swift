import XCTest
@testable import PokiCore

final class MemoryImportNoteLimitTests: XCTestCase {
    func testImportNormalizesStoredLinesBeforeDeduplicationAndReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        let text = String(repeating: "a", count: SkillStore.maxNoteLength)
        let backup = """
        {"schema":"poki.agent-backup/2","skills":[],"runs":[],"notes":[
        {"id":"one","text":"  \(text)first  ","by":"Poki","at":"2026-11-01T10:00:00Z"},
        {"id":"two","text":"\(text.uppercased())second","by":"Poki","at":"2026-11-01T10:00:00Z"},
        {"id":"blank","text":"   ","by":"Poki","at":"2026-11-01T10:00:00Z"}]}
        """
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.notes.map(\.text), [text])
        XCTAssertEqual(reopened.notes.map(\.id), ["one"])
    }

    func testNormalizedImportMatchesAnExistingShortNote() throws {
        let store = SkillStore(url: nil)
        let original = try XCTUnwrap(store.remember("Existing fact", by: "Poki"))
        let backup = """
        {"schema":"poki.agent-backup/2","skills":[],"runs":[],"notes":[
        {"id":"new","text":"  Existing fact  ","by":"Poki","at":"2026-11-01T10:00:00Z"}]}
        """
        try store.importData(Data(backup.utf8), by: "Poki")
        XCTAssertEqual(store.notes.map(\.id), [original.id])
    }
}

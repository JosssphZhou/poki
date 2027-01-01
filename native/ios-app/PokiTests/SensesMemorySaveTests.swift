import PokiCore
import XCTest
@testable import Poki

@MainActor
final class SensesMemorySaveTests: XCTestCase {
    private struct Seed: Encodable {
        let topics: [SensesTopic]
        let forgotten: [String: Date] = [:]
    }

    func testFailedSaveKeepsProvisionalMemoryAndRetrySavesIntoLockedAboutYou() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let history = directory.appendingPathComponent("senses.json")
        let topic = SensesTopic(id: "selected-topic", text: "Owner selected fact", evidence: "Synthetic", learnedAt: Date())
        try JSONEncoder().encode(Seed(topics: [topic])).write(to: history)
        let url = directory.appendingPathComponent("memory.json")
        let store = RoutineStore(url: url)
        store.remember("Existing fact", by: "Poki")
        store.setPageLocked(nil, true)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let senses = SensesMemories(file: history, memoryStore: store)
        let selected = try XCTUnwrap(senses.memories.first)
        XCTAssertFalse(senses.saveAsNote(selected))
        XCTAssertEqual(senses.memories.map(\.id), [selected.id])
        XCTAssertEqual(SensesMemories(file: history, memoryStore: store).memories.map(\.id), [selected.id])
        XCTAssertNil(store.note(selected.text))

        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(senses.saveAsNote(selected))
        XCTAssertTrue(senses.memories.isEmpty)
        XCTAssertTrue(SensesMemories(file: history, memoryStore: store).memories.isEmpty)
        let note = try XCTUnwrap(RoutineStore(url: url).note(selected.text))
        XCTAssertEqual(note.by, RoutineStore.owner)
        XCTAssertTrue(note.isLocked)
        XCTAssertNil(store.remember("Automatic fact", by: "Poki"))
        XCTAssertTrue(store.page(nil)?.isLocked ?? false)
    }
}

import XCTest
@testable import PokiCore

final class OwnerNoteSaveTests: XCTestCase {
    func testExplicitOwnerSaveWorksInLockedAboutYouWithoutAllowingAgents() throws {
        let store = SkillStore(url: nil)
        store.remember("Existing", by: "Poki")
        store.setPageLocked(nil, true)
        XCTAssertNil(store.remember("Automatic", by: "Screen History"))
        let note = try XCTUnwrap(store.rememberOwnerNote("Chosen by owner"))
        XCTAssertEqual(note.by, SkillStore.owner)
        XCTAssertTrue(note.isLocked)
        XCTAssertTrue(store.page(nil)?.isLocked ?? false)
        XCTAssertNil(store.remember("Automatic", by: "Poki"))
    }

    func testFailedOwnerSaveDoesNotPublishAndCanBeRetried() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = SkillStore(url: url)
        XCTAssertNil(store.rememberOwnerNote("Chosen by owner"))
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertTrue(store.changes.isEmpty)
        try FileManager.default.removeItem(at: url)
        XCTAssertNotNil(store.rememberOwnerNote("Chosen by owner"))
        XCTAssertEqual(SkillStore(url: url).notes.first?.text, "Chosen by owner")
        XCTAssertNil(store.rememberOwnerNote("   "))
    }
}

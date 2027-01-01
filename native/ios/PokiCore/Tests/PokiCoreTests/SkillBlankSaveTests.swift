import XCTest
@testable import PokiCore

final class SkillBlankSaveTests: XCTestCase {
    private func skill(_ name: String) -> Skill {
        Skill(name: name, description: "Original", app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil, savedBy: "Poki", created: Date(), updated: Date())
    }
    func testDirectSaveRejectsBlankNamesWithoutLogging() {
        let store = SkillStore(url: nil)
        for name in ["", "  ", "\n\t"] {
            XCTAssertFalse(store.save(skill(name)))
        }
        XCTAssertTrue(store.skills.isEmpty)
        XCTAssertTrue(store.changes.isEmpty)
        XCTAssertTrue(store.save(skill("Valid")))
    }

    func testImportSkipsBlankNamesWithoutChangingValidNames() throws {
        let backup = MemoryFile(skills: ["", "  ", "\n\t", " Valid skill "].map(skill))
        let data = try SkillStore.encoder.encode(backup)
        for author in [SkillStore.owner, "import", "Poki"] {
            let store = SkillStore(url: nil)
            let report = try store.importData(data, by: author)
            XCTAssertEqual(store.skills.map(\.name), [" Valid skill "])
            XCTAssertTrue(report.hasPrefix("imported: 1 skills added,"), report)
        }
    }
}

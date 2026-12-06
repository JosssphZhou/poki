import Foundation
import XCTest
@testable import Poki

/// Use a disposable database, never the owner's shared Screen History store.
final class HistoryStoreTests: XCTestCase {
    private var folder: URL!
    private var store: HistoryStore!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = HistoryStore(folder: folder)
    }

    override func tearDown() async throws {
        store.close()
        // Wait for the serial queue to close the database without opening it again.
        _ = await store.summaryGeneration()
        store = nil
        try FileManager.default.removeItem(at: folder)
    }

    func testSummaryWithoutReadsCanStillBeCleared() async {
        let start = Date()
        store.add(at: start, app: "com.example.fixture", title: "Fixture", text: "Synthetic read")
        let generation = await store.summaryGeneration()
        let kept = await store.keep(BacktapeNote(title: "Fixture", body: "Synthetic summary"), start: start, generation: generation)
        XCTAssertTrue(kept)
        store.tidy(processes: ["com.example.fixture"], web: [], browser: "")
        let size = await store.size()
        XCTAssertEqual(size.entries, 0)
        XCTAssertTrue(size.hasContent, "Clear History must remain available for a retained summary")
        await store.deleteEverything()
        let cleared = await store.size()
        XCTAssertFalse(cleared.hasContent)
        let summary = await store.note(start: start)
        XCTAssertNil(summary)
    }

    func testObservingRecordWithoutReadsCanStillBeCleared() async {
        store.note("fixture", "Synthetic record")
        let size = await store.size()
        XCTAssertEqual(size.entries, 0)
        XCTAssertTrue(size.hasContent, "Clear History also removes the observing record")
        await store.deleteEverything()
        let cleared = await store.size()
        XCTAssertFalse(cleared.hasContent)
        let records = await store.records()
        XCTAssertTrue(records.isEmpty)
    }

    func testEmptyStoreAndReadCount() async {
        let empty = await store.size()
        XCTAssertEqual(empty.entries, 0)
        XCTAssertFalse(empty.hasContent)
        store.add(at: Date(), app: "com.example.fixture", title: "Fixture", text: "Synthetic read")
        let size = await store.size()
        XCTAssertEqual(size.entries, 1)
        XCTAssertTrue(size.hasContent)
    }
}

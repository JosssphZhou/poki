import Foundation
import XCTest
@testable import Poki

final class HistoryTextRoundTripTests: XCTestCase {
    func testEmbeddedZeroAndUnicodeSurviveFullHistoryAndSummaryRoundTrips() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HistoryStore(folder: folder)
        defer { store.close(); try? FileManager.default.removeItem(at: folder) }
        let at = Date()
        let title = "Title café\u{0}後半"
        let text = "First text\u{0}remaining 中文"
        store.add(at: at, app: "com.example.fixture", title: title, text: text)
        store.note("state\u{0}suffix", "Before\u{0}after", at: at)
        let generation = await store.summaryGeneration()
        let kept = await store.keep(BacktapeNote(title: title, body: text), start: at, generation: generation)
        XCTAssertTrue(kept)
        let entries = await store.entries(from: at.addingTimeInterval(-1), to: at.addingTimeInterval(1))
        XCTAssertEqual(entries.first?.title, title)
        XCTAssertEqual(entries.first?.text, text)
        let recent = await store.recent()
        XCTAssertEqual(recent.first?.text, text)
        let note = await store.note(start: at)
        XCTAssertEqual(note?.title, title)
        XCTAssertEqual(note?.body, text)
        let records = await store.records()
        XCTAssertEqual(records.first?.kind, "state\u{0}suffix")
        XCTAssertEqual(records.first?.detail, "Before\u{0}after")
        store.close()
        _ = await store.summaryGeneration()
    }

    func testRecentPreservesZeroAndLimitsPreviewTo240UnicodeScalars() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = HistoryStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let at = Date()
        let prefix = "\u{0}" + String(repeating: "🌱", count: 237) + "e\u{301}"
        store.add(at: at, app: "com.example.fixture", title: "Preview", text: prefix + "後半🌱", localSample: true)
        let recent = await store.recent(limit: 1)
        XCTAssertEqual(recent.first?.text, prefix)
        XCTAssertEqual(recent.first?.localSample, true)
        let entries = await store.entries(from: at.addingTimeInterval(-1), to: at.addingTimeInterval(1))
        XCTAssertEqual(entries.first?.text, prefix + "後半🌱")
        store.close()
        _ = await store.summaryGeneration()
    }
}

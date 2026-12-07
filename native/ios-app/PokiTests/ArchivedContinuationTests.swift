import XCTest
@testable import Poki

final class ArchivedContinuationTests: XCTestCase {
    private func task(_ id: String, archived: Bool = false) -> SavedSession {
        var session = SavedSession(id: id, kind: .poki, title: "Task " + id,
            started: .distantPast, updated: .now, live: false, outcome: .interrupted,
            entries: [ChatEntry(.you("Task " + id, delivered: true))], calls: [])
        session.archived = archived ? .now : nil
        return session
    }

    func testGenericContinuationFromArchivedSelectionNeverSelectsAnotherTask() {
        let sessions = [task("A", archived: true), task("B")]
        for text in ["continue", "继续", "resume", "繼續", " Continue! "] {
            guard case .clarify(let candidates) = ChatContinuation.resolve(text, current: "A", choices: nil, sessions: sessions) else {
                XCTFail("An archived selection must not silently resume B: " + text)
                continue
            }
            XCTAssertTrue(candidates.isEmpty, "Do not offer unrelated tasks for the selected archive")
        }
    }

    func testNewConversationAndExplicitSelectionKeepTheirExistingRouting() {
        let sessions = [task("A", archived: true), task("B")]
        for (text, current, choices) in [("continue", "new", nil as [String]?),
                                         ("continue", "B", nil), ("1", "A", ["B"]),
                                         ("resume Task B", "A", nil)] {
            guard case .resume(let selected) = ChatContinuation.resolve(text, current: current, choices: choices, sessions: sessions) else {
                return XCTFail("Expected explicit or new-conversation routing to B")
            }
            XCTAssertEqual(selected.id, "B")
        }
        guard case .newTask = ChatContinuation.resolve("hello", current: "A", choices: nil, sessions: sessions) else {
            return XCTFail("Ordinary messages remain new tasks")
        }
        guard case .resume(let selected) = ChatContinuation.resolve("continue", current: "A", choices: nil,
                                                                    sessions: [task("A"), task("B")]) else {
            return XCTFail("Explicitly unarchived A remains resumable")
        }
        XCTAssertEqual(selected.id, "A")
    }
}

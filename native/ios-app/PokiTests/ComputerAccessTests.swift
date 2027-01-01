import Foundation
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class ComputerAccessTests: XCTestCase {
    func testReconnectPreservesDecisionWhenAnotherComputerFillsTheList() async throws {
        let suite = "ComputerAccessTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = (0..<50).reversed().map { index in
            let seen = Date(timeIntervalSince1970: Double(index))
            return ComputerAccess.Known(computer: ClientComputer(id: "id-\(index)", name: "Mac"),
                                        allowed: index == 0, firstSeen: seen, lastSeen: seen)
        }
        defaults.set(try JSONEncoder().encode(initial), forKey: "computers.list")
        let access = ComputerAccess(defaults: defaults)
        access.seen(ClientComputer(id: "id-0", name: "Renamed"))
        access.seen(ClientComputer(id: "new", name: "New"))

        let restored = ComputerAccess(defaults: defaults)
        XCTAssertEqual(restored.computers.count, 50)
        XCTAssertEqual(restored.waiting.map(\.id), ["new"])
        XCTAssertFalse(restored.computers.contains { $0.id == "id-1" })
        let answers = try XCTUnwrap(defaults.dictionary(forKey: "computers.access") as? [String: Bool])
        XCTAssertEqual(answers["id-0"], true)
        XCTAssertEqual(answers["id-2"], false)
        XCTAssertNil(answers["id-1"])
        XCTAssertNil(answers["new"])
        let refreshed = try XCTUnwrap(restored.computers.first { $0.id == "id-0" })
        XCTAssertEqual(refreshed.computer.name, "Renamed")
        XCTAssertEqual(refreshed.firstSeen, Date(timeIntervalSince1970: 0))
    }

    func testEqualTimestampsKeepNewRequestAndEvictLastRow() async throws {
        let suite = "ComputerAccessTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = (0..<50).map { index in
            ComputerAccess.Known(computer: ClientComputer(id: "id-\(index)", name: "Mac"),
                                 allowed: false, firstSeen: .distantFuture, lastSeen: .distantFuture)
        }
        defaults.set(try JSONEncoder().encode(initial), forKey: "computers.list")
        let access = ComputerAccess(defaults: defaults)
        access.seen(ClientComputer(id: "new", name: "New"))
        XCTAssertEqual(access.waiting.map(\.id), ["new"])
        XCTAssertEqual(Array(access.computers.dropFirst()), Array(initial.dropLast()))
    }
}

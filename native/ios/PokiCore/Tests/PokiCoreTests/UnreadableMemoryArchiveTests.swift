import XCTest
@testable import PokiCore

final class UnreadableMemoryArchiveTests: XCTestCase {
    func testDistinctUnreadableInputsAlwaysKeepRecoverableCopies() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("memory.json")
        var originals: [Data] = []
        for i in 0..<4 {
            let data = Data("unreadable original \(i)".utf8)
            originals.append(data)
            try data.write(to: url)
            _ = SkillStore(url: url)
        }
        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0 != url }
        let recovered = try copies.map { try Data(contentsOf: $0) }
        for original in originals { XCTAssertTrue(recovered.contains(original), "Each original remains recoverable") }
    }

    func testFailedArchiveIsRetriedBeforeTheNextWrite() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? manager.removeItem(at: folder)
        }
        let url = folder.appendingPathComponent("agent-memory.json")
        let original = Data("unreadable memory".utf8)
        try original.write(to: url)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        try XCTSkipIf(manager.isWritableFile(atPath: folder.path), "This process can write to read-only directories")
        let store = SkillStore(url: url)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path), [url.lastPathComponent])

        store.remember("New note", by: SkillStore.owner)
        let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let archive = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("agent-memory.unreadable-") })
        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertNotNil(SkillStore(url: url).note("New note"))
    }
}

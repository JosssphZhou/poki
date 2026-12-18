import Foundation
import XCTest
@testable import Poki

@MainActor
final class SettingsVaultExplicitSaveTests: XCTestCase {
    func testExplicitSaveRestoresMissingSettingsBeforeReplacingBackup() throws {
        let suite = "poki.vault.explicit-save." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = try PropertyListSerialization.data(
            fromPropertyList: ["appearance": "light", "voice.mode": "fast"],
            format: .binary, options: 0
        )
        enum Failure: Error { case temporarilyUnavailable }
        SettingsVault.restoreAtLaunch(
            defaults: defaults,
            read: { throw Failure.temporarilyUnavailable },
            write: { _ in XCTFail("A failed restore must not write a backup") }
        )
        XCTAssertNil(defaults.object(forKey: "voice.mode"))

        defaults.set("dark", forKey: "appearance")
        var backup = original
        SettingsVault.save(defaults: defaults, read: { backup }, write: { backup = $0 })

        XCTAssertEqual(defaults.string(forKey: "voice.mode"), "fast")
        let saved = try XCTUnwrap(PropertyListSerialization.propertyList(from: backup, format: nil) as? [String: Any])
        XCTAssertEqual(saved["voice.mode"] as? String, "fast")
        XCTAssertEqual(saved["appearance"] as? String, "dark")
    }
}

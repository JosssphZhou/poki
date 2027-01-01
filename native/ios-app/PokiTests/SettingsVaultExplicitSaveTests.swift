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

    func testExplicitRemovalSurvivesUnreadableBackupAndLaterRetry() throws {
        enum Failure: Error { case unavailable }
        for key in ["voiceBridge", "voice.fast.stt.bailian.workspaceId"] {
            let suite = "poki.vault.remove." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("fixture", forKey: key)
            defaults.removeObject(forKey: key)
            SettingsVault.save(defaults: defaults, removing: [key], read: { throw Failure.unavailable },
                               write: { _ in XCTFail("Failed read must not write") })
            SettingsVault.save(defaults: defaults, read: { Data("corrupt".utf8) },
                               write: { _ in XCTFail("Invalid data must not be replaced") })
            XCTAssertFalse(defaults.bool(forKey: "settingsVault.containerRestored"))
            var backup = try PropertyListSerialization.data(fromPropertyList: [key: "deleted", "appearance": "dark"],
                                                            format: .binary, options: 0)
            SettingsVault.save(defaults: defaults, read: { backup }, write: { backup = $0 })
            XCTAssertNil(defaults.object(forKey: key))
            XCTAssertEqual(defaults.string(forKey: "appearance"), "dark")
            let saved = try XCTUnwrap(PropertyListSerialization.propertyList(from: backup, format: nil) as? [String: Any])
            XCTAssertNil(saved[key])
            XCTAssertEqual(saved["appearance"] as? String, "dark")
        }
    }

    func testExplicitRemovalCanEmptyTheBackup() throws {
        let suite = "poki.vault.empty." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var backup = try PropertyListSerialization.data(fromPropertyList: ["voiceBridge": "removed"], format: .binary, options: 0)
        SettingsVault.save(defaults: defaults, removing: ["voiceBridge"], read: { backup }, write: { backup = $0 })
        XCTAssertNil(defaults.object(forKey: "voiceBridge"))
        let saved = try XCTUnwrap(PropertyListSerialization.propertyList(from: backup, format: nil) as? [String: Any])
        XCTAssertNil(saved["voiceBridge"])
    }
}

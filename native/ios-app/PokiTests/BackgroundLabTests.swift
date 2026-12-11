import Foundation
import PokiCore
import XCTest
@testable import Poki

/// Background Lab: the switch is off on a fresh install and after a restore, persists while installed,
/// and gates both the chat's tool list and the phone-side route.
final class BackgroundLabTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("BackgroundLabTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testOffOnAFreshInstallAndPersistsWhileInstalled() throws {
        let fresh = BackgroundLabSwitch(directory: directory)
        XCTAssertFalse(fresh.isOn, "off on a fresh install")
        XCTAssertTrue(fresh.set(true))
        XCTAssertTrue(BackgroundLabSwitch(directory: directory).isOn, "kept across launches")
        let values = try fresh.file.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true, "never in a backup, so a restore starts off")
        fresh.set(false)
        XCTAssertFalse(BackgroundLabSwitch(directory: directory).isOn)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.file.path))
    }

    func testRestoredSettingsDoNotTurnItOn() {
        let before = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        let lab = BackgroundLabSwitch(directory: directory)
        lab.set(true)
        let added = Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(before)
        XCTAssertTrue(added.isEmpty, "nothing for SettingsVault or a backup to bring back: \(added)")
        // A restore brings the container back without the excluded marker: the switch reads off.
        try? FileManager.default.removeItem(at: lab.file)
        XCTAssertFalse(BackgroundLabSwitch(directory: directory).isOn)
    }

    func testTurningOffOrEndingStartsANewSession() {
        let lab = BackgroundLabSwitch(directory: directory)
        lab.set(true)
        let first = lab.session
        lab.endSession()
        XCTAssertNotEqual(lab.session, first)
        let second = lab.session
        lab.set(false)
        XCTAssertNotEqual(lab.session, second)
    }

    @MainActor
    func testStopEndsTheSessionAndForgetsTheApp() {
        let storage = BackgroundLabSwitch(directory: directory)
        let lab = BackgroundLab(storage: storage)
        XCTAssertFalse(lab.isOn)
        lab.served("local.pokimcp.axfixture")
        XCTAssertNil(lab.activeApp, "nothing is shown as in use while the switch is off")
        lab.set(true)
        var ended = 0
        lab.onEnd = { ended += 1 }
        lab.served("local.pokimcp.axfixture")
        XCTAssertEqual(lab.activeApp, "local.pokimcp.axfixture")
        let session = storage.session
        lab.end()
        XCTAssertNil(lab.activeApp)
        XCTAssertEqual(ended, 1)
        XCTAssertNotEqual(storage.session, session)
        lab.served("local.pokimcp.axfixture")
        lab.set(false)
        XCTAssertNil(lab.activeApp)
        XCTAssertEqual(ended, 2, "turning the switch off ends the session")
    }

    func testRouteRefusesWhileOff() {
        let lab = BackgroundLabSwitch(directory: directory)
        let answer = BackgroundRoute.answer(["op": "look", "bundle": "local.pokimcp.axfixture"], lab: lab)
        XCTAssertEqual(answer["status"]?.string, "off")
        lab.set(true)
        XCTAssertEqual(BackgroundRoute.answer(["op": "tap", "bundle": "local.pokimcp.axfixture"], lab: lab)["status"]?.string, "invalid")
        XCTAssertEqual(BackgroundRoute.answer(["op": "press", "bundle": "x"], lab: lab)["status"]?.string, "invalid")
    }

    func testOnlyASessionRefusalReadsAsUnavailable() {
        XCTAssertEqual(BackgroundRoute.failure("not_seen")["status"]?.string, "not_seen")
        XCTAssertEqual(BackgroundRoute.failure("session:session_unreadable")["status"]?.string, "unavailable")
        XCTAssertEqual(BackgroundRoute.failure("no_element_api")["status"]?.string, "unavailable")
        XCTAssertEqual(BackgroundRoute.failure("Error getting main window kAXErrorServerNotFound")["status"]?.string, "not_readable")
    }

    func testAMissingSnapshotOrActionAPIReadsAsUnsupported() {
        for code in ["snapshot_api_unavailable", "action_api_unavailable", "no_element_api"] {
            XCTAssertTrue(PKBackground.isUnsupportedCode(code), code)
            XCTAssertEqual(BackgroundRoute.failure(code)["status"]?.string, "unavailable", "\(code) is this iPhone saying no, not a read to retry")
        }
        for code in ["no_snapshot", "snapshot_failed", "snapshot_unreadable", "no_element", "ax_refused_-25204"] {
            XCTAssertFalse(PKBackground.isUnsupportedCode(code), code)
        }
        XCTAssertEqual(BackgroundRoute.failure("no_snapshot")["status"]?.string, "not_readable")
    }

    func testARequestFromAnEndedSessionRunsNothing() {
        let lab = BackgroundLabSwitch(directory: directory)
        lab.set(true)
        let old = lab.session
        lab.endSession()
        for op in ["look", "activate", "set"] {
            let answer = BackgroundRoute.answer(["op": .string(op), "bundle": "local.pokimcp.axfixture", "ref": 1, "text": "x", "session": .number(Double(old))], lab: lab)
            XCTAssertEqual(answer["status"]?.string, "stopped", op)
        }
    }

    func testTypeNames() {
        XCTAssertEqual(BackgroundRoute.typeName(9), "Button")
        XCTAssertEqual(BackgroundRoute.typeName(21), "NavigationBar")
        XCTAssertEqual(BackgroundRoute.typeName(22), "TabBar")
        XCTAssertEqual(BackgroundRoute.typeName(40), "Switch")
        XCTAssertEqual(BackgroundRoute.typeName(49), "TextField")
        XCTAssertEqual(BackgroundRoute.typeName(50), "SecureTextField")
        XCTAssertEqual(BackgroundRoute.typeName(58), "WebView")
        XCTAssertEqual(BackgroundRoute.typeName(75), "Cell")
        XCTAssertEqual(BackgroundRoute.typeName(999), "Other")
        XCTAssertNil(BackgroundRoute.containerName(0))
    }

    @MainActor
    func testTheChatSeesTheToolOnlyWhileOn() {
        let off = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false, includeBackground: false).map(\.name)
        XCTAssertFalse(off.contains("background"))
        let on = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false, includeBackground: true).map(\.name)
        XCTAssertTrue(on.contains("background"))
        let split = Harness.toolSpecs(inSplitView: true, includeScreenHistory: false, includeBackground: true).map(\.name)
        XCTAssertFalse(split.contains("background"), "never in Split View")
        XCTAssertFalse(Harness.chatToolInstructions(includeScreenHistory: false, includeBackground: false).contains("background {"))
        XCTAssertTrue(Harness.chatToolInstructions(includeScreenHistory: false, includeBackground: true).contains("background {"))
        let schema = Harness.backgroundSpec.schema["properties"] as? [String: Any]
        let ops = (schema?["op"] as? [String: Any])?["enum"] as? [String]
        XCTAssertEqual(ops, ["look", "scroll", "back", "set", "activate"])
        XCTAssertNil(schema?["x"], "no coordinates")
    }
}

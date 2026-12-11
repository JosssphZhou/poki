import Foundation
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class PairingFileCacheTests: XCTestCase {
    func testReplacingComputerPairingWithPhonePairingEnablesMountedImageReadiness() throws {
        try checkReplacement(firstIsPhone: false)
    }

    func testReplacingPhonePairingWithComputerPairingRemovesMountedImageReadiness() throws {
        try checkReplacement(firstIsPhone: true)
    }

    private func checkReplacement(firstIsPhone: Bool) throws {
        let isolated = try IsolatedTestStorage(prefix: "pairing-file-cache")
        defer { try? isolated.tearDown() }
        let file = isolated.storage.phonePairingFileURL
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        func write(phone: Bool) throws {
            let record: [String: Any] = phone
                ? ["identifier": "fixture-host", "public_key": Data(repeating: 1, count: 32),
                   "private_key": Data(repeating: 2, count: 32)]
                : ["HostID": "fixture-host", "SystemBUID": "fixture-system"]
            var data = try PropertyListSerialization.data(fromPropertyList: record, format: .xml, options: 0)
            XCTAssertLessThan(data.count, 1024)
            data.append(Data(repeating: 0x20, count: max(0, 1024 - data.count)))
            try data.write(to: file, options: .atomic)
            // Atomic replacement can preserve both the size and the modification date.
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        try write(phone: firstIsPhone)
        let monitor = LoopbackMonitor(
            probe: { _, _, _ in ProbeResult(label: "fixture", target: "unused", outcome: "failed") },
            browsePorts: { ([], nil) }, observeNetwork: false
        )
        let model = AppModel(
            launcher: FakeLauncher(), pairer: FakePairing(), automation: FakeAutomation(),
            transport: URLSessionTransport(), requiresDiskImageCheck: false, imageMounted: { true },
            storage: isolated.storage, loopback: monitor, prepareDiskImageOnLaunch: false
        )
        model.setup.loopback = .proxy
        XCTAssertEqual(model.automationPath, .inProcess)
        XCTAssertEqual(model.mountedImageStandsIn, firstIsPhone)
        let path = model.pairingPath

        try write(phone: !firstIsPhone)
        XCTAssertEqual(model.pairingPath, path)
        XCTAssertEqual(model.mountedImageStandsIn, !firstIsPhone,
                       "Readiness must reflect the record now stored at the same path")
    }
}

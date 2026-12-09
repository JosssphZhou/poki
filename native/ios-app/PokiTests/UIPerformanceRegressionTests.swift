import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class UIPerformanceRegressionTests: XCTestCase {
    private var isolatedStorage: IsolatedTestStorage?

    override func tearDown() async throws {
        if let isolatedStorage {
            self.isolatedStorage = nil
            try isolatedStorage.tearDown()
        }
    }

    func testShownEntriesCachePreservesArrayIdentityAcrossUnchangedQueries() {
        let greeting = ChatEntry(.poki("Hello"))
        let user = ChatEntry(.you("Open Messages", delivered: true))
        let reply = ChatEntry(.poki("Done"))
        let entries = [greeting, user, reply]
        let cache = ShownEntriesCache()

        let first = cache.entries(from: entries, revealed: nil)
        let second = cache.entries(from: entries, revealed: nil)

        XCTAssertEqual(first.map(\.id), [user.id, reply.id])
        XCTAssertTrue(first.isTriviallyIdentical(to: second))

        let revealed = cache.entries(from: entries, revealed: greeting.id)
        XCTAssertEqual(revealed.map(\.id), [greeting.id, user.id, reply.id])
        XCTAssertFalse(first.isTriviallyIdentical(to: revealed))
    }

    func testModelKeysSnapshotCacheRefreshesImmediatelyOnSaveAndRemove() throws {
        let fixture = try IsolatedTestStorage(prefix: "model-keys-cache")
        isolatedStorage = fixture
        let store = fixture.storage

        ModelKeys.choose(.anthropic, model: "claude-sonnet-5-5", in: store)
        XCTAssertFalse(ModelKeys.hasUsableKey(in: store))
        XCTAssertFalse(ModelKeys.hasUsableKey(in: store))

        try ModelKeys.save("sk-ant-regression-test", for: .anthropic, storage: store)
        XCTAssertTrue(ModelKeys.hasUsableKey(in: store))
        let shortBefore = ModelKeys.selectedShortModelName(in: store)
        XCTAssertEqual(shortBefore, "Sonnet 5.5")
        XCTAssertEqual(ModelKeys.selectedShortModelName(in: store), shortBefore)

        ModelKeys.remove(.anthropic, storage: store)
        XCTAssertFalse(ModelKeys.hasUsableKey(in: store))
    }

    func testAppIconStoreNegativeCacheStopsRepeatedProbesAndClearsAfterLoad() async {
        let unknownID = "com.example.missing-\(UUID().uuidString.lowercased())"
        defer {
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("AppIcons")
            try? FileManager.default.removeItem(at: cache.appendingPathComponent(unknownID + ".png"))
            try? FileManager.default.removeItem(at: cache.appendingPathComponent(unknownID + ".none"))
        }

        var probeCount = 0
        let store = AppIconStore(installed: { _, _ in
            probeCount += 1
            return nil
        })

        XCTAssertNil(store.icon(unknownID, dark: false))
        XCTAssertNil(store.icon(unknownID, dark: false))
        XCTAssertNil(store.icon(unknownID, dark: false))
        XCTAssertEqual(probeCount, 1)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        let fetched = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24), format: format).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        store.lookup = { _ in .found(fetched) }
        await store.load(unknownID)

        XCTAssertNotNil(store.icon(unknownID, dark: false))
    }

    func testSessionStoreOrderedCacheAndActionLogAsyncPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("poki-perf-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaults = UserDefaults(suiteName: "poki.perf.\(UUID().uuidString)")!
        let sessions = SessionStore(folder: tempDir.appendingPathComponent("sessions", isDirectory: true), defaults: defaults)
        let started = Date()
        sessions.save(
            voice: "voice-1",
            started: started,
            lines: [VoiceLine(role: .you, text: "Check calendar")],
            live: true
        )

        let orderedFirst = sessions.ordered
        let orderedSecond = sessions.ordered
        XCTAssertEqual(orderedFirst.count, 1)
        XCTAssertTrue(orderedFirst.isTriviallyIdentical(to: orderedSecond))

        let logFile = tempDir.appendingPathComponent("action-log.jsonl")
        let log = ActionLog(file: logFile)
        log.add("Tap Send", app: "com.apple.MobileSMS", ok: true, session: "s1")
        log.add("Open Notes", app: "com.apple.mobilenotes", ok: true, session: "s1")
        log.flush()

        let raw = try String(contentsOf: logFile, encoding: .utf8)
        let lines = raw.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(raw.contains("Tap Send"))
        XCTAssertTrue(raw.contains("Open Notes"))
    }

    func testTalkEdgeGlowRendersVisiblePixelsAlongFullBottomEdge() throws {
        let size = CGSize(width: 393, height: 852)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(
            rootView: TalkEdgeGlowContent(strength: 1, spread: 1.7, reduceMotion: true)
                .frame(width: size.width, height: size.height)
                .background(Color.black)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }

        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            host.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(rendered)

        // Sample the bottom-right half edge (x >= 50%, y >= 94%) where a misordered mask/scale clips to black.
        var nonBlackBottomRightPixels = 0
        for y in Int(Double(height) * 0.94)..<height {
            for x in (width / 2)..<width {
                let offset = (y * width + x) * 4
                let brightness = Int(pixels[offset]) + Int(pixels[offset + 1]) + Int(pixels[offset + 2])
                if brightness > 30 { nonBlackBottomRightPixels += 1 }
            }
        }
        XCTAssertGreaterThan(nonBlackBottomRightPixels, 100, "Bottom-right glow edge must contain visible pixels")
    }

    func testModelKeysChangedNotificationDispatchesOnMainThreadFromBackgroundWrite() async {
        let received = expectation(description: "ModelKeys.changed received on main thread")
        var receivedOnMainThread = false
        let token = NotificationCenter.default.addObserver(
            forName: ModelKeys.changed,
            object: nil,
            queue: nil
        ) { _ in
            receivedOnMainThread = Thread.isMainThread
            received.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        DispatchQueue.global(qos: .utility).async {
            ModelKeys.saved += 1
        }
        await fulfillment(of: [received], timeout: 2)
        XCTAssertTrue(receivedOnMainThread, "ModelKeys.changed must post on the main thread")
    }
}

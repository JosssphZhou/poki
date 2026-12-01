import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class TalkEdgeGlowTests: XCTestCase {
    @Observable final class Settings {
        var reduceMotion = false
    }

    private struct Fixture: View {
        var settings: Settings
        var body: some View {
            TalkEdgeGlowContent(strength: 1, spread: 1.7, reduceMotion: settings.reduceMotion)
                .background(Color.black)
        }
    }

    func testMountedGlowStopsAndResumesWhenReduceMotionChanges() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let settings = Settings()
        let window = UIWindow(windowScene: scene)
        window.frame = previous?.frame ?? scene.screen.bounds
        let host = UIHostingController(rootView: Fixture(settings: settings))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }

        func frame(_ name: String) throws -> Data {
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            return try XCTUnwrap(image.pngData())
        }

        try await Task.sleep(for: .seconds(2))
        let moving = try frame("glow-moving-first")
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotEqual(moving, try frame("glow-moving-second"), "The fixture must render the live animation")

        settings.reduceMotion = true
        // Let an already-started interpolation finish before checking for further updates.
        try await Task.sleep(for: .seconds(2))
        let still = try frame("glow-reduce-motion-first")
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(still == (try frame("glow-reduce-motion-second")), "Enabling Reduce Motion while mounted must stop the glow")

        settings.reduceMotion = false
        try await Task.sleep(for: .seconds(2))
        let resumed = try frame("glow-resumed-first")
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotEqual(resumed, try frame("glow-resumed-second"), "Disabling Reduce Motion must restart the glow")
    }
}

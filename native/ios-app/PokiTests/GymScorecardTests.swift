import Foundation
import XCTest
@testable import Poki

@MainActor
final class GymScorecardTests: XCTestCase {
    private let privateLook = """
        app: Poki   read: 2026-12-20T10:56:40Z (705 ms)
        poki: Poki is in front. The owner's chat is private, so this read has no screenshot or element numbers.
        """
    private let privateFinish = "finish: back in Poki, where the task began"

    func testInProcessAcceptsPicturelessPrivateLookAndFinish() async {
        var env = GymEnvironment(call: { [privateLook, privateFinish] name, _ in
            (name == "look" ? privateLook : privateFinish, [])
        }, log: { _ in })
        env.path = "in-process"
        let card = GymScorecard(env: env)
        await card.call("look (cold)", "look")
        await card.call("do with finish: true", "do", ["actions": [], "finish": true])
        XCTAssertEqual(card.rows.map(\.ok), [true, true])
        XCTAssertEqual(card.failures, [])
    }

    func testInProcessDoesNotAcceptMissingPublicPicturesOrPrivatePictures() async {
        var env = GymEnvironment(call: { [privateLook] name, _ in
            name == "look" ? (privateLook, [Data([1])]) : ("not_sent: the runner is still finishing an earlier launch", [])
        }, log: { _ in })
        env.path = "in-process"
        let pictures = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: pictures) }
        env.pictures = pictures
        let card = GymScorecard(env: env)
        await card.call("look (cold)", "look")
        await card.call("finish while busy", "do", ["actions": [], "finish": true])
        XCTAssertEqual(card.failures, [
            "setup / look (cold): picture of private Poki screen",
            "setup / finish while busy: no picture",
        ])
        let saved = (try? FileManager.default.contentsOfDirectory(atPath: pictures.path)) ?? []
        XCTAssertTrue(saved.isEmpty)
    }

    func testListDragNeedsTwoVisibleRowsToProveMovement() async {
        let first = #"1 Button "Row 10" [0, 100, 390, 44]"#
        let next = #"1 Button "Row 18" [0, 100, 390, 44]"#
        let missing = "app: Poki Gym   read: failed"
        for (before, changed, after, moved) in [
            (first, false, first, false),
            (first, true, missing, false),
            (missing, true, next, false),
            (first, true, first, false),
            (first, true, "~2 Button \"Row 10\" [0, 50, 390, 44]", false),
            (first, true, "did: tap Button \"Row 18\"", false),
            (first, true, next, true),
        ] {
            var reads = 0
            let card = GymScorecard(env: GymEnvironment(call: { name, args in
                if name == "do" {
                    return ("did: drag\nscreen_changed: \(changed)", [Data([1])])
                }
                XCTAssertEqual(name, "look")
                XCTAssertEqual(args["full"]?.bool, true)
                reads += 1
                return (reads == 1 ? before : after, [Data([1])])
            }, log: { _ in }))
            await card.checkListDrag()
            XCTAssertEqual(card.failures.isEmpty, moved, "\(before) -> \(after), changed: \(changed)")
        }
    }
}

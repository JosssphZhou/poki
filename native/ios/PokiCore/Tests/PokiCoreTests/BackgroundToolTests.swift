import XCTest
@testable import PokiCore

/// Background Lab: the tool exists only for the in-app chat while the switch is on, only allowlisted
/// semantic steps reach the phone, and everything else answers needs_front with nothing sent.
final class BackgroundToolTests: XCTestCase {
    static let app = "local.pokimcp.axfixture"

    /// A fixture route: the latest look's elements, and what each op answers.
    private func fixture(_ elements: [JSON], answers: [String: JSON] = [:]) -> (FakeWDA, LockedBox<[JSON]>) {
        let wda = FakeWDA()
        let sent = LockedBox<[JSON]>([])
        wda.set("POST /poki/background") { body in
            sent.update { $0.append(body ?? .null) }
            let op = body?["op"]?.string ?? ""
            if let answer = answers[op] { return (200, ["value": answer]) }
            return (200, ["value": ["status": "done", "pid": 42, "elements": .array(elements)]])
        }
        return (wda, sent)
    }

    private let controls: [JSON] = [
        ["ref": 0, "type": "Application", "label": "AXFixture", "frame": [0, 0, 402, 874]],
        ["ref": 1, "type": "Button", "label": "Save", "frame": [10, 20, 100, 44]],
        ["ref": 2, "type": "TextField", "label": "Name", "value": "", "frame": [10, 80, 300, 44]],
        ["ref": 3, "type": "SecureTextField", "label": "Password", "frame": [10, 130, 300, 44]],
        ["ref": 4, "type": "Cell", "label": "Inbox", "frame": [0, 200, 402, 44], "actions": ["Flag"]],
        ["ref": 5, "type": "Button", "label": "Library", "frame": [0, 800, 100, 49], "in": "TabBar"],
        ["ref": 6, "type": "Table", "label": "", "frame": [0, 180, 402, 600]],
        ["ref": 7, "type": "Button", "label": "Pay $500", "frame": [10, 300, 200, 44]],
        ["ref": 8, "type": "Switch", "label": "Wi-Fi", "value": "1", "frame": [10, 350, 300, 44], "enabled": false],
        ["ref": 9, "type": "StaticText", "label": "Hello", "frame": [10, 400, 300, 20]],
    ]

    private func onCore(_ wda: FakeWDA, on: LockedBox<Bool> = LockedBox(true), approvalWait: Double = 0.3) -> PokiCore {
        makeCore(wda) { config in
            config.background = { on.value }
            config.approvalWait = approvalWait
        }.0
    }

    // MARK: Gating

    func testOffMeansNotListedAndNotCallable() async {
        let (wda, sent) = fixture(controls)
        let on = LockedBox(false)
        let core = onCore(wda, on: on)
        XCTAssertFalse(PokiCore.toolCatalogJSON(includeScreenHistory: false).contains("\"background\""))
        XCTAssertFalse(PokiCore.toolInstructions(includeScreenHistory: false).contains("background"))
        XCTAssertTrue(PokiCore.toolCatalogJSON(includeScreenHistory: false, includeBackground: true).contains("\"background\""))
        let off = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertTrue(off.isError)
        XCTAssertTrue(off.text.hasPrefix("background_off"), off.text)
        XCTAssertTrue(sent.value.isEmpty, "nothing reaches the phone while the switch is off")
        on.value = true
        let look = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertFalse(look.isError, look.text)
        XCTAssertEqual(sent.value.count, 1)
    }

    func testRemoteMCPNeverListsOrReachesTheTool() async throws {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda)
        let post: (JSON, String?) async -> RelayResponse = { body, session in
            await core.handle(RelayRequest(id: "r", method: "POST", headers: session.map { ["mcp-session-id": $0] } ?? [:], body: body.serialized()))
        }
        let initialized = await post(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]], nil)
        let session = try XCTUnwrap(initialized.headers["mcp-session-id"])
        let instructions = try JSON.parse(initialized.body)["result"]?["instructions"]?.string ?? ""
        XCTAssertFalse(instructions.contains("background {"), "MCP instructions never mention the tool")
        let list = try JSON.parse(await post(["jsonrpc": "2.0", "id": 2, "method": "tools/list"], session).body)
        let names = list["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        XCTAssertFalse(names.contains("background"), "\(names)")
        let call = try JSON.parse(await post(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "background", "arguments": ["op": "look", "app": .string(Self.app)]]], session).body)
        XCTAssertEqual(call["result"]?["isError"], true)
        XCTAssertTrue(call["result"]?["content"]?[0]?["text"]?.string?.hasPrefix("unknown tool background") == true)
        // A non-local in-process call is refused the same way.
        let direct = await core.call("background", ["op": "look", "app": .string(Self.app)])
        XCTAssertTrue(direct.text.hasPrefix("unknown tool background"), direct.text)
        XCTAssertTrue(sent.value.isEmpty)
    }

    func testAppToolsCannotTakeTheName() {
        let (wda, _) = fixture(controls)
        let core = onCore(wda)
        core.setHostTools([HostTool(name: "background", description: "", schemaJSON: "{}") { _, _, _ in PokiCore.ToolAnswer(text: "x", jpeg: nil, isError: false) }])
        XCTAssertTrue(core.listedTools.allSatisfy { $0["name"]?.string != "background" })
    }

    // MARK: Allowlist

    func testOnlyAllowlistedOpsAreSent() async {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        for op in ["tap", "press", "escape", "custom", "swipe", "type", "screenshot", "replay"] {
            let answer = await core.call("background", ["op": .string(op), "app": .string(Self.app), "ref": 1], local: true)
            XCTAssertTrue(answer.isError, op)
            XCTAssertTrue(answer.text.contains("Nothing was sent"), answer.text)
        }
        let coordinates = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": .array([100, 200])], local: true)
        XCTAssertTrue(coordinates.isError, "a point is not an element number")
        let huge = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": .number(1e300)], local: true)
        XCTAssertTrue(huge.isError)
        let unknown = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 77], local: true)
        XCTAssertTrue(unknown.text.contains("not in the latest background look"), unknown.text)
        let own = await core.call("background", ["op": "look", "app": "nz.zheha.poki"], local: true)
        XCTAssertTrue(own.isError)
        XCTAssertEqual(sent.value.compactMap { $0["op"]?.string }, ["look"], "only the first look reached the phone")
    }

    func testActionNeedsALookFirst() async {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda)
        let early = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        XCTAssertTrue(early.isError)
        XCTAssertTrue(sent.value.isEmpty)
    }

    func testAllowedStepsCarryTheTargetTheyExpect() async {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        let save = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        XCTAssertTrue(save.text.hasPrefix("done_in_background"), save.text)
        let flag = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 4, "action": "Flag"], local: true)
        XCTAssertTrue(flag.text.hasPrefix("done_in_background"), flag.text)
        let name = await core.call("background", ["op": "set", "app": .string(Self.app), "ref": 2, "text": "Ada"], local: true)
        XCTAssertTrue(name.text.hasPrefix("done_in_background"), name.text)
        let scroll = await core.call("background", ["op": "scroll", "app": .string(Self.app), "ref": 6, "direction": "up"], local: true)
        XCTAssertTrue(scroll.text.hasPrefix("done_in_background"), scroll.text)
        let back = await core.call("background", ["op": "back", "app": .string(Self.app)], local: true)
        XCTAssertTrue(back.text.hasPrefix("done_in_background"), back.text)
        let ops = sent.value.compactMap { $0["op"]?.string }
        XCTAssertEqual(ops, ["look", "activate", "activate", "set", "scroll", "back"])
        XCTAssertEqual(sent.value[1]["expect"]?["label"]?.string, "Save")
        XCTAssertEqual(sent.value[1]["expect"]?["type"]?.string, "Button")
        XCTAssertEqual(sent.value[2]["action"]?.string, "Flag")
        XCTAssertEqual(sent.value[3]["text"]?.string, "Ada")
        XCTAssertEqual(sent.value[4]["direction"]?.string, "up")
    }

    // MARK: needs_front

    func testHardWallsAnswerNeedsFrontWithNothingSent() async {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        let cases: [(String, JSON)] = [
            ("row select", ["op": "activate", "app": .string(Self.app), "ref": 4]),
            ("tab bar", ["op": "activate", "app": .string(Self.app), "ref": 5]),
            ("password", ["op": "set", "app": .string(Self.app), "ref": 3, "text": "x"]),
            ("not a field", ["op": "set", "app": .string(Self.app), "ref": 1, "text": "x"]),
            ("unknown action", ["op": "activate", "app": .string(Self.app), "ref": 4, "action": "Delete"]),
            ("disabled", ["op": "activate", "app": .string(Self.app), "ref": 8]),
        ]
        for (name, args) in cases {
            let answer = await core.call("background", args, local: true)
            XCTAssertTrue(answer.text.hasPrefix("needs_front"), "\(name): \(answer.text)")
            XCTAssertTrue(answer.text.contains("Nothing was sent"), name)
            XCTAssertTrue(answer.text.contains("do {app: \"\(Self.app)\""), "\(name) names the foreground fallback")
        }
        XCTAssertEqual(sent.value.count, 1, "only the look was sent")
    }

    func testPolicyTable() {
        XCTAssertNil(BackgroundPolicy.frontReason(.activate, type: "Button", container: nil))
        XCTAssertNil(BackgroundPolicy.frontReason(.activate, type: "Switch", container: nil), "SwiftUI toggles answer activate; a UISwitch refuses it")
        XCTAssertNil(BackgroundPolicy.frontReason(.activate, type: "Cell", container: nil, action: "Flag", actions: ["Flag"]))
        XCTAssertNotNil(BackgroundPolicy.frontReason(.activate, type: "Cell", container: nil))
        for container in ["TabBar", "Menu", "Keyboard", "WebView"] {
            XCTAssertNotNil(BackgroundPolicy.frontReason(.activate, type: "Button", container: container), container)
            XCTAssertNotNil(BackgroundPolicy.frontReason(.scroll, type: "Other", container: container), container)
        }
        XCTAssertNotNil(BackgroundPolicy.frontReason(.activate, type: "MenuItem", container: nil))
        XCTAssertNotNil(BackgroundPolicy.frontReason(.activate, type: "Link", container: nil))
        XCTAssertNil(BackgroundPolicy.frontReason(.set, type: "SearchField", container: nil))
        XCTAssertNotNil(BackgroundPolicy.frontReason(.set, type: "SecureTextField", container: nil))
        XCTAssertNil(BackgroundPolicy.frontReason(.back, type: "", container: nil))
        XCTAssertEqual(BackgroundPolicy.Op.allCases.map(\.rawValue), ["look", "scroll", "back", "set", "activate"])
    }

    func testRefusedAndUnverifiedActionsFallBackToTheFront() async {
        let (wda, _) = fixture(controls, answers: [
            "activate": ["status": "needs_front", "sent": true, "detail": "the app refused the accessibility action"],
            "scroll": ["status": "unverified"],
            "back": ["status": "needs_front", "detail": "no navigation bar"],
        ])
        let core = onCore(wda)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        let refused = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        XCTAssertTrue(refused.text.hasPrefix("needs_front"), refused.text)
        XCTAssertTrue(refused.text.contains("The app refused it, so nothing changed"), refused.text)
        let unverified = await core.call("background", ["op": "scroll", "app": .string(Self.app), "ref": 6], local: true)
        XCTAssertTrue(unverified.text.hasPrefix("needs_front"), unverified.text)
        XCTAssertTrue(unverified.text.contains("no change was read back"), unverified.text)
        XCTAssertFalse(unverified.text.contains("nothing changed"), "a sent action is never described as not sent")
        let back = await core.call("background", ["op": "back", "app": .string(Self.app)], local: true)
        XCTAssertTrue(back.text.hasPrefix("needs_front"), back.text)
    }

    func testUnavailableFailsClosed() async {
        let wda = FakeWDA()
        let core = onCore(wda)
        // The runner app (or any transport without the route) answers 404: no fallback of any kind.
        wda.set("POST /poki/background") { _ in (404, ["value": ["error": "unknown command", "message": "no route"]]) }
        let missing = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertTrue(missing.isError)
        XCTAssertTrue(missing.text.hasPrefix("background_unavailable"), missing.text)
        wda.set("POST /poki/background") { _ in (200, ["value": ["status": "unavailable", "detail": "session_unreadable"]]) }
        let denied = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertTrue(denied.text.hasPrefix("background_unavailable"), denied.text)
        XCTAssertTrue(denied.text.contains("not available on this iPhone yet"), denied.text)
        core.endBackgroundSession()
        wda.set("POST /poki/background") { _ in (200, ["value": ["status": "not_readable", "detail": "kAXErrorServerNotFound"]]) }
        let once = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertTrue(once.text.hasPrefix("error:") && once.text.contains("look again once"), "a missed read is not this iPhone saying no: \(once.text)")
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty && wda.bodies("POST /wda/apps/activate").isEmpty, "no foreground input as a fallback")
    }

    func testUnsupportedStopsTheRequestWithoutAForegroundFallback() async {
        let (wda, sent) = fixture(controls, answers: ["look": ["status": "unavailable", "detail": "snapshot_api_unavailable"]])
        let core = onCore(wda, approvalWait: 5)
        let first = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertTrue(first.isError)
        XCTAssertTrue(first.text.hasPrefix("background_unavailable") && first.text.contains("snapshot_api_unavailable"), first.text)
        XCTAssertTrue(first.text.contains("stops here"), first.text)
        XCTAssertFalse(first.text.contains("Use look and do") || first.text.contains("look again"), "an unsupported iPhone is no reason to go to the front or retry: \(first.text)")
        let again = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertTrue(again.text.hasPrefix("background_unavailable"), again.text)
        let step = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 7], local: true)
        XCTAssertTrue(step.text.hasPrefix("background_unavailable"), step.text)
        XCTAssertNil(core.pendingApproval, "a request that cannot run asks for no approval")
        XCTAssertEqual(sent.value.count, 1, "after this iPhone said no, the session sends nothing more")
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty && wda.bodies("POST /wda/apps/activate").isEmpty, "no foreground input as a fallback")
        core.endBackgroundSession()
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        XCTAssertEqual(sent.value.count, 2, "a new session asks the iPhone again")
    }

    // MARK: Approvals

    func testSensitiveStepsGoThroughTheApprovals() async {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda, approvalWait: 5)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        async let declined = core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 7], local: true)
        let first = await waitForApproval(core)
        XCTAssertEqual(first?.summary, "Tap “Pay $500”")
        if let first { core.resolveApproval(id: first.id, approved: false) }
        let no = await declined
        XCTAssertTrue(no.text.hasPrefix("not_sent: the owner declined"), no.text)
        XCTAssertEqual(sent.value.count, 1, "a declined step is never sent")

        async let approved = core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 7], local: true)
        let second = await waitForApproval(core)
        if let second { core.resolveApproval(id: second.id, approved: true) }
        let yes = await approved
        XCTAssertTrue(yes.text.hasPrefix("done_in_background"), yes.text)
        XCTAssertEqual(sent.value.last?["op"]?.string, "activate")
    }

    func testGuardedAppAsksEvenForAScroll() async {
        let (wda, sent) = fixture(controls)
        let core = makeCore(wda) { config in
            config.background = { true }
            config.approvalWait = 0.2
            config.sensitive.guardedApps = [Self.app]
        }.0
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        let scroll = await core.call("background", ["op": "scroll", "app": .string(Self.app), "ref": 6], local: true)
        XCTAssertTrue(scroll.text.hasPrefix("not_sent"), scroll.text)
        XCTAssertEqual(sent.value.count, 1)
    }

    private func waitForApproval(_ core: PokiCore) async -> Approval? {
        for _ in 0..<200 {
            if let approval = core.pendingApproval { return approval }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    // MARK: Cancellation

    func testStopAndSwitchOffEndTheSession() async {
        let (wda, sent) = fixture(controls)
        let on = LockedBox(true)
        let core = onCore(wda, on: on)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        let stop = PhoneOperationCancellation()
        stop.cancel()
        let stopped = await PhoneOperationCancellation.$current.withValue(stop) {
            await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        }
        XCTAssertTrue(stopped.text.hasPrefix("Task stopped"), stopped.text)
        on.value = false
        core.endBackgroundSession()
        let off = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        XCTAssertTrue(off.text.hasPrefix("background_off"), off.text)
        on.value = true
        let forgotten = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        XCTAssertTrue(forgotten.text.contains("not in the latest background look"), "a new session starts with a new look: \(forgotten.text)")
        XCTAssertEqual(sent.value.count, 1, "nothing after Stop or the switch going off reached the phone")
    }

    func testSwitchOffWhileWaitingForApprovalSendsNothing() async {
        let (wda, sent) = fixture(controls)
        let on = LockedBox(true)
        let core = onCore(wda, on: on, approvalWait: 5)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        async let pending = core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 7], local: true)
        let approval = await waitForApproval(core)
        on.value = false
        if let approval { core.resolveApproval(id: approval.id, approved: true) }
        let answer = await pending
        XCTAssertTrue(answer.text.hasPrefix("Task stopped"), answer.text)
        XCTAssertEqual(sent.value.count, 1)
    }

    func testEndingTheSessionBeforeApprovalWithdrawsItAndSendsNothing() async {
        let (wda, sent) = fixture(controls)
        let core = onCore(wda, approvalWait: 5)
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        async let pending = core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 7], local: true)
        let approval = await waitForApproval(core)
        XCTAssertNotNil(approval)
        // End Background Session, with the switch still on.
        core.endBackgroundSession()
        XCTAssertNil(core.pendingApproval, "the old request's approval is withdrawn with its session")
        if let approval { core.resolveApproval(id: approval.id, approved: true) }
        let answer = await pending
        XCTAssertTrue(answer.text.hasPrefix("not_sent: the background session ended"), answer.text)
        XCTAssertEqual(sent.value.count, 1, "the step approved after its session ended never reached the phone")
        let reused = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 7], local: true)
        XCTAssertTrue(reused.text.contains("not in the latest background look"), reused.text)
        XCTAssertEqual(sent.value.count, 1)
    }

    func testRequestsCarryTheSessionThatMadeThem() async {
        let (wda, sent) = fixture(controls)
        let host = LockedBox(3)
        let core = makeCore(wda) { config in
            config.background = { true }
            config.backgroundSession = { host.value }
        }.0
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        host.value = 4
        _ = await core.call("background", ["op": "activate", "app": .string(Self.app), "ref": 1], local: true)
        XCTAssertEqual(sent.value.map { $0["session"]?.int }, [3, 4], "the phone runs each request only in the session it names")
    }

    func testStepsShowOnTheLiveActivityWithoutAppContent() async {
        let (wda, _) = fixture(controls)
        let core = onCore(wda)
        var iterator = core.events.makeAsyncIterator()
        _ = await core.call("background", ["op": "look", "app": .string(Self.app)], local: true)
        var started: ToolActivity?
        var finished: ToolFacts?
        for _ in 0..<4 {
            guard let event = await iterator.next() else { break }
            if case .toolStarted(let activity) = event { started = activity }
            if case .toolFinished(_, _, let facts) = event { finished = facts; break }
        }
        XCTAssertEqual(started?.summary, "Read an app in the background")
        XCTAssertNil(finished?.app, "the background app is not reported as the app in front")
        XCTAssertNil(finished?.thumbnail, "no picture of the background app")
    }
}

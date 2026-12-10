import Foundation

// Background Lab: reads an app that is running behind the one in front, and takes a small allowlisted
// set of semantic accessibility actions in it, through the automation session Poki already holds.
// Off by default. Only the in-app chat sees the tool, and only while the host's
// `CoreConfig.background` answers true. MCP clients never see it in tools/list and cannot call it.
// There are no taps by position, no press fallback and no replay: anything outside the allowlist,
// and any action the app refuses, answers needs_front so the model takes the normal foreground path.

/// What may be tried in the background, decided from the element alone.
public enum BackgroundPolicy {
    public enum Op: String, CaseIterable, Sendable { case look, scroll, back, set, activate }

    /// Containers whose controls only answer a real touch: tab bars, menus, the keyboard, web content.
    public static let frontOnlyContainers: Set<String> = ["TabBar", "Menu", "MenuBar", "Keyboard", "WebView"]
    /// Elements whose activation is a row selection, a menu, a web link or a touch-only control.
    public static let frontOnlyActivations: Set<String> = [
        "Cell", "TableRow", "OutlineRow", "Tab", "MenuItem", "MenuBarItem", "MenuButton", "PopUpButton", "Link", "Key",
        "Stepper", "IncrementArrow", "DecrementArrow", "Slider", "PickerWheel", "Picker", "DatePicker",
    ]
    /// The fields whose value may be set. A password field always needs the app in front.
    public static let textTypes: Set<String> = ["TextField", "SearchField", "TextView"]

    /// Why `op` cannot be tried in the background on this element, or nil when it may be. `action` is
    /// a named accessibility action the model asked for, which must be one of the element's own.
    public static func frontReason(_ op: Op, type: String, container: String?, enabled: Bool = true, action: String? = nil, actions: [String] = []) -> String? {
        if op == .look || op == .back { return nil }
        if let container, frontOnlyContainers.contains(container) { return "controls in a \(container) only answer a touch" }
        switch op {
        case .look, .back:
            return nil
        case .scroll:
            return nil
        case .set:
            if type == "SecureTextField" { return "a password field needs the app in front" }
            if !enabled { return "the field is disabled" }
            return textTypes.contains(type) ? nil : "only a text field's value can be set in the background"
        case .activate:
            if !enabled { return "the control is disabled" }
            if let action { return actions.contains(action) ? nil : "the element has no accessibility action named “\(action)”" }
            if frontOnlyActivations.contains(type) { return "a \(type) only answers a touch" }
            return nil
        }
    }
}

/// One element of a background look, as kept for the next action on it.
struct BackgroundTarget: Sendable, Equatable {
    var element: Element
    var container: String?
    var actions: [String]
}

extension PokiCore {
    public static let backgroundToolName = "background"

    public static let backgroundInstructions = "Lab: background reads an app that is open behind the one in front, and takes a few steps in it without bringing it forward, so the owner can keep using the phone. The app must have been in front once since Poki's session began. Start with background {op: \"look\", app}. Then scroll, back, set (a text field's value, never submitted) and activate (a control's own accessibility action) act on the numbers of that look. done_in_background means the change was read back from the app. needs_front means the step was not done in the background: do it with the normal do {app, actions}, which brings the app forward, and never repeat it in the background. background_unavailable means this iPhone cannot do background steps: stop that request and tell the owner, with no look or do in its place. There are no taps by position and no screenshots in the background."

    public static let backgroundTool: JSON = [
        "name": "background",
        "description": "Lab. Reads and acts in an app kept in the background, without bringing it forward. op look lists the app's elements (number, type, label = value, frame, accessibility actions; \"in TabBar\" and the like mark controls that need the app in front). op scroll {ref, direction: down or up} scrolls that element by a page. op back goes back one screen on the navigation bar. op set {ref, text} sets a text field's value and does not submit it. op activate {ref, action?} runs the control's accessibility activate, or the named accessibility action from look (a swipe action, More Info). Every action reads the app back: done_in_background lists the elements after it; needs_front means do it with do {app, actions} and never retry it in the background. Numbers come from the latest background look of that app.",
        "inputSchema": ["type": "object", "properties": [
            "op": ["type": "string", "enum": ["look", "scroll", "back", "set", "activate"]],
            "app": ["type": "string", "description": "The app's bundle id or name. It must be running and have been in front once since Poki's session began."],
            "ref": ["type": "integer", "description": "An element number from the latest background look of this app."],
            "direction": ["type": "string", "enum": ["down", "up"]],
            "text": ["type": "string", "description": "For set: the field's new value."],
            "action": ["type": "string", "description": "For activate: one of the element's accessibility actions from look. Omit for the control's own activate."],
        ], "required": ["op", "app"], "additionalProperties": false],
    ]

    var isBackgroundEnabled: Bool { config.background?() == true }

    /// The switch went off, Stop or End Background Session was pressed: the looks are forgotten and a
    /// request still waiting on its approval is withdrawn, so nothing made in this session is sent.
    public func endBackgroundSession() {
        backgroundEpoch.update { $0 += 1 }
        backgroundLooks.value = [:]
        backgroundUnsupported.value = nil
        let pending = backgroundApprovalID.update { id -> String? in
            let old = id
            id = nil
            return old
        }
        if let pending { approvals.withdraw(id: pending) }
    }

    func backgroundCall(_ args: JSON, local: Bool) async -> ToolResult {
        // Not for outside agents: they get the same answer as for any tool that does not exist.
        guard local else { return unknownTool("background") }
        guard isBackgroundEnabled else {
            return ToolResult(text: "background_off: Work in the Background is off in Poki's Testing Options. Nothing was sent. Use look and do.", jpeg: nil, isError: true)
        }
        let session = backgroundEpoch.value
        guard let opName = args["op"]?.string, let op = BackgroundPolicy.Op(rawValue: opName) else {
            return ToolResult(text: "error: op must be look, scroll, back, set or activate. There are no taps by position in the background. Nothing was sent.", jpeg: nil, isError: true)
        }
        guard let app = args["app"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty else {
            return ToolResult(text: "error: app is required. Nothing was sent.", jpeg: nil, isError: true)
        }
        let bundle = config.resolveApp(app) ?? app
        if config.isPoki(Foreground(bundleID: bundle, name: nil)) {
            return ToolResult(text: "error: background does not act on Poki itself. Nothing was sent.", jpeg: nil, isError: true)
        }
        if let detail = backgroundUnsupported.value { return Self.unavailable(bundle, detail: detail) }
        var body: [String: JSON] = ["op": .string(op.rawValue), "bundle": .string(bundle)]
        if let hostSession = config.backgroundSession?() { body["session"] = .number(Double(hostSession)) }
        var target: BackgroundTarget?
        if op == .scroll || op == .set || op == .activate {
            // A whole, finite number in range, or nothing is sent (Int() traps on the rest).
            guard let raw = args["ref"]?.double, raw.isFinite, raw == raw.rounded(), (0...100_000).contains(raw) else {
                return ToolResult(text: "error: \(op.rawValue) needs ref, a number from background look. Nothing was sent.", jpeg: nil, isError: true)
            }
            let ref = Int(raw)
            guard let known = backgroundLooks.value[bundle]?[ref] else {
                return ToolResult(text: "error: \(ref) is not in the latest background look of \(bundle). Call background {op: \"look\", app: \"\(bundle)\"} first. Nothing was sent.", jpeg: nil, isError: true)
            }
            target = known
            body["ref"] = .number(Double(ref))
            body["expect"] = ["type": .string(known.element.type), "label": .string(known.element.label ?? ""), "identifier": .string(known.element.identifier ?? "")]
        }
        switch op {
        case .scroll:
            let direction = args["direction"]?.string ?? "down"
            guard direction == "down" || direction == "up" else {
                return ToolResult(text: "error: direction must be down or up. Nothing was sent.", jpeg: nil, isError: true)
            }
            body["direction"] = .string(direction)
        case .set:
            guard let text = args["text"]?.string else {
                return ToolResult(text: "error: set needs text. Nothing was sent.", jpeg: nil, isError: true)
            }
            guard text.count <= 2000 else {
                return ToolResult(text: "error: text is longer than 2000 characters. Nothing was sent.", jpeg: nil, isError: true)
            }
            body["text"] = .string(text)
        case .activate:
            if let action = args["action"]?.string { body["action"] = .string(action) }
        case .look, .back:
            break
        }
        if let target, let why = BackgroundPolicy.frontReason(op, type: target.element.type, container: target.container, enabled: target.element.enabled,
                                                             action: body["action"]?.string, actions: target.actions) {
            return Self.needsFront(op, bundle, why, sent: false)
        }
        if op != .look, let refusal = await backgroundApproval(op, bundle: bundle, target: target, text: body["text"]?.string, action: body["action"]?.string, session: session) {
            return refusal
        }
        guard !PhoneOperationCancellation.stopped, isBackgroundEnabled else { return Computer.stoppedResult }
        guard backgroundEpoch.value == session else { return Self.sessionEnded(op, bundle) }
        guard await gate.enter(waiting: config.busyWait) else {
            return ToolResult(text: "busy: another call is still running (\(gate.current ?? "a tool")). Nothing was sent. Call again in a moment.", jpeg: nil, isError: true)
        }
        defer { gate.leave() }
        guard !PhoneOperationCancellation.stopped, isBackgroundEnabled else { return Computer.stoppedResult }
        guard backgroundEpoch.value == session else { return Self.sessionEnded(op, bundle) }
        gate.current = "background: \(op.rawValue)"
        defer { gate.current = nil }
        let activity = ToolActivity(id: UUID().uuidString, name: Self.backgroundToolName,
                                    summary: op == .look ? "Read an app in the background" : "Act in an app in the background", started: Date())
        emit(.toolStarted(activity))
        let answer: JSON
        do {
            answer = try await computer.runner.raw("POST", "/poki/background", .object(body), timeout: 30, countsAsMiss: false)
        } catch {
            let output: ToolResult
            let failure = error as? RunnerError
            if let failure, failure.status == 404 || failure.code == "unknown command" {
                // No background route on this runner: this iPhone cannot do background steps.
                let detail = failure.code ?? "no_route"
                if backgroundEpoch.value == session { backgroundUnsupported.value = detail }
                output = Self.unavailable(bundle, detail: detail)
            } else if let failure, failure.delivery == .notSent {
                output = Self.notReadable(bundle, detail: failure.code ?? "not_sent")
            } else {
                // A look sends nothing to the app; an action may have reached it.
                output = op == .look ? Self.notReadable(bundle, detail: "no_answer")
                    : ToolResult(text: "needs_front: \(op.rawValue) was sent to \(bundle) but Poki got no answer, so whether it took effect is unknown. Call background look to check before anything else. Do not repeat it in the background.", jpeg: nil, isError: true)
            }
            emit(.toolFinished(activity, .failed("not answered"), ToolFacts(app: nil, thumbnail: nil)))
            return output
        }
        let value = answer["value"] ?? answer
        let current = backgroundEpoch.value == session
        if current, value["status"]?.string == "unavailable" { backgroundUnsupported.value = value["detail"]?.string ?? "no_session" }
        if !current {
            // The session ended while this was on its way: its numbers belong to no session.
        } else if let elements = value["elements"]?.array {
            var byRef: [Int: BackgroundTarget] = [:]
            for e in elements {
                guard let ref = e["ref"]?.int else { continue }
                let f = e["frame"]?.array?.compactMap(\.double) ?? []
                let element = Element(type: e["type"]?.string ?? "Other", label: e["label"]?.string, value: e["value"]?.string, identifier: e["id"]?.string,
                                      frame: f.count == 4 ? Rect(x: f[0], y: f[1], width: f[2], height: f[3]) : Rect(x: 0, y: 0, width: 0, height: 0),
                                      depth: 0, enabled: e["enabled"]?.bool ?? true, selected: e["selected"]?.bool ?? false)
                byRef[ref] = BackgroundTarget(element: element, container: e["in"]?.string, actions: e["actions"]?.array?.compactMap(\.string) ?? [])
            }
            backgroundLooks.update { $0[bundle] = byRef }
        } else if op != .look, value["status"]?.string != "needs_front" {
            // The app may have moved on in a way Poki did not read: the old numbers no longer hold. A
            // refused step changed nothing, so its look still holds.
            backgroundLooks.update { $0[bundle] = nil }
        }
        let output = Self.backgroundText(op: op, bundle: bundle, answer: value)
        emit(.toolFinished(activity, output.isError ? .failed(value["status"]?.string ?? "failed") : .done(value["status"]?.string ?? "done"), ToolFacts(app: nil, thumbnail: nil)))
        return output
    }

    /// The existing approval rules, as `do` applies them: a step they flag waits for the owner's OK.
    private func backgroundApproval(_ op: BackgroundPolicy.Op, bundle: String, target: BackgroundTarget?, text: String?, action: String?, session: Int) async -> ToolResult? {
        let app = Foreground(bundleID: bundle, name: nil)
        let all = backgroundLooks.value[bundle].map { look in look.keys.sorted().compactMap { look[$0]?.element } }
        var reason = config.rules.reason(touching: target?.element, typing: op == .set, app: app, secureOnScreen: false, in: all)
        if reason == nil, op == .activate, let action, let target {
            var named = target.element
            named.label = action
            reason = config.rules.reason(touching: named, typing: false, app: app, secureOnScreen: false, in: all)
        }
        if reason == nil, op == .activate, action == nil, config.sensitive.enabled, let element = target?.element,
           (element.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, (element.identifier ?? "").isEmpty {
            reason = "a tap on something with no readable text"
        }
        guard let reason else { return nil }
        approvals.withdrawPending()
        let name = target.flatMap { Computer.name(of: $0.element) }
        let summary: String
        switch op {
        case .activate: summary = "Tap “\(Computer.short(action ?? name ?? "something with no text", 28))”"
        case .set: summary = "Type “\(Computer.short(text ?? "", 32))”"
        case .scroll: summary = "Scroll"
        case .back, .look: summary = "Go back"
        }
        let approval = approvals.request(app: app.describe, summary: summary, reason: reason, scope: ApprovalScope(actions: "background:\(UUID().uuidString)"))
        backgroundApprovalID.value = approval.id
        defer { backgroundApprovalID.update { if $0 == approval.id { $0 = nil } } }
        // The approval belongs to the session that asked for it: once that session ends, it and the
        // step it covers are gone, whatever the owner answers.
        guard backgroundEpoch.value == session else {
            approvals.withdraw(id: approval.id)
            return Self.sessionEnded(op, bundle)
        }
        let decision = await approvals.wait(id: approval.id, seconds: config.approvalWait)
        guard backgroundEpoch.value == session else {
            approvals.withdraw(id: approval.id)
            return Self.sessionEnded(op, bundle)
        }
        switch decision {
        case .approved?:
            _ = approvals.consumeGrant(scope: approval.scope)
            return nil
        case .declined?:
            return ToolResult(text: "not_sent: the owner declined \(op.rawValue) in \(bundle) on the phone (\(reason)).", jpeg: nil, isError: true)
        case .expired?:
            return ToolResult(text: "not_sent: the approval for \(op.rawValue) in \(bundle) ended unanswered (\(reason)).", jpeg: nil, isError: true)
        case nil:
            approvals.withdraw(id: approval.id)
            return ToolResult(text: "not_sent: the approval for \(op.rawValue) in \(bundle) was not answered in time (\(reason)).", jpeg: nil, isError: true)
        }
    }

    static func needsFront(_ op: BackgroundPolicy.Op, _ bundle: String, _ why: String, sent: Bool) -> ToolResult {
        let what = sent ? "The app refused it, so nothing changed." : "Nothing was sent."
        return ToolResult(text: "needs_front: \(op.rawValue) cannot run with \(bundle) in the background (\(why)). \(what) Do this step with do {app: \"\(bundle)\", actions: [...]}, which brings the app forward. Do not retry it in the background.", jpeg: nil, isError: false)
    }

    /// This iPhone cannot do background steps: the request stops here, with no foreground fallback.
    static func unavailable(_ bundle: String, detail: String) -> ToolResult {
        ToolResult(text: "background_unavailable: background steps are not available on this iPhone yet (\(detail)). Nothing was sent to \(bundle). This background request stops here. Do not retry it in the background, and do not do it with look or do in its place. Tell the owner that this iPhone does not support Work in the Background yet.", jpeg: nil, isError: true)
    }

    /// The app's elements did not come this time: one more look, then the normal path.
    static func notReadable(_ bundle: String, detail: String) -> ToolResult {
        ToolResult(text: "error: \(bundle)'s elements were not read this time (\(detail)). Nothing was sent. Call background look again once; if it fails again, use look and do.", jpeg: nil, isError: true)
    }

    /// The background session that made this request ended before it was sent.
    static func sessionEnded(_ op: BackgroundPolicy.Op, _ bundle: String) -> ToolResult {
        ToolResult(text: "not_sent: the background session ended before \(op.rawValue) in \(bundle) was sent, so its approval and element numbers no longer hold. Nothing was sent. Do not repeat it in the background, and ask the owner before doing it another way.", jpeg: nil, isError: true)
    }

    /// The runner's answer as the model reads it.
    static func backgroundText(op: BackgroundPolicy.Op, bundle: String, answer: JSON) -> ToolResult {
        let detail = answer["detail"]?.string ?? ""
        switch answer["status"]?.string ?? "" {
        case "done":
            break
        case "needs_front":
            return needsFront(op, bundle, detail.isEmpty ? "the app did not take it" : detail, sent: answer["sent"]?.bool == true)
        case "unverified":
            return ToolResult(text: "needs_front: \(op.rawValue) was sent to \(bundle) but no change was read back. Call background look to check before anything else. If the step still needs doing, do it with do {app: \"\(bundle)\", actions: [...]}. Do not repeat it in the background.", jpeg: nil, isError: false)
        case "stale":
            return ToolResult(text: "error: the element changed since the last background look of \(bundle). Nothing was sent. Call background look again.", jpeg: nil, isError: true)
        case "not_seen":
            return ToolResult(text: "error: \(bundle) is not running, or Poki has not read it in front since its session began. Nothing was sent. Open it once with do {app: \"\(bundle)\", actions: []}, then background works.", jpeg: nil, isError: true)
        case "off":
            return ToolResult(text: "background_off: Work in the Background was turned off. Nothing was sent. Use look and do.", jpeg: nil, isError: true)
        case "stopped":
            return Computer.stoppedResult
        case "unavailable":
            return unavailable(bundle, detail: detail.isEmpty ? "no_session" : detail)
        case "not_readable":
            return notReadable(bundle, detail: detail)
        default:
            return ToolResult(text: "error: the background answer was not understood. Nothing more was sent. Use look and do.", jpeg: nil, isError: true)
        }
        var lines: [String] = []
        let elements = answer["elements"]?.array ?? []
        if op == .look {
            lines.append("background look: \(bundle), \(elements.count) elements on its screen. It stays behind the app in front.")
        } else {
            lines.append("done_in_background: \(op.rawValue) took effect in \(bundle), read back from the app.")
        }
        if elements.isEmpty { lines.append("no elements: the app has no window to read in the background yet. Bring it forward once with do {app: \"\(bundle)\", actions: []}.") }
        for e in elements {
            let ref = Int(e["ref"]?.double ?? -1)
            var label = e["label"]?.string ?? ""
            if label.isEmpty { label = e["id"]?.string ?? "" }
            if let value = e["value"]?.string, !value.isEmpty { label += " = \(value)" }
            let frame = e["frame"]?.array?.compactMap { $0.double.map { Int($0) } } ?? []
            var line = "[\(ref)] \(e["type"]?.string ?? "Other") \"\(label)\""
            if frame.count == 4 { line += " [\(frame.map(String.init).joined(separator: ","))]" }
            if e["selected"]?.bool == true { line += " selected" }
            if e["enabled"]?.bool == false { line += " disabled" }
            if let actions = e["actions"]?.array?.compactMap(\.string), !actions.isEmpty { line += " actions: \(actions.joined(separator: ", "))" }
            if let container = e["in"]?.string { line += " in \(container)" }
            lines.append(line)
        }
        return ToolResult(text: lines.joined(separator: "\n"), jpeg: nil, isError: false)
    }
}

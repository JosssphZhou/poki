import Foundation
import PokiCore

/// Background Lab's phone side: POST /poki/background, served on InProcessWDA's worker queue. PokiCore
/// has already applied the policy and the approvals; this side checks them again against a fresh read
/// of the app, dispatches one semantic accessibility action, and reads the app back to verify it.
/// Answers carry a status: done, needs_front, unverified, stale, not_seen, unavailable, off or stopped.
enum BackgroundRoute {
    static func answer(_ body: JSON?, lab: BackgroundLabSwitch = .shared) -> JSON {
        // The session that made the request, as PokiCore read it then: once it has ended, nothing runs.
        let session = body?["session"]?.int ?? lab.session
        guard lab.isOn else { return ["status": "off"] }
        guard lab.session == session else { return ["status": "stopped"] }
        guard let op = body?["op"]?.string.flatMap(BackgroundPolicy.Op.init(rawValue:)),
              let bundle = body?["bundle"]?.string, !bundle.isEmpty else { return ["status": "invalid"] }
        let started = ProcessInfo.processInfo.systemUptime
        let result = answer(op, bundle: bundle, body: body, lab: lab, session: session)
        let status = result["status"]?.string ?? "?"
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        // The op and its outcome only: never the app's labels, values or what was typed.
        Task { @MainActor in
            AppLog.shared.add("background", "\(op.rawValue) \(status) \(ms) ms")
            switch status {
            case "done", "needs_front", "unverified": BackgroundLab.shared.served(bundle)
            case "unavailable": BackgroundLab.shared.markUnavailable()
            default: break
            }
        }
        return result
    }

    private static func answer(_ op: BackgroundPolicy.Op, bundle: String, body: JSON?, lab: BackgroundLabSwitch, session: Int) -> JSON {
        let bg = PKBackground.shared()
        var code: NSString?
        guard let before = bg.elements(of: bundle, code: &code) else {
            return failure((code as String?) ?? "session:no_session")
        }
        if op == .look { return done(before) }
        var target: PKBackgroundElement?
        if op != .back {
            guard let ref = body?["ref"]?.int, before.indices.contains(ref) else { return ["status": "stale"] }
            let element = before[ref]
            let expect = body?["expect"]
            guard typeName(element.type) == expect?["type"]?.string, element.label == (expect?["label"]?.string ?? ""),
                  element.identifier == (expect?["identifier"]?.string ?? "") else { return ["status": "stale"] }
            if let why = BackgroundPolicy.frontReason(op, type: typeName(element.type), container: containerName(element.container),
                                                      enabled: element.enabled, action: body?["action"]?.string, actions: element.actions) {
                return ["status": "needs_front", "detail": .string(why)]
            }
            target = element
        }
        let text = body?["text"]?.string
        if op == .set, text == nil { return ["status": "invalid"] }
        // Stop or the switch going off since this step began: nothing is dispatched.
        guard lab.isOn, lab.session == session else { return ["status": "stopped"] }
        let outcome: PKBackgroundOutcome
        switch op {
        case .back:
            guard let bar = before.first(where: { $0.type == 21 && $0.container == 0 }) else {
                return ["status": "needs_front", "detail": "no navigation bar to go back on"]
            }
            outcome = bg.back(bar)
        case .scroll:
            outcome = bg.scroll(target!, direction: body?["direction"]?.string == "up" ? -1 : 1)
        case .set:
            outcome = bg.setValue(text!, of: target!)
        case .activate:
            outcome = bg.activate(target!, action: body?["action"]?.string)
        case .look:
            return done(before)
        }
        guard outcome.accepted else {
            if PKBackground.isUnsupportedCode(outcome.failure) { return ["status": "unavailable", "detail": .string(outcome.failure ?? "")] }
            return ["status": "needs_front", "sent": true, "detail": .string("the app refused the accessibility action, \(outcome.failure ?? "refused")")]
        }
        // A push, pop or presentation in a background app waits for a layout pass: two, with time for
        // the transition between them.
        if op == .activate || op == .back {
            bg.layoutPass(bundle); usleep(700_000); bg.layoutPass(bundle)
        } else {
            usleep(300_000)
        }
        guard let after = bg.elements(of: bundle, code: &code) else { return ["status": "unverified"] }
        let verified: Bool
        if op == .set, let target, let text {
            verified = after.contains { $0.type == target.type && $0.frame == target.frame && $0.value == text }
        } else {
            verified = digest(before) != digest(after)
        }
        return verified ? done(after) : ["status": "unverified"]
    }

    /// A session that cannot serve background reads, or lacks an API they need, is this iPhone saying
    /// no: not available yet, and the request stops. A tree that did not come this time is only not
    /// readable now.
    static func failure(_ code: String) -> JSON {
        if code == "not_seen" { return ["status": "not_seen"] }
        let detail = JSON.string(String(code.prefix(80)))
        if code.hasPrefix("session:") || PKBackground.isUnsupportedCode(code) { return ["status": "unavailable", "detail": detail] }
        return ["status": "not_readable", "detail": detail]
    }

    /// The elements the app shows on its screen, at most `limit` of them: a long list's rows below the
    /// screen are left out (their numbers stay as they are).
    static func done(_ elements: [PKBackgroundElement], limit: Int = 400) -> JSON {
        let screen = elements.first?.frame ?? .null
        let shown = elements.lazy.filter { screen.isNull || screen.isEmpty || $0.index == 0 || $0.frame.intersects(screen) }.compactMap(json)
        let listed = Array(shown.prefix(limit))
        return ["status": "done", "elements": .array(listed), "total": .number(Double(elements.count))]
    }

    static func json(_ e: PKBackgroundElement) -> JSON? {
        // Empty containers say nothing the model can act on; their numbers stay as they are.
        let actionable: Set<UInt> = [9, 21, 26, 32, 45, 46, 49, 50, 52, 75]
        if e.label.isEmpty, e.value.isEmpty, e.identifier.isEmpty, e.actions.isEmpty, !actionable.contains(e.type) { return nil }
        var o: [String: JSON] = [
            "ref": .number(Double(e.index)), "type": .string(typeName(e.type)), "label": .string(e.label),
            "frame": .array([e.frame.origin.x, e.frame.origin.y, e.frame.size.width, e.frame.size.height].map { .number(Double($0.rounded())) }),
        ]
        if !e.identifier.isEmpty { o["id"] = .string(e.identifier) }
        if !e.value.isEmpty { o["value"] = .string(e.value) }
        if e.selected { o["selected"] = true }
        if !e.enabled { o["enabled"] = false }
        if !e.actions.isEmpty { o["actions"] = .array(e.actions.map(JSON.string)) }
        if let container = containerName(e.container) { o["in"] = .string(container) }
        return .object(o)
    }

    static func digest(_ elements: [PKBackgroundElement]) -> String {
        elements.map { "\($0.type)|\($0.label)|\($0.value)|\($0.selected)|\(Int($0.frame.origin.x))|\(Int($0.frame.origin.y))" }.joined(separator: "\n")
    }

    static func containerName(_ type: UInt) -> String? { type == 0 ? nil : typeName(type) }

    /// XCUIElementType's names, by number.
    static func typeName(_ type: UInt) -> String {
        let names = ["Any", "Other", "Application", "Group", "Window", "Sheet", "Drawer", "Alert", "Dialog", "Button", "RadioButton", "RadioGroup",
                     "CheckBox", "DisclosureTriangle", "PopUpButton", "ComboBox", "MenuButton", "ToolbarButton", "Popover", "Keyboard", "Key",
                     "NavigationBar", "TabBar", "TabGroup", "Toolbar", "StatusBar", "Table", "TableRow", "TableColumn", "Outline", "OutlineRow",
                     "Browser", "CollectionView", "Slider", "PageIndicator", "ProgressIndicator", "ActivityIndicator", "SegmentedControl", "Picker",
                     "PickerWheel", "Switch", "Toggle", "Link", "Image", "Icon", "SearchField", "ScrollView", "ScrollBar", "StaticText", "TextField",
                     "SecureTextField", "DatePicker", "TextView", "Menu", "MenuItem", "MenuBar", "MenuBarItem", "Map", "WebView", "IncrementArrow",
                     "DecrementArrow", "Timeline", "RatingIndicator", "ValueIndicator", "SplitGroup", "Splitter", "RelevanceIndicator", "ColorWell",
                     "HelpTag", "Matte", "DockItem", "Ruler", "RulerMarker", "Grid", "LevelIndicator", "Cell", "LayoutArea", "LayoutItem", "Handle",
                     "Stepper", "Tab", "TouchBar", "StatusItem"]
        return Int(type) < names.count ? names[Int(type)] : "Other"
    }
}

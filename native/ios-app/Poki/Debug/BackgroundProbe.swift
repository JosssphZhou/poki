#if DEBUG
import Foundation
import UIKit

// Debug builds only: `-pokiInProcess background -pokiProbeApp BUNDLE` runs Background Lab's tool through
// PokiCore as the in-app chat would, against the background fixture (AXFixture in
// experiments/background-ax-probe). The fixture is opened and moved one screen in with do, Settings is
// put in front, and the background steps go to the fixture while Settings stays in front. The probe
// turns Work in the Background on for its run and puts the switch back afterwards. Results go to
// Documents/inprocess-probe.json, one entry per step; "verify" entries carry PASS or FAIL.
extension InProcessProbe {
    func backgroundCycle(model: AppModel, app bundle: String) async {
        guard begin("Background Lab through PokiCore") else { return }
        defer { end() }
        guard await prepare() else { return }
        model.inProcessReadyForProbe()
        let lab = BackgroundLab.shared
        let wasOn = lab.isOn
        lab.set(true)
        defer { lab.set(wasOn) }
        let task = UIApplication.shared.beginBackgroundTask(withName: "Background Lab probe")
        defer { UIApplication.shared.endBackgroundTask(task) }
        func call(_ label: String, _ name: String, _ arguments: String) async -> String {
            let t = ProcessInfo.processInfo.systemUptime
            let result = await model.phoneToolWithPicture(name, arguments: arguments)
            let head = result.text.split(separator: "\n").prefix(2).joined(separator: " | ")
            note("\(label): \(result.isError ? "failed" : "ok") \(head.prefix(240))",
                 ["step": "tool", "label": label, "tool": name, "error": result.isError, "seconds": ProcessInfo.processInfo.systemUptime - t, "text": String(result.text.prefix(6000))])
            return result.text
        }
        func front() async -> String {
            let info = await withCheckedContinuation { (c: CheckedContinuation<[String: Any], Never>) in queue.async { c.resume(returning: PKInProcess.shared().frontApp()) } }
            return info["bundleId"] as? String ?? "?"
        }
        /// The number of the first element whose line holds `text`, from a background answer.
        func ref(_ text: String, in answer: String) -> Int? {
            for line in answer.split(separator: "\n") where line.contains(text) {
                if line.hasPrefix("["), let close = line.firstIndex(of: "]"), let n = Int(line[line.index(after: line.startIndex)..<close]) { return n }
            }
            return nil
        }

        _ = await call("look first", "look", "{}")
        _ = await call("open the app", "do", "{\"app\":\"\(bundle)\",\"intent\":\"Open the fixture\",\"actions\":[{\"launch\":\"\(bundle)\"},{\"wait_until\":{\"text\":\"Push level 2\",\"ms\":5000}}]}")
        _ = await call("tap Push level 2", "do", "{\"intent\":\"Open level 2\",\"actions\":[{\"path\":{\"goal\":\"open level 2\",\"steps\":[{\"tap\":\"Push level 2\"}],\"expect\":[\"Activate push\"]}}]}")
        func putSettingsInFront() async {
            _ = await call("Settings in front", "do", "{\"app\":false,\"intent\":\"Put Settings in front\",\"actions\":[{\"launch\":\"com.apple.Preferences\"},{\"wait\":1500}]}")
        }
        await putSettingsInFront()
        // Every background step must run with Settings in front: with the fixture (or anything else) in
        // front, a step would not be a background step at all, so the probe stops there and fails.
        let settings = "com.apple.Preferences"
        let settled = await front()
        note("the app in front before the background steps: \(settled)", ["step": "front_before", "bundle": settled])
        guard settled == settings else {
            note("Settings is not in front before the background steps (\(settled)): FAIL", ["step": "verify", "what": "Settings in front before the background steps", "pass": false, "answer": settled])
            lab.end()
            return
        }

        var jumps = 0
        func bg(_ label: String, _ args: String) async -> String {
            let text = await call(label, "background", "{\"app\":\"\(bundle)\",\(args)}")
            let now = await front()
            if now != settings { jumps += 1 }
            note("after \(label): front app \(now)", ["step": "front_check", "label": label, "bundle": now, "jumped": now != settings])
            return text
        }
        func verdict(_ step: String, _ ok: Bool, _ text: String) { note("\(step): \(ok ? "PASS" : "FAIL")", ["step": "verify", "what": step, "pass": ok, "answer": String(text.prefix(400))]) }

        // 1. A read, then back from a screen reached in front.
        let look = await bg("background look", "\"op\":\"look\"")
        verdict("look reads Level 2 with Settings in front", look.hasPrefix("background look") && look.contains("\"Level 2\""), look)
        let back = await bg("background back", "\"op\":\"back\"")
        verdict("back returns to Controls, read back", back.hasPrefix("done_in_background") && back.contains("Plain button"), back)
        let controls = back.contains("Plain button") ? back : await bg("background look at Controls", "\"op\":\"look\"")
        // 2. Text, scroll, and a control that only takes a touch.
        if let field = ref("TextField", in: controls) {
            let set = await bg("background set the field", "\"op\":\"set\",\"ref\":\(field),\"text\":\"typed in the background\"")
            verdict("set text, read back", set.hasPrefix("done_in_background") && set.contains("typed in the background"), set)
        } else { verdict("set text (no field found)", false, controls) }
        if let table = ref("Table", in: controls) {
            let scrolled = await bg("background scroll the table", "\"op\":\"scroll\",\"ref\":\(table),\"direction\":\"down\"")
            verdict("scroll moves the table, read back", scrolled.hasPrefix("done_in_background"), scrolled)
        } else { verdict("scroll (no table found)", false, controls) }
        let current = await bg("background look after scroll", "\"op\":\"look\"")
        if let plain = ref("Plain button", in: current) {
            let pressed = await bg("background activate Plain button", "\"op\":\"activate\",\"ref\":\(plain)")
            verdict("plain UIButton answers needs_front", pressed.hasPrefix("needs_front"), pressed)
        } else { verdict("plain button (not found)", false, current) }
        let tapped = await bg("background tap by point", "\"op\":\"tap\",\"ref\":1")
        verdict("a tap op is refused before sending", tapped.contains("Nothing was sent"), tapped)
        // 3. A SwiftUI-style control with an accessibility action opens the next screen.
        _ = await call("open Level 2 in front", "do", "{\"app\":\"\(bundle)\",\"intent\":\"Open level 2\",\"actions\":[{\"path\":{\"goal\":\"open level 2\",\"steps\":[{\"tap\":\"Push level 2\"}],\"expect\":[\"Activate push\"]}}]}")
        await putSettingsInFront()
        let refronted = await front()
        verdict("Settings back in front before the next background steps", refronted == settings, refronted)
        if refronted != settings { jumps += 1 }
        let level2 = await bg("background look at Level 2", "\"op\":\"look\"")
        if let n = ref("Activate push", in: level2) {
            let pushed = await bg("background activate Activate push", "\"op\":\"activate\",\"ref\":\(n)")
            verdict("activate opens Level 3, read back", pushed.hasPrefix("done_in_background") && pushed.contains("\"Level 3\""), pushed)
        } else { verdict("activate (no Activate push found)", false, level2) }
        note("foreground jumps during background steps: \(jumps)", ["step": "jumps", "count": jumps])
        verdict("Settings stayed in front through every background step", jumps == 0, "\(jumps)")
        // 4. Ending the session and turning the switch off.
        let again = await bg("background look before end", "\"op\":\"look\"")
        let any = ref("Button", in: again) ?? 1
        lab.end()
        let ended = await bg("background activate after end", "\"op\":\"activate\",\"ref\":\(any)")
        verdict("after End Background Session the old numbers are refused", ended.contains("not in the latest background look"), ended)
        lab.set(false)
        let off = await bg("background look with the switch off", "\"op\":\"look\"")
        verdict("switch off refuses with nothing sent", off.hasPrefix("background_off"), off)
        _ = await call("let go", "do", "{\"app\":false,\"actions\":[]}")
        note("background probe done", ["step": "done", "jumps": jumps])
    }
}
#endif

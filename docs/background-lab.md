# Background Lab

Background Lab lets the in-app chat read an app that is open behind the one in front, and take a small, allowlisted set of steps in it without bringing it forward. It is off by default.

**Unproven on a physical iPhone.** Every result below comes from the iOS Simulator. The in-app route uses the testmanagerd session that Poki already opens in-process (`PKInProcess`). Earlier XCTest-runner probes on an iPhone 17 Pro read and operated background apps through testmanagerd, but they did not run inside Poki. The two earlier attempts to run an in-app Lab build on the phone never reached the safety gate. When this iPhone's session cannot serve a background read, or lacks the snapshot or action API that background steps use (`no_element_api`, `snapshot_api_unavailable`, `action_api_unavailable`), the tool answers `background_unavailable` and Settings shows "Not available on this iPhone yet". That request stops there. It is not retried, and the model is told not to do it with `look` or `do` instead. The rest of the session answers the same way without sending anything, until the session ends. A read that only failed this time (`not_readable`) is still tried once more, and a control that needs the app in front still answers `needs_front`.

## The switch

Settings › Advanced › Testing Options › Lab › **Work in the Background**.

- It is off on a fresh install, after a reinstall and after a restore from a backup. The switch is a marker file in Application Support that is excluded from backups and is not in SettingsVault or UserDefaults.
- Turning it off ends the session at once. The tool is no longer declared to the model, PokiCore forgets every background look, and a step already on its way sends nothing.
- While a session is active, the section shows the app in use and an **End Background Session** button.

## The tool

`background {op, app, ref?, direction?, text?, action?}`

| op | What it does | Verified by |
| --- | --- | --- |
| `look` | Lists the app's on-screen elements: number, type, label = value, frame, accessibility actions, and the container (`in TabBar` and the like). It returns no screenshot. | – |
| `scroll` | Runs the element's accessibility page down or page up. | The tree changed |
| `back` | Runs accessibility escape on the navigation bar, then a layout pass. | The tree changed |
| `set` | Sets a text field's value through the accessibility value attribute. The value is never submitted. | The same field reads the new value |
| `activate` | Runs the control's own accessibility activate, or one of its named accessibility actions from `look`. | The tree changed |

Every action answers one of these:

- `done_in_background`: the change was read back from the app.
- `needs_front`: the step was not done in the background. The model takes the normal foreground path, `do {app, actions}`, and never repeats the step in the background.
- `needs_front` with "no change was read back": the step was sent but its effect was not seen. The model looks again before anything else.

There are no coordinate taps, no `-[AXElement press]` or VoiceOver-style fallback, no key events and no replay.

## What answers needs_front

These answer `needs_front` before anything is sent:

- Controls inside a tab bar, a menu, a menu bar, the keyboard or a web view.
- Activating a cell, row, tab, menu item, menu button, pop-up button, link, key, stepper, slider, picker or date picker. A cell's own named accessibility actions, such as swipe actions and More Info, are allowed.
- Setting a password field, or setting the value of anything other than a text field, search field or text view.
- Disabled controls.

When the app refuses the accessibility action, the answer is `needs_front` with nothing changed. This happens with a plain UIButton or a UISwitch, for example.

## Simulator results

iPhone 17 Pro Simulator, iOS 27.3, AXFixture (`experiments/background-ax-probe`), with Settings in front throughout. Run with `-pokiInProcess background` in a Debug build.

| Step | Result |
| --- | --- |
| look at Level 2 | Read, 15 elements, 0.7 s |
| back to Controls | done_in_background, read back |
| set a text field | done_in_background, value read back |
| scroll a table | done_in_background, read back |
| activate a plain UIButton | needs_front, the app refused the action |
| an op named tap | refused, nothing sent |
| activate a SwiftUI-style button with an accessibility action | done_in_background, Level 3 read back |
| after End Background Session | the old element numbers were refused |
| with the switch off | background_off, nothing sent |

Foreground app changes during the background steps: 0.

## Safety

- **Approvals.** A step that the existing rules flag waits for the owner's approval on the card, the Live Activity and the notification before anything is sent. This covers payments, deletions, calls, messages, guarded apps and controls with no readable text.
- **Indicator.** Each step shows on the Live Activity ("Read an app in the background", "Act in an app in the background"). Settings shows the app in use.
- **Stop.** Stop, Turn Off, End Background Session, a task ending and the switch going off all end the session. Every later action needs a new look.
- **Session binding.** Each request carries the session that made it. When that session ends, an approval it is still waiting on is withdrawn, and approving it afterwards sends nothing. The phone also refuses a request whose session has ended.
- **Outside agents.** The tool is never listed over Poki MCP. A `tools/call` for it gets the same answer as any tool that does not exist. A task an outside agent hands to Poki through `ask_poki` does not get the tool either, so only the owner's own chat can use it.
- **Logs.** The app log records the op, its status and its duration. It never records labels, values or typed text.

## First iPhone check

The owner must approve this check before anyone runs it. Use the one approved iPhone and a Debug build from this branch.

1. Install the build and AXFixture. Open Poki, then check that Settings › Advanced › Testing Options › Lab shows Work in the Background off.
2. Connect an outside MCP client. Check that `tools/list` does not list `background`.
3. Open AXFixture once from Poki's chat, for example "open AXFixture". Then put Settings in front yourself.
4. Turn on Work in the Background. In the chat, ask Poki to read AXFixture in the background.
   - If the answer is "not available on this iPhone yet", stop. That result is the finding.
5. Ask for one background back and one text field value. Watch that Settings stays in front and the Live Activity shows the step.
6. Press Stop. Ask for another background step and check that it is refused. Turn the switch off, reopen Poki, and check that the switch is still off and nothing runs.

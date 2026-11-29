# Background Hold owner lifetime

The Background Hold diagnostic is owned by the Testing Options view. Starting it
registers notification observers and a repeating heartbeat timer. Releasing that
owner previously left the timer registered with the run loop, even though its
weakly captured owner was gone.

## Regression

`HoldLifecycleTests` runs in the iOS app host. It uses a real Foundation scheduled
timer and a unique temporary log file, with connection creation disabled so it
does not contact a device or server. The experiment remains `none`.

- Before the fix, releasing the owner failed the timer-invalidated assertion;
  the explicit Stop control passed (two tests, one failure).
- With the main-actor-isolated deinitializer calling the existing `stop()`, both
  tests passed on an iPhone Simulator running iOS 27.3.

The deinitializer reuses the existing cleanup for the connection, timer,
background task, audio engine, location manager and notification observers.
It does not stop a hold merely because the app enters the background.

## Scope

No view layout or visible controls changed. The regression verifies owner and
timer lifetime, not real TCP traffic, background suspension, audio playback or
location behavior on a physical iPhone.

The repository's full Node suite on the same baseline reported 408 tests:
402 passed, three failed and three skipped. The three failures are the existing
Codex Voice host-build fixture, notification decision fixture and update-finish
recovery fixture, addressed separately in PRs #829, #831 and #850. No Node source
is changed by this fix.

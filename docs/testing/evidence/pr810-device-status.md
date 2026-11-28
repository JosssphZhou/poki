# Background refresh device acceptance status

The following retained observations do **not** establish natural delivery or successful capture recovery.

| UTC timestamp (2026-11-28) | Recorded event |
| --- | --- |
| 06:21:17 | Controlled cold launch, Screen History enabled and session keeper off; callback registered. |
| 06:21:19 | Background state; test request submitted with earliest date 06:22:19. |
| 06:36:50 | Second controlled launch, both consumers off; new test request submitted with earliest date 06:37:50. |

No natural scheduler callback was recorded in the retained observation windows. The collector could not establish its local connection, so capture recovery was not demonstrated. An earliest date is not a delivery deadline.

These observations used an independent development app on a physical iPhone 16 Pro running iOS 27.3, local DEBUG-only instrumentation, and no attached debugger during observation. The process launch was initiated using devicectl and is not natural delivery. Previously debugger-triggered callback runs are separate limited evidence. The probe was removed and its requests cancelled afterward; the existing Poki app was retained.

Outstanding acceptance gates:

- Natural iOS delivery of the scheduled callback without a debugger, with timestamped callback output.
- Screen History actually resuming capture after delivery, with timestamped capture output.

The device is currently unavailable to the host. Simulator and unit results cannot close these two gates.

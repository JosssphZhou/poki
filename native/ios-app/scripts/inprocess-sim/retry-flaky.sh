#!/bin/bash
# retry-flaky.sh COMMAND...: reruns a simulator command once for a known transient refusal.
# The command must create and clean up its own simulator on each attempt. Those refusals:
# the XCTest session does not open in time (session_timeout),
# the just-launched fixture's accessibility server is not up (kAXErrorServerNotFound), the display
# changes during the first picture, the cold accessibility lookup times out (front_app_unresponsive),
# the fixture is not in front yet, or CoreSimulator shut down before app installation.
# Any other failure, or the same failure twice, fails the step.
set -uo pipefail
LOG="$(mktemp "${TMPDIR:-/tmp}/poki-check-log.XXXXXX")"
trap 'rm -f "$LOG"' EXIT
FLAKES="session_timeout|kAXErrorServerNotFound|display_changed_during_screenshot|front_app_unresponsive|front app: \\{'bundleId': 'local\\.poki\\.inprocess-check'|Unable to lookup in current state: Shutdown"
status=0
for attempt in 1 2; do
  "$@" 2>&1 | tee "$LOG"
  status=${PIPESTATUS[0]}
  [ "$status" -eq 0 ] && exit 0
  grep -q -E "$FLAKES" "$LOG" || exit "$status"
  [ "$attempt" -eq 1 ] && echo "::warning::the simulator refused transiently ($(grep -o -m1 -E "$FLAKES" "$LOG")); running the check again on a new simulator"
done
exit "$status"

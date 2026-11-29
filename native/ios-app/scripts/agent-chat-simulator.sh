#!/bin/bash
# Creates and installs one simulator. A failed attempt owns its cleanup;
# only a successful installation publishes the simulator for the following steps.
set -euo pipefail
RUNTIME="$1"
TYPE="$2"
APP="$3"
NAME="${4:-poki-agent-chat}"
: "${GITHUB_ENV:?GITHUB_ENV must name the workflow environment file}"

UDID="$(xcrun simctl create "$NAME" "$TYPE" "$RUNTIME")"
cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
    xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
  fi
  return "$status"
}
trap cleanup EXIT
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
printf 'UDID=%s\n' "$UDID" >> "$GITHUB_ENV"

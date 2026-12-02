#!/bin/bash
set -euo pipefail

if (( $# < 2 )); then
  echo "Usage: $0 <result-bundle-name> <test-selector> [...]" >&2
  exit 2
fi
bundle=$1
shift
log="build/tests-$bundle.log"
export TEST_RUNNER_POKI_SIMULATOR_DEVELOPER_DIR="$(xcode-select -p)/Platforms/iPhoneSimulator.platform/Developer"

status=0
xcodebuild test-without-building \
  -project native/ios-app/Poki.xcodeproj -scheme Poki -configuration Debug \
  -destination "id=$UDID" -destination-timeout 60 -derivedDataPath build/sim \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
  -resultBundlePath "build/$bundle.xcresult" -testLanguage en -testRegion US "$@" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  2>&1 | tee "$log" | grep --line-buffered -E 'Test Case|Test Suite|error:|Executed|\*\* TEST' || status=$?

if [[ $status -ne 0 ]] || ! grep -Eq "^Test Suite '(All|Selected) tests' passed at " "$log" \
  || ! grep -Eq 'Executed [1-9][0-9]* tests?,' "$log"; then
  echo "$bundle did not report success (exit $status)."
  grep -E 'error:|failed \(' "$log" | tail -80 || true
  tail -80 "$log"
  exit 1
fi

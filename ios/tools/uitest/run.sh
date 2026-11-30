#!/bin/sh
# run.sh build                     build the test bundle (once)
# run.sh <Test> <name> [button]    run one test (LockAndShoot, Island, Tap, Dump) against the booted simulator;
#                                  needs HV_BUNDLE (the app's bundle id) and HV_SIM (the simulator id) in the environment.
# Output (screenshots) goes to $HV_SHOTS, default ~/Library/Caches/herdr-voice-monorepo-build/shots3.
C=$HOME/Library/Caches/herdr-voice-monorepo-build; D="$(cd "$(dirname "$0")" && pwd)"
SHOTS=${HV_SHOTS:-$C/shots3}; mkdir -p "$SHOTS"
if [ "$1" = build ]; then
  xcodebuild -project "$D/LockTests.xcodeproj" -scheme LockTests -destination "platform=iOS Simulator,id=$HV_SIM" \
    -derivedDataPath $C/uitest-dd build-for-testing > $C/uitest-build.log 2>&1; echo rc=$?; grep -E "error:|TEST BUILD" $C/uitest-build.log | head; exit
fi
T=$1; N=$2; BTN=${3:-Stop}
TEST_RUNNER_HV_SHOTS="$SHOTS" TEST_RUNNER_HV_NAME="$N" TEST_RUNNER_HV_BUTTON="$BTN" TEST_RUNNER_HV_LABEL="${HV_LABEL:-}" TEST_RUNNER_HV_LABEL2="${HV_LABEL2:-}" \
  xcodebuild -project "$D/LockTests.xcodeproj" -scheme LockTests -destination "platform=iOS Simulator,id=$HV_SIM" \
  -derivedDataPath $C/uitest-dd test-without-building -only-testing:LockTests/LockTests/test$T > $C/uitest-run.log 2>&1
grep -E "error:|Test Case.*(passed|failed)|TEST EXECUTE" $C/uitest-run.log | head -5

# Lock-screen checks (simulator)

The simulator has no lock button on the command line, and a Live Activity can only be tapped from
outside the app. This throwaway UI-test bundle does both through the home screen process
(`com.apple.springboard`): lock the phone, photograph the lock screen and the Dynamic Island, and tap the
Live Activity's buttons. It holds no app code and no identifiers: the app's bundle id and the output folder
come from the environment (`TEST_RUNNER_HV_BUNDLE`, `TEST_RUNNER_HV_SHOTS`).

Run it with `tools/uitest/run.sh <step>` (see the script); build output goes under the cache folder.

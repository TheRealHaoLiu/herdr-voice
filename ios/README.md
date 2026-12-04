# Herdr Voice for iPhone

An iPhone app that talks to coding agents running on a machine you reach over SSH. It speaks what
an agent says, listens for your reply, and sends it back, through the host commands in `../host/`.

This copy was moved here unchanged from a standalone project. It will be slimmed down and rewired
against [`../CONTRACT.md`](../CONTRACT.md), so expect parts of it to go.

## Layout

- `App/` the Xcode project (`App/HerdrVoice.xcodeproj`) and the app and widget sources
- `Core/` a Swift package with the logic, the SSH client and the tests
- `tools/` the test bed, the app check and the UI tests
- `tour.md` the script of the guided tour, shipped inside the app

The app installs, on each machine it connects to, `say`, `hear`, `instruction` and the program
descriptions from `../host/` and `../programs/`, and `tour.md`. Every message goes through that
machine's `hear`, which tidies spoken words, adds the `[voice]` tag and the standing instruction,
records the person's words, and answers permission prompts with the program's own keys. The files in
`Core/Sources/HerdrVoiceCore/Resources/` are symlinks to them, so each file has one copy.

## Build

Copy `App/Local.xcconfig.example` to `App/Local.xcconfig` (it is git-ignored) and fill in your
team and a bundle identifier of your own. Open `App/HerdrVoice.xcodeproj` and build the
`HerdrVoice` scheme. For a simulator build without signing:

    xcodebuild -project ios/App/HerdrVoice.xcodeproj -scheme HerdrVoice -sdk iphonesimulator \
      -derivedDataPath "$HOME/Library/Caches/herdr-voice-build/dd" \
      CODE_SIGNING_ALLOWED=NO build
    sh ios/tools/check-app.sh <the built HerdrVoice.app>

## Test

Logic tests, no network:

    cd ios/Core && swift test --scratch-path "$HOME/Library/Caches/herdr-voice-build/core-build" \
      --filter LogicTests

The full run, which also starts an isolated herdr-core and a loopback SSH server (port 22832)
under `~/Library/Caches/herdr-voice-build/` and stops them again:

    sh ios/tools/testbed/run-tests.sh

The calls to a herdr-voice server (`Core/Sources/HerdrVoiceCore/VoiceServer.swift`, the client mode's side of the
phone; it follows the Android app's `android/client/.../Server.kt` call for call) are tested against the real
server of this repository, started beside the test bed by `android/tools/testbed-server.sh` (loopback only, port
28443, a throwaway key and certificate under the bed's folder; it asks for approval of every pairing and the tests
play the person who answers). `run-tests.sh` stops it with the bed. Only those tests:

    sh ios/tools/testbed/run-tests.sh --filter VoiceServer

## To look into

- **Transcription on the phone is noticeably worse than on the Android device** (reported 2 December 2026: about
  eight in ten of what the Android app gets right). Both use the same model, Parakeet TDT 0.6B v2: here through
  FluidAudio, there through sherpa-onnx (int8). So the model is not the difference. Not yet looked at: which
  microphone the recording came from (the phone's own, or a headset's hands-free microphone through the call way,
  which is narrow-band), the sample rate conversion, and FluidAudio's version of the model against sherpa-onnx's.

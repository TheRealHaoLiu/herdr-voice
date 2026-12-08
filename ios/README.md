# Herdr Voice for iPhone

An iPhone app that talks to coding agents running on a machine you reach over SSH. It speaks what
an agent says, listens for your reply, and sends it back, through the host commands in `../host/`.

This copy was moved here unchanged from a standalone project. It will be slimmed down and rewired
against [`../CONTRACT.md`](../CONTRACT.md), so expect parts of it to go.

## Two modes

As the Android app (`../android`), the app works in one of two modes, chosen at the top of Settings:

- **By itself** (the app as it was): SSH to each machine, speech turned into text on the phone.
- **Through a server**: the phone is a client of a herdr-voice server (`../server`), as that server's web page is
  (`App/HerdrVoice/ClientModel.swift` and `ClientViews.swift`, following the Android app's `ClientModel.kt`). It pairs
  by the link the Mac shows as a code (Connect a Device… in the Mac helper): scanned with the camera in the app, or
  pasted. The phone then says "Waiting for approval on the Mac…" until the person allows it there. The key the server
  gives this phone and the server's certificate authority are kept in the Keychain (this device only). From then on
  the server lists the agents, says which lines this phone reads aloud, transcribes what is said and judges it; the
  phone records, shows and plays. A line is read in the server's voice when its speech worker runs and that voice is
  chosen, else in the phone's own. The words shown while talking are made on the phone when its hearing model is
  loaded, for showing only. Permission requests show Allow and Deny, a working agent shows Stop, a message can be
  typed, and a thread's line is tapped to hear it again. Mute, announcements and the pin are the mode's own
  settings. Leaving the mode tells the server (`POST /api/leave`), and every machine's SSH connection is closed
  while the client mode is in use (and opened again on return).

  Not there yet in this mode: notifications, the Live Activity and the headset button; starting a session; pictures;
  more than one server. In the background the connection lasts only while the app holds its audio session (as in the
  other mode).

  Tried in the simulator against the test server (`android/tools/testbed-server.sh`) on 4 December 2026: pairing with
  approval, the agent list, a thread, a typed message, a permission request allowed, a spoken message heard by a
  stand-in speech worker, the reply read aloud, and the switch back. The same day on an iPhone 16 Pro against the
  server the Mac helper runs, over Wi-Fi from the main network to the Mac on the guest network: paired by the code
  with Allow on the Mac, a spoken message reached a real agent, and its reply was read in the server's voice. Not
  tried on the phone: mute, the pin, the phone's own voice in this mode, a permission request, the background.

  A server from before 4 December 2026 could hand the same line over twice (a thread opened again right after a send,
  as the apps do); the phone reads a thread's line once either way.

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

For a tool that signs and installs the app by itself and keeps a free account's 7-day signing renewed (Sideloadly,
SideStore), `sh ios/tools/ipa.sh` builds for a real device, runs the check and prints the path of
`HerdrVoice-<commit>.ipa` in the cache folder. In the tool, keep the bundle identifier of `App/Local.xcconfig`: with
another one the phone gets a second app without the first one's machines and keys.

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

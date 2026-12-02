# Herdr Voice for Android

An Android app that is to do what the phone app does (`../ios`): connect to each host over SSH, with speech on the
device. It follows [`../CONTRACT.md`](../CONTRACT.md).

Status: **a first app, tried on one device.** It connects to one machine, lists its agents, sends what you say to
the open thread and reads the replies aloud; a lot of what the phone app does is still missing (see "Not there
yet"). Three parts are here:

- `core/`: plain Kotlin with no Android in it, so its tests run on the computer that builds.
  - The rules the app shares with the phone app and the server (the phantom guard, the phrase for yes, the phrase
    that stops the agent, the record, `hear` calls, the shared note, who speaks, unheard lines, the turn's text).
    Ported from `server/rules.ts`, which follows the Swift code in `ios/Core/Sources/HerdrVoiceCore`; the tests are
    the server's test cases, which are the Swift tests' own. A change to a rule now belongs in three places (see
    `server/README.md`, "Rules held twice").
  - The calls to herdr-core (`Rpc.kt`, `Herdr.kt`): JSON-RPC over an `hc connect` channel, the typed calls, events,
    and the two channels to one machine. Ported from `RPC.swift`, `Herdr.swift` and `MachineLink.swift`. It is given
    a command running on a machine and knows nothing about SSH; its tests play that command themselves.
  - One machine's threads and messages (`VoiceHost.kt`, `VoiceMachine.kt`): installing the host's files, reading a
    thread's record, sending through `hear`, answering a permission request, stopping an agent, the marks and the pin
    in the shared note. Ported from `VoiceHost.swift`, `VoiceMachine.swift` and `InputBox.swift`. Starting a new
    session is not ported yet (finding agent programs, folders, the questions a new session asks), nor whether a
    program's permission requests can be answered (`ProgramDescriptions`).
  - What is read aloud and when (`Reading.kt`): the queue of lines waiting to be read, and the rules that fill it
    (the speaking thread's new lines in order, an announcement in any thread next and with its session's name, only
    on the device that speaks for the thread, a line heard once it starts). Follows `SpeechQueue` in the Swift core
    and `speakPending` and `pump` in the phone app's model, which the phone keeps in the app itself.
- `ssh/`: the SSH connection those calls travel on, also plain Kotlin: the machine's host key must be one of the
  pinned keys, the app signs in with its own ECDSA P-256 key and nothing else, and a refusal is told apart from a
  machine that is not there. It uses the JSch library (the maintained fork, `com.github.mwiede:jsch`), which signs
  through an interface, so the private key can stay in a keystore. Its tests run against a real SSH server and a real
  herdr-core: the test bed of `ios/tools/testbed`, which they start (`sh ios/tools/testbed/stop.sh` stops it). They
  also run `:core`'s machine code there: a message goes through the host's own `hear` to the bed's fake agent, and
  its answer comes back in the record.
- `app/`: the app, and beside it the trial it began as.
  - **Herdr Voice** (`MainActivity.kt`, `Model.kt`, `VoiceService.kt`, `Voice.kt`): the threads on the left, the open
    thread's conversation on the right. Hold the talk button, on screen or the controller's right shoulder button,
    talk and let go: what you said is transcribed on the device (Parakeet), judged by the shared rules (the phantom
    guard, the phrase that stops the agent) and sent to the open thread through the machine's `hear`. The thread's
    replies are read aloud in the Supertonic voice, a sentence at a time, and marked heard as they start; talking over
    a reply stops it and tells the agent how far you heard. The left shoulder button silences the reading. A thread
    that asks for permission shows Allow and Deny. "Machine…" names the one machine: the app asks it for its host
    key, shows the fingerprint to compare, and connects only once you trust it; the same form shows the app's own
    public key, which goes into that machine's `authorized_keys` (the private key is made in the Android Keystore
    and never leaves it). A service in the foreground keeps the connection, the microphone and the voice while the
    screen is off or another app is in front. On connecting, the app installs `host/say`, `host/hear`,
    `host/instruction` and `programs/*` on the machine, as the phone app does (the build packs them in from their one
    copy in the repository); a `config` already there is left as it is.
  - **Herdr Voice trial** (`TrialActivity.kt`): one screen that measures speech to text and text to speech and lets
    you try voices, and can try a connection to one machine (see "The connection on a device").

Tried on one device, a Retroid Pocket Duo (Android 16, arm64, 8 GB), on 2 December 2026: against the test bed
through USB, then against a real Mac over Wi-Fi, where a spoken message reached a real agent and its reply was read
aloud. With the screen off the app stayed in the foreground processor group and a reply of about eleven seconds of
speech took under thirteen from its first word to the next line, so the voice was not slowed.

### Not there yet

- More than one machine; removing a machine; a machine form that can be worked with the controller alone.
- Starting a session, ending one, deleting a thread; pictures and files (`--show`); typing a message.
- The pin and the choice of which device speaks; mute; the settings (the phrase for yes, how long lines are kept,
  the stop phrase). The app uses the defaults and leaves the machine's `config` alone.
- Announcements are read and shown as a line of text; there is no notification for one, and nothing opens its thread.
- The talk button with the screen off: tried, and the controller's button does not reach the app then (replies are
  still read). With another app in front it was not tried; a controller button goes only to the app in front. A
  headset's button, as on the phone, is the likely way.
- Pausing other apps' sound while a line is read (no audio focus is taken).
- Google's voices as a second choice of voice; the two screens used as two; the rest of the controller.
- Whether a program's permission requests can be answered (`ProgramDescriptions`): Allow and Deny are always shown.
- Seen once: on first pointing the app at the Mac over Wi-Fi, connecting failed with "no route to host" for about
  forty seconds and then worked on a retry by itself; not understood.

## Build

Needs a JDK (17 or newer) and the Android SDK with platform 36 and its build tools; with Homebrew that is
`brew install openjdk@21` and `brew install --cask android-commandlinetools`, then
`sdkmanager "platforms;android-36" "build-tools;36.0.0"`.

    sh android/tools/fetch.sh        # the speech library and the models, about 1 GB, into the cache
    sh android/build.sh              # the debug app; prints where the APK is
    sh android/build.sh :core:test   # the tests of the rules and of the calls, on this computer
    sh android/build.sh :ssh:test    # the connection's tests; starts the test bed of ios/tools/testbed

Everything built or downloaded stays in `~/Library/Caches/herdr-voice-monorepo-build/android`
(`HERDR_VOICE_ANDROID_BUILD`), never in the working copy: build products, Gradle's own files, the models.
Your own application id goes in `android/local.properties` (git ignores it) as `herdrvoice.applicationId=…`; without
it the app is `com.example.herdrvoice`.

## On a device

    adb install -r <the APK>
    adb shell am start -n com.example.herdrvoice/.TrialActivity     # once, so its folder exists
    sh android/tools/push-models.sh                                # 1.3 GB onto the device

Then open **Herdr Voice**, allow the microphone and notifications, and name the machine under "Machine…". The app
writes what it does to `app.log` in its folder (`/sdcard/Android/data/<app id>/files/`), and its public key to
`ssh-key.pub` there. To try it against the test bed of `ios/tools/testbed` instead of a real machine: `sh start.sh`
and `sh seed.sh` there, `sh add-key.sh` with the app's public key, `adb reverse tcp:22832 tcp:22832`, and name the
machine `127.0.0.1`, port 22832.

## The speech trial

`push-models.sh` copies Parakeet, the pronunciation dictionary, the app's voice (Supertonic) and two voices to
compare (Piper, Kokoro). The other voices the trial knows (`kokoro-int8`, `kitten-mini`, `kitten-nano`) are tried by
putting their unpacked folders beside those; `Speech.kt` names each folder. The top of `TrialActivity.kt` lists the `adb` commands that run a timing
without touching the device. Results are shown on screen and written to `results.txt` beside the models.

## What the trial found (Retroid Pocket Duo, 4 threads, app in front)

Speech to text is Parakeet TDT 0.6B v2 (8-bit), the model the phone app and the Mac helper use, through sherpa-onnx.

| | Time | Against real time |
|---|---|---|
| Speech to text, 7.4 s clip | 0.65 to 0.75 s | 12 times faster |
| Speech to text, 0.6 s clip | 0.13 s | |
| Piper (lessac, medium), 6 s line | 0.66 s, first sound after 0.14 s | 9 times faster |
| Kokoro 0.19, 7 s line | 8.8 s, first sound after 2.2 s | slower (0.8) |
| Kokoro 0.19, 8-bit | 14.7 s | slower (0.5) |
| Kitten mini 0.8, 7 s line | 6.4 s | the same (1.0) |
| Kitten nano 0.8, 7 s line | 2.0 s | 4 times faster |
| Supertonic 3 (8-bit), 8 s line | 4.7 s | 1.7 times faster |

- Loading takes 4 s for Parakeet and 1.5 to 2.5 s for a voice, once. Native memory: about 0.9 GB for Parakeet.
- **With the screen off, or behind the lock screen, everything is about seven times slower**: Android moves the app
  to the three slowest cores. The app will need a foreground service; the trial shows itself over the lock screen and
  keeps the screen on instead.
- A 0.1 s tap on the talk button came back as "Mm." and "Yeah.": the phantom guard is needed here as everywhere.
- Kokoro and Piper hand over their sound a sentence at a time; Kitten and Supertonic hand over the whole line at once,
  so the app has to cut a line into sentences itself to start speaking early.
- sherpa-onnx 2 no longer reads the `espeak-ng-data` inside a voice's download. A voice is given
  `lexicon-en-us.txt` instead; without it a voice makes no sound and reports no error.
- A callback given to sherpa-onnx must be a real class (`object : (FloatArray) -> Int`), not a Kotlin lambda: the
  library looks the method up by its exact signature and the app dies when it is not there.
- A text-to-speech engine installed from the store is not used unless the app names it or the person chooses it in
  Settings; only an engine that came with the system is picked up by default.
- Supertonic with the line cut into sentences starts after about 1.0 s at 5 steps, 0.7 s at 3 and 0.5 s at 2 (the
  first sentence alone, 1.9 s of speech). How 2 and 3 steps sound has not been judged.
- Google's engine (installed from the store, voices on the device) starts speaking after 0.07 to 0.2 s.

Not measured: Kokoro with more threads, the device's performance modes (during the trial its processor was held below
its top speed), battery use, a Bluetooth headset.

## The connection on a device

Tried on the Retroid Pocket Duo against the test bed, reached through the USB cable (`adb reverse tcp:22832
tcp:22832`, so the device's own port 22832 is the test bed's), after adding the device's public key (`ssh-key.pub`
beside the results) to the bed with `ios/tools/testbed/add-key.sh`:

    adb shell am start -n com.example.herdrvoice/.TrialActivity --es run ssh \
      --es host 127.0.0.1 --ei port 22832 --es user <the bed's user> --es hostkey "<the bed's host key line>"

- The key is made in the Android Keystore and the Duo keeps it in the processor's protected area (TEE). Making it took
  0.2 s; signing with it works through the SSH library.
- Looking at the host key took 0.3 s; connecting, signing in and saying hello to herdr-core 0.7 s; a command on the
  machine 0.15 s; opening the second channel and following events 0.3 s.
- **On Android the SSH library needs Bouncy Castle** (`org.bouncycastle:bcprov-jdk18on`, in the app only). Without
  it the library has no Ed25519 host keys and no Curve25519 key exchange there, and a machine whose only host key is
  Ed25519 (the test bed's) is refused before anything else: "Algorithm negotiation fail". It adds about 8 MB to the
  debug app.

Not tried: a real machine over Wi-Fi, a connection that drops, reconnecting with the screen off.

## Decided (2 December 2026, by ear on the device)

- **The app's voice is Supertonic 3, speaker ten** (`sid` 9 of the ten in `voice.bin`). Kokoro sounds better but is
  slower than real time on this device; Piper is fast and was not liked.
- **The device's own text-to-speech engine is the backup**, offered as a choice, for when Supertonic is too slow.
- **The shared rules are written in Kotlin** (`core/`), not taken from the Swift code by building it for Android.

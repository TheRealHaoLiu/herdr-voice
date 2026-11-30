# Mac helper

A menu-bar app (no Dock icon) that holds what the Herdr mod cannot: the system-wide talk key, the
microphone and the voice. It is also the speech worker for the server (`../../server/`) on the same
Mac. It follows [CONTRACT.md](../../CONTRACT.md) and has no rules of its own.
The thread is shown by the mod (`../mod/`); see `../README.md` for how the two fit.

Status: first phase. It builds, its library is tested against the real host commands with a stub
`hc`, and the `.app` bundle assembles. **It has not been run on a Mac yet**: no key, microphone,
Herdr focus or voice has been tried (see "Not tried" below). The speech worker alone has been run
from the built bundle against a sealed copy of the server (see "The speech worker").

## What it does

1. Hold the talk key (Option+Command held by themselves, by default) anywhere. The voice pauses, the
   microphone opens, and the terminal focused in the Herdr window is looked up at that moment
   (`herdr-app status`, `herdr-app ls`, then `hc get` to check it runs an agent). If Herdr is not
   running or the focused terminal is not an agent, the recording is dropped and the helper says so.
2. Let go. The sound is transcribed on this Mac (Parakeet through FluidAudio, as on the phone) and
   judged by the Core: too short, nothing heard, near silent, a phantom phrase, the phrase that
   stops the agent ("Sierra Tango"), or words to send. Pressing another key while holding cancels.
3. Words go to that machine's `hear --stdin` with the terminal, the device id and, when the person
   talked over a reply, how far they heard it. `hear` adds the tag and the notes, tidies, records,
   adds the standing instruction when due and denies a waiting permission first.
4. The thread talked to becomes the speaking thread. Its new agent lines are read aloud in the
   Mac's own voice, one at a time, and marked heard when they start (in herdr-core's note and with
   `say --heard`). Lines of other threads wait as unheard; their announcements are read next.

5. While it runs it is the server's speech worker (see "The speech worker").

The menu shows the speech model's state and the worker's ("Speech for the server: on", "…: no
server", "…: key refused"), and has Mute (silences the whole client; lines wait as unheard; the
worker goes on, since mute is about this Mac's own reading, not the service to other devices), Pin
This Mac (this device speaks for every thread), Talk Key, and Quit.

## The speech worker

The server's web page and thin clients have no speech of their own; the server hands their clips
and the lines they are to hear to a worker on its machine (the protocol is in
`../../server/README.md`, "The speech worker"). The helper asks for the next job over HTTPS on
`127.0.0.1` (`GET /api/speech/next`, a long poll) and posts the result (`POST /api/speech/done`):

- `stt`: the 16 kHz mono 16-bit WAV becomes words with the same Parakeet the talk key uses. There is
  one model and one transcription at a time; the person's own talk key goes before any job that is
  waiting (a job already running is finished first; it takes a fraction of a second).
- `tts`: the words become a WAV (24 kHz mono) in Kokoro's voice through FluidAudio, in the voice the
  job names when its file is on this Mac, else in `am_echo` (the server's default), else in any voice
  on this Mac. Nothing is played here. The talk key does not use Kokoro.
- A job that fails is answered with its reason in words (`{id, error}`), and the loop goes on.

**Nothing is downloaded for the worker.** Kokoro is loaded only when its files are already in
FluidAudio's cache folder (`~/.cache/fluidaudio/Models`); a voice whose file is not there is not
fetched. (The talk key's Parakeet is still downloaded the first time the app loads it, as before.)
Until the models are loaded the worker does not ask for jobs, so the server sees no worker and its
clients fall back at once.

**Finding the server.** The server's state folder holds `psk` (the access key), `port` (absent:
8443) and `tls/ca.crt`. It is `~/.local/state/herdr-voice` unless the setting names another one:

    defaults write local.herdr-voice.helper serverState /path/to/state/folder

(read when the helper starts). The environment variable `HERDR_VOICE_STATE` is **not** used for
this: the helper already uses that name for its own device-id folder. The helper connects to
`https://127.0.0.1:<port>` only and trusts exactly that folder's `ca.crt` for this connection (the
only anchor; no other certificate check is changed). The files are read when they are needed, so a
new key, port or certificate is picked up without a restart. The key is never logged, nor put in
arguments or the environment.

**When no server answers** (not running, no state folder, wrong key, another certificate) the worker
stays quiet, shows the state in the menu and tries again: every 12 seconds when nothing answers or
nothing is set up, every 30 seconds when the key or the certificate is refused. No dialogs.

**Headless**, for testing and for a Mac without the menu bar, the bundle's program runs only the
worker: no menu item, no talk key, no microphone, no Herdr lookups, nothing read aloud. It runs
until it is killed and prints one line to standard error for each change of state (never the key).
In this mode the speech model is not downloaded either.

    HerdrVoiceHelper.app/Contents/MacOS/HerdrVoiceHelper --speech-worker [--server-state <folder>]

`--server-state` comes first, then the `serverState` setting, then the default folder.

What was tried: the headless worker from the built bundle, against a sealed copy of the server (its
own state folder in the build cache, the stub `hc`, loopback, a spare port), with outbound network
denied to the worker except loopback: a clip made by macOS's `say` sent to `/api/hear` came back as
its words (real Parakeet); a spoken line on a device's stream carried a WAV in Kokoro's `am_echo`
(real Kokoro); after the worker was stopped, speech failed at once in words. Not tried: the worker
inside the menu-bar app (the menu line, sharing the model with a real talk key), a server on its
default port, a voice other than `am_echo`, a Mac without the Kokoro files.

## Where the rules are

| Rule | Where |
|---|---|
| which lines are read, one voice at a time, the order | `SpeakingRules`, `SpeechQueue`, `UnheardCount` (Core) |
| which device speaks, the pin | `SpeakerRule`, `PinRule`, `VoiceNote` (Core) |
| the interrupted note | `Interruption.forTalkingOver` (Core) |
| phantom guard, phrase for yes, stop phrase | `VoiceMessageOutcome`, `VoiceGuard`, `StopPhrase` (Core) |
| what the stop came to; short spoken notices | `StopReport`, `HeadsetCues` (Core) |
| `hear` arguments and its reply | `HearCall`, `HearReply` (Core) |
| tag, notes, tidying, record, instruction, deny first, keys | `host/hear`, `host/say` |

The helper's own code is the wiring, plus a little glue the phone keeps in its app code; each piece
is marked `glue` in `VoiceClient.swift` and listed in the report of this phase as a candidate for
the shared code.

## Reaching hosts

- This Mac: the commands in `~/.local/share/herdr-voice/` are run directly (`$HERDR_VOICE_DIR`
  overrides the folder).
- Another machine (a terminal addressed `machine/t7`): `hc exec --on <machine> -- …` with standard
  input passed on. The helper never opens SSH itself.
- The note (heard marks, pin, devices): herdr-core's `doc.get` / `doc.set` over `hc connect`, with
  `on` for another machine.

The host commands must be installed on each host first (`host/install ~/.local/share/herdr-voice`,
or the phone app does it when it connects). The helper does not install them.

## Build and test

From the repository root (build output stays out of the working copy):

    B=$HOME/Library/Caches/herdr-voice-monorepo-build/mac-helper
    swift build --package-path mac/helper --scratch-path "$B/build"
    swift test  --package-path mac/helper --scratch-path "$B/build"
    sh mac/helper/build.sh "$B/out"        # makes $B/out/HerdrVoiceHelper.app

`build.sh` needs the output folder (there is no default, and it refuses one inside the working copy),
signs ad hoc, and moves an older bundle there to the Trash. It opens nothing and adds no login item.

The tests install `host/` into a scratch folder under `$B/tests/`, put the stub
`host/tests/hc-stub` first on `PATH` with its own `HOME`, and fake the focus, the microphone, the
transcription, the voice and the note. The real `hc` is never called. The worker's tests
(`WorkerTests.swift`) use a fake server, a fake transcriber and a fake voice; the real HTTPS
transport is only tried against folders and ports where nothing answers.

## Settings

| Setting | How |
|---|---|
| talk key | the menu (`defaults` key `talkKey`) |
| mute | the menu (`muted`) |
| phrase for yes | `defaults write local.herdr-voice.helper yesPhrase "…"`; must match `YES=` in the hosts' `config` |
| phrase that stops the agent | `defaults write local.herdr-voice.helper stopPhrase "…"` |
| device id | made once as `mac-<random>` in `~/Library/Application Support/HerdrVoiceHelper/device-id` (`$HERDR_VOICE_STATE` overrides the folder) |
| the server's state folder (speech worker) | `defaults write local.herdr-voice.helper serverState <folder>`; default `~/.local/state/herdr-voice`; `--server-state` in the headless mode |

## Files

| File | What |
|---|---|
| `Sources/HerdrVoiceHelperKit/VoiceClient.swift` | the flow: talk key to `hear`, records to the voice |
| `Sources/HerdrVoiceHelperKit/Focus.swift` | the focused agent, from `herdr-app` and `hc get` |
| `Sources/HerdrVoiceHelperKit/VoiceHost.swift` | `hear`, `say --heard` and the records through a command runner |
| `Sources/HerdrVoiceHelperKit/Commands.swift` | running commands here, and on other machines through `hc exec --on` |
| `Sources/HerdrVoiceHelperKit/Notes.swift` | the note over `hc connect` |
| `Sources/HerdrVoiceHelperKit/Hosts.swift`, `Address.swift`, `Speech.swift` | which host, terminal addresses, the speech protocols, the device id |
| `Sources/HerdrVoiceHelperKit/SpeechWorker.swift` | the speech worker: jobs, answers, the loop and its states, one model for the talk key and the jobs, the voice choice, the command line |
| `Sources/HerdrVoiceHelperKit/SpeechServerLink.swift` | the server's state folder, and its speech routes over HTTPS with its own certificate authority |
| `Sources/HerdrVoiceHelper/` | the app: menu bar, talk key, microphone, Parakeet, system voice, Kokoro (`KokoroVoice.swift`), the headless worker (`main.swift`) |
| `Tests/HerdrVoiceHelperKitTests/` | the tests and their test bed |

## Not tried

Everything that needs the real Mac: the key (both kinds), the microphone and its permission
prompt, the Parakeet download and transcription, the system voice and its pause, the Herdr focus
lookup against a running Herdr (`herdr-app ls` was not run; its shape is taken from the earlier Mac
app), `hc connect` for the note, `hc exec --on` passing standard input to a remote `hear`, and the
bundle starting at all as a menu-bar app (its program has run headless as the speech worker, with
Parakeet transcribing a clip from a model already on disk; see "The speech worker"). The talk key is
the same one the earlier Mac app uses: do not run both.

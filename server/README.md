# server

An optional gateway for clients that cannot transcribe speech or reach a host by themselves: the web page in
`index.html`, and thin clients such as the handheld in [`../clients/handheld`](../clients/handheld). It follows
[`CONTRACT.md`](../CONTRACT.md) like any other client. It is Bun and TypeScript with no third-party packages.

Status: moved in from the earlier server and changed to follow the contract. Run once against a real herdr-core (0.1.22)
in an isolated test bed (the phone app's, `ios/tools/testbed/`), in the local mode on loopback, with the test bed's scripted
fake agent: the install, sessions, typed and spoken words through `hear`, the stream and which device plays, heard marks
and the pin in the shared note, Allow, Deny and a changed request, send now, stop, history, `say --show` files, a picture,
a slash command, speech jobs with a stub worker, the handheld's `hvc/api.py` calls, and every route the page calls. A
second isolated core added as a machine (`hc machine add --via`) stood in for another host (`on: <machine>`). Not tried:
a real agent program, a real browser or microphone, a real handheld device, real speech, the network mode and pairing, a
machine reached over ssh. The tests (see "Tests") still run against a stand-in. Since then it is in use on one Mac,
started by the Mac helper (`mac/helper`), with real agent programs and the page open in a browser; the network mode,
pairing and a real handheld are still not tried.

## How it follows the contract

- **The person's words go through `hear`** on the agent's host, with the words on standard input (`hear --stdin`).
  Tagging, the notes, tidying, the standing instruction, Deny-first and sending are `hear`'s. A typed line that starts
  with `/` is a slash command. Allow, Deny, send now and stop are `hear --answer`, `--now` and `--stop`; an Allow
  carries the full request the person was shown, and when the request on screen is another one by now nothing is pressed.
- **The agent's words come from the host's record** (`threads/<terminal>.tsv`, written by `say`). One call per host lists
  the newest line number of every thread; only threads that moved are read.
- **The host commands are installed the way the phone app installs them**: `say`, `hear`, `instruction` and the program
  descriptions from this repository's `host/` and `programs/`, into `~/.local/share/herdr-voice` on each host (on this
  machine `$HERDR_VOICE_DIR` when it is set), compared file by file, modes as `host/install` sets them. `config` is left
  alone: the phone app writes it, and the commands have defaults without it.
- **Heard marks, the pin and the devices** live in herdr-core's shared note `herdr-voice` on each host, with the keys and
  format the phone app uses (`ios/Core/Sources/HerdrVoiceCore/Note.swift`), so the page, the handheld and the phone see
  the same state. Each page or handheld that connects is a device with its own id (the `x-voice-client` header) and name
  (`x-voice-name`), kept fresh in every host's note while it is connected.
- **Which device speaks**: a pinned device speaks for every thread; otherwise the device the person last talked to that
  thread from; if that one is offline nobody speaks and lines wait as unheard. On one device, one voice at a time: only the
  thread it has open is read aloud (announcements aside), and opening a thread reads what was missed, in order.
- **The rules that need the sound run here**, where speech is transcribed: the phantom guard (a near-silent clip, or a
  transcript that is only a phantom phrase, is not sent), the phrase for yes (recognised by sound and sent as written in the
  host's `config`), and the phrase that stops the agent (a whole spoken message that is the phrase stops the turn and sends
  no text). They are ported from the phone app (`rules.ts`); the tests run the phone app's test cases against them.
- **Speech stays out of this process.** A worker on the same machine takes speech jobs (see "The speech worker").
- **Other machines** are reached through this machine's herdr-core: addresses like `machine/t7`, and every host call
  carries herdr-core's `on: <machine>`.

## Files

| File | What |
|---|---|
| `server.ts` | The server: HTTP routes, devices, the watch on the records, which device speaks |
| `core.ts` | herdr-core over `hc connect` (JSON-RPC), and one host: install, records, `hear`, the shared note |
| `rules.ts` | The rules shared with the phone app, ported from its Swift code |
| `speech.ts` | Speech jobs for the worker, and turning a clip into 16 kHz mono WAV |
| `index.html` | The web page (see "The web page") |
| `bin/setup` | Creates the access key and the certificate (needs `openssl`) |
| `bin/herdr-voice-server` | Start, stop, status and settings |
| `config.example.json` | The settings file |
| `tests/` | `bun test` (see "Tests") |

## Running it

Needs `bun`, `openssl` and herdr-core (`hc`) on this machine; `ffmpeg` for the web page's recordings (a handheld that
sends 16 kHz mono WAV does not need it). `bin/herdr-voice-server check` says which it finds.

```sh
bin/herdr-voice-server start          # as an hc terminal; `run` stays in the foreground
bin/herdr-voice-server mode network   # also listen on this machine's network address (then restart)
bin/herdr-voice-server status | stop | port <n> | key | pin-home <name>
```

By default it listens only on this machine's loopback address, port 8443. In the network mode it also listens on the one
network address `bin/setup` found, and a plain-HTTP door on the next port serves the public certificate authority and
nothing else. The optional home check (`pin-home`) stops the server when this machine leaves the home network.

### Pairing

A device trades a one-time code (two minutes, single use) for a key of its own, so the shared access key is never shown. A code is
handed out only to a request from this machine that carries the key:

```sh
s=~/.local/state/herdr-voice
printf 'x-voice-key: %s\n' "$(cat "$s/psk")" | curl -s --cacert "$s/tls/ca.crt" -H @- -X POST https://127.0.0.1:8443/api/pair-code
```

The answer holds `url` (open it on a phone, or show it as a QR code for the handheld's camera) and `cert_url`.

Scanning the code only **asks**. The device posts the code with a short label for itself (`POST /api/pair`
`{code, name}`; the name is cut to 40 characters and stripped of control characters). A valid code is used up as before
and the server answers `202` with a `request` id, not the key. The person at this machine then answers Allow or Deny:
the Mac helper shows the question "A device wants to pair" (see its README, "Connect a Device…"); anything else on this
machine can list the waiting requests with `GET /api/pair-requests` and answer with `POST /api/pair-requests/answer`
`{request, allow}`. Meanwhile the device long-polls `POST /api/pair/wait` `{request}` (up to 25 seconds a call): it gets
`{"key": ...}` once the request is allowed (the key is handed out once, then the request is gone), `{"pending": true}`
when the time runs out and nobody has answered yet (ask again), `403 "The pairing was refused on the Mac."` after a
Deny, and `403 "That pairing request has expired. Scan a new code."` for an unknown or run-out request. A request lives
two minutes from the moment it was made. The one exception is a request that comes from this machine itself (the web
page opened on this Mac): it needs no approval and gets its key at once. The console gets one line per request made,
allowed, denied or run out (the device's name and address; never the key or the code).

**One key per device.** The key a device gets is its own: 32 random bytes, made fresh when the pairing is allowed (or at once
for the page opened on this Mac) and handed out once. The server keeps only a SHA-256 of it, with the device's name, the
address it paired from and when it was created and last seen, in `devices.json` in the state folder (mode 0600, written to a
temporary file and renamed into place). The key itself is never stored or logged; the console gets one line, with the name
only, when a device is added and when one is removed. The shared key in `psk` is for programs on this machine only (the Mac
helper, its speech worker, the page opened here): from any other address the server accepts only a known device key, compared
in constant time. `last_seen` is kept up to date in memory and written at most once a minute. A key that is wrong, or was
removed, gets `401` with "This device is not paired with this Mac (or was removed). Pair it again."

From this machine, with the shared key, `GET /api/devices` lists the paired devices (`{devices: [{id, name, created,
last_seen}]}`, never a key) and `POST /api/devices/remove` `{id}` cuts one off (`200`, or `404`): the next request of that
device is refused, while the other devices go on. A request that device already has waiting (a long poll) is not stopped; it
ends in its own time and the device's next call is the refused one. The Mac helper's settings window shows this list with a
Remove button per device.

**Moving from the shared key.** A device that was paired before this and still holds the shared key is refused when it
connects from the network (`401`, the message above); it has to pair again. That is accepted: a device had to pair again
after a certificate change anyway.

## The web page

One file, no build step, no libraries, no outside requests. Its colours are Atom One Dark, always (no light version);
body text is at least 4.5:1 against its background. It allows zoom.

- **Sessions on the left**, in one of two views chosen at the top (remembered in this browser), with Refresh at its head:
  - **Recent**: "Starred" first (stars are kept in this browser only), then "Recent", most recently active first; each
    shows its machine and, when it applies, "working" or "needs you".
  - **Tree**: a group per machine (this machine first, then the others by name); under it each session with the sessions
    it started nested below it, siblings most recently active first; a star marks starred ones. It is built from
    `parent` in `/api/sessions`.

  Below 800 px wide the list folds into one scrolling row above the conversation; in the Tree view the row keeps the
  tree's order, nested entries carry a "↳", and each names its machine.
- **The heading**: the session's name, a star toggle, the machine and "Working", "Needs you" or "Ready" with the last-active
  time.
- **Where replies play**, always shown under the heading, from `speaker` in `/api/history`: this browser, a named device,
  or the device last talked from, and whether the pin decides. "Play replies here" pins this browser; "Release pin" undoes
  it. "Announcements" lets agents speak up by themselves on this device.
- **One speaking tab per browser**: every tab of a browser is the same device, so only one tab plays sound, the one holding a
  Web Locks lock (the first tab opened; the next takes over by itself when it closes). The other tabs show everything and can
  type and talk, play nothing and keep no lines for later, and offer "Speak in this tab" to take the lock over. Where Web
  Locks is missing the tab speaks, as before. Tabs still send `audio=1`: the server keeps that flag per device, last request
  winning, so leaving it off in a silent tab could strip the audio from the speaking tab's lines.
- **Messages**: the person's words sent from another device carry a small "from <device>" label.
- **Typing at the bottom**, with Send and, from 800 px wide, Talk beside it; below 800 px a large Talk button sits under
  the box. Both are one control: hold to talk (or hold the space bar), slide away or press Escape to cancel. Holding pauses
  the reply being read; sending drops the rest and carries a note of how far it was heard, cancelling resumes it, and a
  quick press with nothing said skips it (the server already counts the line heard, so nothing is reported).

## Settings

`~/.config/herdr-voice/config.json` (`HERDR_VOICE_CONFIG`), read at start:

| Key | What |
|---|---|
| `allow` | A regular expression of source addresses let in. Without it the access key and HTTPS are the gate. |
| `guard` | `false` switches the phantom guard off. Default on. |
| `stop` | The phrase that stops the agent; default "Sierra Tango". While it clashes with the host's phrase for yes it is not used. |

The state folder `~/.local/state/herdr-voice` (`HERDR_VOICE_STATE`) holds the access key (`psk`, for this machine only), the paired devices (`devices.json`, hashes of their keys), the certificate
(`tls/`), `mode`, `address`, `port`, and `tmp/` for converting clips. Environment variables used by the tests
and for unusual set-ups: `HERDR_VOICE_PORT`, `HERDR_VOICE_MODE`, `HERDR_VOICE_BIND`, `HERDR_VOICE_DIR`,
`HERDR_VOICE_HC` (the herdr-core command), `HERDR_VOICE_FFMPEG`, and the timings `HERDR_VOICE_COLLECT_WAIT_MS`,
`HERDR_VOICE_GRACE_MS`, `HERDR_VOICE_POLL_MS`, `HERDR_VOICE_WATCH_MS`. For pairing, tests also set
`HERDR_VOICE_PAIR_APPROVAL=always` (ask for approval even for a request from this machine itself, so one address is
enough to try it), `HERDR_VOICE_PAIR_LIFE_MS` (how long a request lives, 120000) and `HERDR_VOICE_PAIR_WAIT_MS` (how long
one wait call holds, 25000).

The server keeps no conversation of its own: the record on each host is the conversation.

## Routes

Every route under `/api/` except `/api/pair` and `/api/pair/wait` needs a key (`x-voice-key`): the device's own, or from this machine the shared access key. `t` is a terminal address (`t7`, or
`machine/t7`).

| Route | What |
|---|---|
| `POST /api/pair` `{code, name?}` | a one-time code asks to pair: `202 {request, expires_in}`; the key comes by `/api/pair/wait` once the Mac allows it (a request from this machine itself gets `{key}` at once) |
| `POST /api/pair/wait` `{request}` | long poll (up to 25 s): `{key}` once allowed (only once), `{pending: true}` on timeout, `403` when refused or expired |
| `GET /api/pair-requests` | the pairing requests waiting for an answer, `{requests: [{id, name, ip, age_s}]}` (from this machine only) |
| `POST /api/pair-requests/answer` `{request, allow}` | Allow or Deny one request: `200`, or `404` when it is gone (from this machine only) |
| `GET /api/devices` | the paired devices, `{devices: [{id, name, created, last_seen}]}` (from this machine only, with the shared key) |
| `POST /api/devices/remove` `{id}` | cut one device off: `200`, or `404` when there is none (from this machine only, with the shared key) |
| `POST /api/pair-code` | a one-time code (from this machine only, network mode only) |
| `GET /api/sessions` | agents on this machine and on connected machines; the pin. Each session's `parent` is the address of the nearest listed session above it in herdr-core's `parent` chain (unlisted ancestors are passed over), or `null`. `unheard` is how many of its lines wait unheard (the note's heard mark against its record), for a badge beside it |
| `GET /api/history?t=&limit=` | opens the thread: its record, both sides (the person's lines with `device` and `deviceName`); lines this device is to read now come on the stream instead; `speaker: {mine, name, pinned}` says where its replies are read aloud (display only) |
| `GET /api/announcements?after=&wait=&announce=0\|1` | the device's stream (long poll): spoken lines of its open thread, announcements, the person's words from other devices; `play` says which to read aloud, `audio` is the voice when a worker is there |
| `POST /api/hear` (a clip) | speech to text, with the phantom guard; the words as heard |
| `POST /api/say?t=[&spoken=1]` `{text, interrupted?, image?}` | the person's words, through `hear` |
| `POST /api/collect?t=` | waits until the turn is no longer working (or 25 s): its state, what it asks, what it wrote on screen |
| `POST /api/answer?t=&choice=allow\|deny` `{what}` | answers a permission request; `what` is the request as it was shown |
| `POST /api/now?t=`, `POST /api/stop?t=` | send now, stop the turn |
| `POST /api/pin` `{on}` | this device pins itself, or releases the pin, on every host |
| `GET /api/announcements?…&muted=0\|1` | the same stream; `muted` says whether this device is muted, kept until it says otherwise. A muted device is still shown its lines, with `play` false, and they stay unheard; unmuted, it opens the thread again and what waited is read |
| `POST /api/leave` | this device has stopped listening: it is forgotten at once, so no line is handed to it and counted as heard after it has gone; a stream of its that still waits ends empty. A device that just disappears counts as connected for 40 seconds more |
| `GET /api/screen?t=`, `GET /api/file?t=&seq=` | state and screen text; a file an agent showed with `say --show` |

## The speech worker

Speech is done by a separate program on this machine, which asks for work over the loopback address with the access key:

- `GET /api/speech/next?wait=<seconds>` (long poll, at most 30 s) answers `{job: null}` or a job:
  `{id, kind: "stt", wav}` (base64, 16 kHz mono 16-bit WAV) or `{id, kind: "tts", text}`.
- `POST /api/speech/done` with `{id, text}` for speech to text, `{id, audio}` (base64 WAV) for a voice, or `{id, error}`.

When no worker has asked for 40 seconds, speech fails at once with words for the screen, and clients fall back to typing
(and the web page to the browser's own voice). The Mac helper (`mac/helper/`) is this worker while it runs (Parakeet for
speech to text, and it reads in the Mac's system voice, chosen in System Settings, Accessibility, Read & Speak, as 22050 Hz mono WAV; see its README, "The speech worker").

## Security

Whoever can use the page can type into any listed agent, and some agents may run without permission prompts. Treat the
access key like a shell login. HTTPS only (the second, plain-HTTP port serves the public certificate and nothing else).
Every paired device has its own key (only a hash is kept), the shared key works only from this machine, and a device can be removed alone. Keys are compared in constant time. The certificate authority can only vouch for the addresses the server listens
on, and its signing key is deleted when it is made. Speech jobs and pairing codes are only handed out on this machine, and so are the list of waiting pairing requests and
the answer to them, and so are the device list and its removal: a scanned code alone never gives away a key.

## Tests

```sh
cd server && bun test
```

The tests never reach herdr-core: `tests/hc` is a stand-in for `hc` (JSON-RPC for `hc connect`, and the commands `hear`
runs), put first on the server's `PATH`. Everything they write is under `~/Library/Caches/herdr-voice-build/server/`:
the state folder with a throwaway key and certificate, the stand-in machines' folders, and the hosts' data folders, into
which the server installs the real `host/say` and `host/hear`. The server listens on a free loopback port. A mock speech
worker answers jobs. The files:

| File | What |
|---|---|
| `tests/rules.test.ts` | the ported rules, with the phone app's own test cases |
| `tests/routes.test.ts` | the routes the page and the handheld use, through the real `hear` and `say` |
| `tests/pair.test.ts` | pairing with approval: 202, a device key of its own after Allow (once), Deny, expiry, this machine's own page, the two helper routes for this machine only, one key per device (two devices, removal of one, `devices.json` holds no key, the shared key refused from a network address) |
| `tests/handheld.test.ts` | the handheld's own client code (`clients/handheld/hvc/api.py`) against this server: pairing, the chain check, its routes |
| `tests/settings.test.ts` | the settings, the host's phrase for yes, the page |
| `tests/page.test.ts` | the page's talk-over decisions, session list order and tree, heading, reply line and "from" label, cut out of `index.html` and run against stand-ins |

Bun's TLS check does not take the certificate authority's name constraint, so the Bun tests do not check the chain; the
handheld test does, with Python's OpenSSL.

## Rules held twice

These rules live in the phone app's Swift code and again in `rules.ts`. A change to one belongs in the other:

- the phantom guard: near silence, the phantom phrases, sounds that are never words (`VoiceGuard.swift`);
- the phrase for yes: its cleaning, its recognition by spelling and by sound, the notice when a message is dropped
  (`VoiceGuard.swift`);
- the phrase that stops the agent: its default, the clash with the phrase for yes, the looser match (`StopPhrase.swift`);
- the record line format (`Message.swift`), the shared note's format and the heard and pin rules (`Note.swift`,
  `Rules.swift`), unheard lines and the mark on sending (`SpeakingRules.swift`), one voice at a time (`SpeakingRules.swift`);
- how a call of `hear` is built and its reply read, with the reasons in plain words (`Hear.swift`);
- what is shown of a permission request, display names, what the agent wrote during a turn (`Rules.swift`, `Herdr.swift`,
  `Thread.swift`).

## Not done, and known limits

- A line counts as heard when it is handed to the device to be played, not when it starts playing.
- The web page and the handheld have no mute; the handheld cannot pin itself (it follows a pin set elsewhere).
- Records of terminals herdr-core no longer knows are not swept here (the phone app does that).
- A message left in an agent's input box is not submitted first, as the phone app does.
- An announcement is read after the lines already waiting, not straight after the one being read.
- The phrase for yes in the guard comes from the host of the thread; `/api/hear` without `t` uses the host of the
  device's open thread, else this machine's.

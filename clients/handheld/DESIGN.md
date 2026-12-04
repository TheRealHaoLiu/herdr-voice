# clients/handheld: design

Moved in from an earlier prototype whose first version was built and tried on one small handheld Linux device;
`README.md` says what is and is not verified.

Changed from the prototype's draft while building it: the screen is drawn with Pillow and numpy straight into `/dev/fb0`
(pygame was not used: its display layer had no driver for that framebuffer); session switching is TAB rather than
up/down, because the arrow keys on that keyboard are `fn` combinations.

## What it is

A small app that talks to the herdr-voice server (`server/`) the same way the web page does. The server, with a speech
worker beside it, does all the speech work and runs the contract's rules; the app records, shows and plays.

Aims: switch to a session, talk to it, and have it act on whatever machine that session runs on; a good client
experience first, with the server's machine as the brain; an optional PIN inside the app.

## How one turn works

1. The app lists sessions (`GET /api/sessions`), grouped by machine.
2. Hold the talk key (SPACE): the app records the microphone, for at most two minutes.
3. Release: it sends the clip (`POST /api/hear`) and shows the words that come back. The server has already dropped a
   near-silent clip or a phantom phrase; the app then shows why instead of the words.
4. It sends those words to the chosen session (`POST /api/say?t=<session>&spoken=1`). The server hands them to `hear` on
   the agent's host, or, when the whole message is the phrase that stops, stops the agent's turn instead.
5. The agent's spoken lines arrive on the device's stream (`GET /api/announcements`, a long poll), with a WAV clip when
   this device is the one that speaks; the app shows the text and plays the clip. While the session is still working the
   app keeps asking (`POST /api/collect`) until it is not.
6. If the session stops on a permission prompt, the app shows what is asked and offers Allow and Deny
   (`POST /api/answer`, naming the request it was shown).
7. The same stream brings announcements from other sessions, shown with the session's name, and the person's own words
   sent to an open session from another device.

Every call carries the access key (`x-voice-key`) and the device id (`x-voice-client`) over HTTPS, checked against the
server's certificate authority.

## Screen (320 x 170) and keys

- Top line: chosen session and its state (idle, working, waiting) and battery.
- Middle: what you said and what came back, most recent at the bottom, large text.
- While holding to talk: a clear "listening" state on the whole screen.
- TAB opens the session list (F/X or TAB move, ENTER picks, ESC goes back); F/X scroll the conversation.
- Talk key: the keyboard's push-to-talk button. Its key code was not known at design time; SPACE is used instead.
- `ENTER` = Allow, `ESC` = Deny when a prompt is shown (`ESC` dismisses one that can only be answered in Herdr);
  `BACKSPACE` stops the agent while it works.
- Hold `ESC` three seconds exits to the launcher, with a hint and a countdown from half a second on, as the device's own
  apps do.

## Built with

Python 3 with Pillow and numpy, drawing to `/dev/fb0` and reading the keyboard's input device directly, as the launcher's
own apps do; `cryptography` only when a PIN is set. HTTPS through the standard library. Audio through PipeWire
(`pw-record`, `pw-play`). One package beyond what the device had: `python3-zbar`, for reading the pairing QR code. It
appears as a tile through a `.desktop` file in the launcher's folder.

If Python proves too slow or too heavy in a few hundred MB of RAM, the fallback is a C++ app on the device's own toolkit.

## Audio

- On the device it was built for, the microphone is on the left channel only, at a low level. Record stereo, keep the
  left channel, normalise the level, send mono 16 kHz WAV (which the server takes as it is, with no conversion).
- The recording lands on the RAM disk (`$XDG_RUNTIME_DIR`) at 192 KB a second, and is converted while it grows: each step
  reads only what was added, into one 16 kHz buffer (32 KB a second). A recording stops at two minutes as if the key
  were let go (23 MB of RAM disk). `pw-record` is killed by the kernel if the app dies, and a leftover file is removed at
  start.
- While you talk, the clip so far is sent to the server for the words heard so far: every second at first, then less
  often as the clip grows (a fifth of its length), never two at once.
- Built-in speaker first. A Bluetooth headset is an open question.
- Speech level and recognition quality on the microphone are untested.

## Access key and the optional PIN

- Pairing uses the server's one-time code (`POST /api/pair`), so the long-lived key is never typed or shown. The code
  only asks: the server answers 202 with a request, the screen says "Waiting for approval on the Mac…", and the app
  long-polls `POST /api/pair/wait` until the person allows it on the Mac (the key arrives, once), denies it ("The pairing
  was refused on the Mac.") or the two minutes run out ("That pairing request has expired. Scan a new code."). The app
  sends the label "Handheld" so the Mac can say which device asks. The key it gets is its own (one key per device), stored as
  before; if the Mac removes the device, the server answers 401 "This device is not paired with this Mac (or was removed).
  Pair it again." and the app shows those words (menu M, "Pair again", pairs it anew).
- **The device's camera reads the pairing QR code.** The QR holds the server address and a one-time code that lasts two
  minutes; the app photographs it, decodes it, and trades the code for the key. Untested: whether a fixed-focus camera
  reads a QR off a laptop screen.
- The app fetches the server's certificate authority from the plain-HTTP door on the next port once, at pairing, and
  trusts only it from then on.
- PIN off: the key is stored in a file only the user can read. On unencrypted storage that means anyone holding it can
  read it.
- PIN on: the app asks for the PIN at start and the key is stored encrypted with it. A short PIN can still be guessed
  offline from stolen storage.

## Added after the first version

- Words appearing while you talk (see Audio).
- Typing a message instead of speaking it (ENTER opens a typing line).

## Improvement requests (not built)

- **Lower the spoken reply's volume while recording.** While SPACE is held, duck or pause whatever the speaker is playing,
  and restore it on release. It should also stop the microphone picking up the app's own voice: a voice message once
  reached an agent with the agent's own spoken reply transcribed inside it.
- Show a session's context size on the device.
- Show what a typed slash command prints.
- Pin this device from the app (the server has the route; the app has no key for it).

## Open questions

1. The talk button's key code (to be observed once on the device).
2. Pairing is by camera; open is whether the camera reads the QR reliably off a screen, and the fallback if it does not.
3. Speaker only, or Bluetooth headset too.
4. The launcher's auto-lock: whether the app is one of the apps it locks, and what should happen to a reply that arrives
   while locked.
5. The server's `allow` rule may refuse the device's network address (HTTP 403). Either widen `allow` or give the device
   an address the rule admits.

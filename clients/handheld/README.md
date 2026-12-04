# clients/handheld

A push-to-talk client for a small handheld Linux device with a keyboard, a small screen, a microphone, a speaker and a
camera: pick an agent session, hold a key, talk, hear the reply. It is a thin client of the
[server](../../server/README.md): the server transcribes, applies the rules that need the sound, and runs `hear` on the
agent's host; this app records, sends, shows and plays. It talks to the server the same way the web page does.

Status: moved in from an earlier prototype that was built on and tried with one such device (Python 3.13, a framebuffer
screen at 320 x 170, an evdev keyboard, PipeWire audio, a camera reached with `rpicam-still`, a launcher that takes
`.desktop` tiles). Changed here only as far as the server's routes changed. Not yet run on the device against this server.
Design and reasons: `DESIGN.md`.

## What you need

- A small Linux device as above. The screen is drawn straight into `/dev/fb0` (`HVC_FBDEV`), keys are read from
  `/dev/input/event3` (`HVC_KEYDEV`), fonts from the launcher's font folder (`HVC_FONTS`).
- A running herdr-voice server in the network mode, with the agent sessions you want to reach.
- On the device: `numpy`, `Pillow` and `cryptography` for Python 3, PipeWire's `pw-record` and `pw-play`, and
  `rpicam-still` for the camera. `install.sh` adds `python3-zbar` (the QR reader) and stops with a message if anything
  else is missing.
- The device must reach the server on its port and on the next port up (the certificate download used once at pairing).
  If the server has an `allow` rule, it must admit the device's address; otherwise the device gets HTTP 403.

## Use

Open the **Voice** tile in the launcher (or run `packaging/herdr-voice`).

1. **Pair (once).** On the server's machine, ask the server for a pairing code (see the server's README, "Pairing") and
   show its link as a QR code. Point the device's camera at it and press ENTER. The code is good for two minutes. The
   screen then says "Waiting for approval on the Mac…": allow the device in the box the Mac helper shows. The device gets a
   key of its own; the Mac's settings list it under "Paired devices" and can remove it alone. A removed device is told
   "This device is not paired with this Mac (or was removed). Pair it again." (menu M, "Pair again").
2. **PIN (optional).** After pairing it asks "Set a PIN?". Press ENTER alone for none, or type any keys and ENTER, then
   the same again. With a PIN the access key is stored encrypted and the app asks for the PIN each time it starts.
3. **Talk.** Hold SPACE, speak, release. Your words appear, then the reply is shown and spoken. A recording stops at two
   minutes and is sent as if you had let go.

| Key | Does |
|---|---|
| SPACE | hold to talk (two minutes at most): your words appear as you speak; ESC while holding cancels the recording |
| ENTER | open a typing line: type, ENTER sends, ESC cancels; a typed `/command` goes to the agent as a slash command |
| F / X | scroll up to older messages / back down |
| TAB | session list: F/X (or TAB) move, ENTER pick, ESC back |
| ENTER / ESC on a permission prompt | allow / deny; ESC dismisses a prompt that can only be answered in Herdr |
| BACKSPACE | stop what the agent is doing (like Ctrl-C) and anything being spoken |
| N | after talking to an agent that is mid-task: send the waiting message now |
| M | menu: refresh sessions, pair again, quit |
| hold ESC three seconds | leave the app (a hint and a countdown show after half a second) |

Each session shows its own conversation, both sides, loaded from the agent's host when you switch to it. The device is a
device of its own in the contract's sense: it speaks when it is the one the person last talked to that session from, or
when it is pinned (the pin is set from another client), and lines that wait for it are read when you open the session.
A message sent while an agent is mid-task shows "Not read yet" until the agent has read it; N has it read at once
(programs that have a send-now key).

## Install or update

Copy this folder to the device and run, on the device:

```
sudo sh install.sh
```

It installs one package (`python3-zbar`, the QR reader) when it is missing, copies the app to `/opt/herdr-voice-handheld`,
and, when the device has a launcher folder (`LAUNCHER`, default `/usr/share/APPLaunch`), adds a tile there: the
`.desktop` file, a start script and an icon. The app runs as the logged-in user, never as root.

What it keeps, per user, in `~/.config/herdr-voice-handheld/`: `config.json` (server address, device id, last session),
`ca.crt` (the server's certificate authority) and `key` or, with a PIN, `key.enc`. The server address is written by
pairing; `config.example.json` shows the format. `client` is the id the server and the hosts' shared note know this device
by: give each device its own. Recordings and reply audio only ever sit on the RAM disk (`$XDG_RUNTIME_DIR`) and are
deleted after use; the two-minute limit keeps a recording under 23 MB there. While it runs, the app writes to its storage
only when you pair, set a PIN, pick a different session, or choose "Pair again". Errors go to `$XDG_RUNTIME_DIR/hvc.log`.

## Tests

- `python3 tests/test_api.py` runs the app's server calls (`hvc/api.py`) against `tests/mock_server.py`, a stand-in for the
  server, on any machine with Python 3 and `cryptography`. Scratch files go to `$HVC_TEST_DIR` or a temporary folder.
- The server's own tests (`server/tests/handheld.test.ts`) run the same client code against the real server, through
  `tests/against_server.py`.
- `tests/device_*_test.sh` are smoke tests that need the device: they drive the app against the stand-in server with a
  fake screen file, a key FIFO and their own config folder, so the real screen, keyboard and settings are untouched, and
  leave numbered screenshots. Run them as the desktop user with `XDG_RUNTIME_DIR` set.
  `sudo python3 tests/device_keys.py` presses keys on the real keyboard device and saves the real screen as a PNG.

## What changed with the server

The server now delivers the agent's spoken lines on the device's stream (`/api/announcements`) instead of in the answer
to `/api/say` and `/api/collect`; `/api/collect` says only whether the agent is still working, and what it asks. The app
already played what arrived on the stream, so the only change is that the person's own words sent from another device
(`kind: "me"`) are shown as the person's. The configuration folder and the default device id lost the earlier product
names.

## Not verified

- Anything on the device against this server: the earlier prototype's device trials were against the earlier server.
- The camera reading a QR code off a screen; speech recognition quality from the device's microphone; how loud replies are.
- The push-to-talk button's key code; what the launcher's auto-lock does while the app is open.

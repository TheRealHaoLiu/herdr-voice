# herdr-voice

Talk to coding agents that run in herdr-core (`hc`) terminals, and hear what they
choose to say back: from a phone, a Mac, a web page or a small handheld device, moving between
them in the middle of a conversation.

**Status: starting over in one place.** herdr-voice began as several separate experiments. This
repository brings them together under one contract. The parts below are moved in one at a time,
each against the contract, and this file says which are here and how far each has been tried. Start
with the host commands: see [`host/README.md`](host/README.md), and `sh host/tests/run.sh` for their
tests.

- [`CONTRACT.md`](CONTRACT.md): how every client behaves, and how clients, hosts and agents
  talk to each other. Read this first.

## Planned layout

| Folder | What | Here yet |
|---|---|---|
| `host/` | The commands that run next to the agents, and the standing instruction | yes |
| `programs/` | One description per agent program (Claude Code, Codex, opencode) | yes |
| `speech/` | Shared code for transcription, voice and the rules that need the sound | no |
| `ios/` | The phone app | moved in, slimmed down and sending through `hear`; in use on one phone |
| `android/` | An Android app, shaped like the phone app | a first app, tried on one device: one machine, its threads, hold a button to talk with the words shown as they are heard, replies read aloud on the device, with the screen off too; two screens used as two; and a second mode as a client of the server, like its web page; much of what the phone app does is still missing (`android/README.md`) |
| `mac/` | A Herdr mod and a small native helper | the helper is in use on one Mac (talk key, floating panel, the voice, and it starts the server); the mod's read-only thread panel has not been run |
| `server/` | An optional gateway for a web page and thin clients | moved in and following the contract; in use on one Mac, started by the Mac helper, with real agents and the page in a browser |
| `clients/` | Thin clients for other devices | one, for a small handheld Linux device; not yet tried on the device |

The earlier server, with its Mac app and web page, is at
[herdr-voice-server](https://github.com/TheRealHaoLiu/herdr-voice-server) until its part has
moved here.

## Licence

Apache-2.0. See [`LICENSE`](LICENSE).

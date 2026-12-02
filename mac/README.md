# Mac client

Two parts, each doing what the other cannot. Neither holds rules: those are in the host commands
(`../host/`) and the shared Swift package (`../ios/Core`), as [CONTRACT.md](../CONTRACT.md) says.

| Part | What | Where |
|---|---|---|
| `mod/` | a Herdr mod: shows the voice thread of the focused terminal beside it, both sides. Display only. | inside the Herdr window |
| `helper/` | an app with no Dock icon and no menu-bar item: the system-wide talk key, the microphone, transcription and the voice; its face is a floating panel (state and words while talking, also over full screen) with a right-click menu and a settings window; also the speech worker for the server (`../server/`) on this Mac | outside Herdr, so the key works while another app is in front |

How they fit:

- **Herdr's focus decides who hears the person.** The helper asks the Herdr window which terminal
  has the focus at the moment the talk key goes down; the mod shows that terminal's thread.
- **The record on the host is the only thing they share.** The helper's message goes through the
  host's `hear`, which writes it to the thread's record; agents write theirs with `say`. The mod
  reads the same record and shows both. The two never talk to each other.
- **The heard marks and the pin** live in herdr-core's note on each host, written by the helper
  (and by every other client); the mod does not use them.

Install the mod as `mod/README.md` says, build the helper as `helper/README.md` says, and make sure
each host has the host commands (`../host/install`).

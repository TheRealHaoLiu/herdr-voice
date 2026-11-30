# herdr-voice mod (Mac, read-only slice)

A Herdr mod that shows the voice thread of the focused terminal in a panel on the right.
It only displays. It does not speak, record, send or mark anything.

## What it shows

- Each line of the thread, oldest to newest, newest at the bottom. At most the newest 200.
- Who spoke: the agent (the theme's "working" colour), you (the theme accent, a raised card
  that is indented), or an announcement (the "blocked" colour). All colours come from the
  app theme, so light and dark both work.
- A short local time, the words, and the file name when a file is attached.
- A line another agent wrote into this thread with `say --to` reads "from <that terminal's
  name>" (or its address when the name is not known).
- Plain messages when no terminal has the focus, when the terminal has no thread yet, and
  when the record cannot be read (with the reason).

## Where the record is read

`DATA_DIR` at the top of `herdr-voice/main.js` (default `~/.local/share/herdr-voice`). The file
is `threads/<terminal id>.tsv` inside it. Herdr has no setting for mods, so change the constant
and save: Herdr reloads the mod.

- Local terminal: re-read when the folder changes and when the focus changes.
- Remote terminal (`machine/t7`): `threads/t7.tsv` in the same folder on that machine, read on
  focus change and every 4 seconds while it keeps the focus. The timer does nothing while the
  Herdr window is not visible.

## Install and remove

Install: copy the folder, then Herdr docks it by itself the first time it sees it.

    cp -R herdr-voice ~/.config/herdr-app/mods/herdr-voice
    herdr-app check ~/.config/herdr-app/mods/herdr-voice
    herdr-app status

Remove: delete the folder. A layout that already holds a copy of the mod will show an empty
slot until you remove that block (or switch layout).

    rm -r ~/.config/herdr-app/mods/herdr-voice

## Placement

`herdr-voice/mod.json` says where it first appears: `"place"` is `right`, `left`, `top`,
`bottom` or `none`, and `"size"` is the width (or height) in pixels. These are read the first
time Herdr sees the folder. After that the layout decides: change the layout block's size with
the layout's own commands (for example `layout.resize`), or use `"place": "none"` and put the
mod in a layout of your own.

## Tests

    bun herdr-voice/test/parse.test.js      (node works too)

`herdr-voice/parse.js` holds the pure parsing and line model; `test/say-output.tsv` was written
by the real `host/say` command (only the attached file's folder was shortened).

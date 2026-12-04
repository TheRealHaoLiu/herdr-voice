# Program descriptions

One plain-text file per agent program, named with herdr-core's own key for it:
`claude-code`, `codex`, `opencode`. The host commands (`host/hear`) read these and hold no
knowledge of any one program. Adding a program is adding one file here.

## Format

`key=value` lines. A line that starts with `#` is a comment. A file is read with `sed`, one key
at a time, and is never run or sourced. The last line for a key wins. Spaces around the value
are dropped. An unknown key is ignored.

Values that are key sequences are space-separated key names as `hc keys` takes them: `enter`,
`esc`, `space`, `right`, `ctrl+enter`, or a single character. A name may hold letters, digits,
`+`, `_` and `-`, and may not start with `-`. A sequence with anything else is treated as absent.

| Key | Meaning | When absent |
|---|---|---|
| `allow` | keys that answer a permission prompt with Allow | `--answer allow` is refused |
| `deny` | keys that answer a permission prompt with Deny | a message is not sent while a permission waits, and `--answer deny` is refused |
| `now` | keys that make the program take a waiting message at once | `--now` is refused |
| `slash` | how a slash command is entered; `keys` means typed key by key, then enter | typed slash commands are refused |
| `hookfile` | the settings file, in the program's configuration folder, that holds its hooks (`host/hooks`) | the program has no hook |
| `configenv` | the variable that names the configuration folder, read from the program's own process | the default folder |
| `configdir` | the configuration folder when the variable is not set (`~` is the home folder) | without the variable, no hook |

A program with no file is not supported: nothing is pressed for it.

## Stopping a turn

There is no stop key in a description. Stopping a turn is herdr-core's own `hc interrupt` for
every program, and `hear --stop` uses it.

## What each file records, and what "tried" means

The comments in a file say what is known about the program: what has been tried, what has not,
how the pending request is read (herdr-core's own words for Claude Code; read off the screen for
the other two in the earlier server), and what the program asks while it starts.

"Tried" means a person or a front end ran that key or command against the real program and
saw it work. "Not tried" means the value comes from the program's screen or documentation and
has not been run. Do not write "tried" without having run it; write what you saw, and the
program's version if you know it.

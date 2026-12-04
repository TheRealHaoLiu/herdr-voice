# host

The commands a host runs for herdr-voice, and what installs them. They follow
[CONTRACT.md](../CONTRACT.md). `say` and `hear` are POSIX `sh` and use only POSIX tools (sed, awk, tr, cut,
cksum, date, mkdir, mv); neither needs anything installed. `hooks` is POSIX `sh` too, and reads and writes the
programs' JSON settings with `python3`.

| File | What |
|---|---|
| `say` | what an agent runs to speak |
| `hear` | what a client runs to deliver the person's words to an agent, and to answer, stop and so on |
| `hooks` | checks, puts in place or takes out the hook that runs `say --forgot` in an agent's program (needs `python3`) |
| `instruction` | the standing instruction, with `{say}` and `{yes}` placeholders |
| `install` | `install <target-dir>` copies the above and `../programs/` into a directory |
| `tests/` | `sh host/tests/run.sh` |

## The data directory

Both commands keep everything in one directory: `$HERDR_VOICE_DIR` if it is set, otherwise the
directory the script itself lives in. An installed copy is therefore self-contained.

| Path | What |
|---|---|
| `say`, `hear`, `instruction` | the commands and the instruction text |
| `programs/<key>` | one description per agent program (see `../programs/README.md`) |
| `config` | settings, one `KEY=value` per line |
| `threads/<terminal>.tsv` | the record of one thread |
| `threads/<terminal>.primed` | the version of the standing instruction that thread has had |
| `files/<terminal>/` | files agents attached with `--show` |

`install <target-dir>` needs the target (there is no default), creates it with mode 700, copies
`say`, `hear` (mode 700), `instruction` and the descriptions, and leaves `config`, `threads/` and
`files/` alone. Running it again is harmless. The target path may hold only letters, digits and
`. _ - / + ~`; anything else (a space, a quote) is refused with exit 2, because the instruction
tells agents to run `<target>/say "<words>"` unquoted.

## Config keys

| Key | Default | Read by | Meaning |
|---|---|---|---|
| `KEEP` | `50` | say | lines kept per thread; `0` no limit; `none` no count limit, and `say --heard` removes what was heard |
| `DAYS` | `7` | say | days kept; `0` no limit |
| `ECHO` | `0` | say | `1`: after a plain, `--show`, `--announce` or `--to` call, print the words on one line |
| `YES` | `Oscar Kilo` | hear | the phrase for yes in the standing instruction; only letters, digits, spaces, hyphens and apostrophes are kept, 40 characters at most |

Unreadable values are ignored. The environment variable `HERDR_VOICE_PAUSE` (seconds, default
`0.6`) sets the short waits in `hear`; the tests set it to `0`.

## say

```
say "<words>"                                      an agent speaks; the thread is $HC_TERMINAL_ID
say --show <file> "<words>"                        the same, with a picture or file (10 MB at most)
say --announce "<words>"                           the same, read aloud whatever thread is open
say --to <terminal> "<words>"                      speak into another thread, on purpose
say --me --terminal <t> --device <id> "<words>"    a client records the person's own words
say --heard <seq> --terminal <t>                   a client: lines up to <seq> were heard
say --forgot                                       a hook: the program lost the standing instruction
```

Each call adds one line to the record. The record is tab-separated:
`<seq> <unix seconds> <agent|me|announce> <from or -> <attached file or -> <words>`. Tabs and
newlines in the words become spaces and other control characters (escape sequences, bell, delete)
are dropped. `seq` only counts up. Writes are under a lock, then the record is trimmed by `KEEP`
and `DAYS`. The lock is a file that is complete when it appears (it holds the pid of the call that
has it); a call that dies leaves a lock any later call breaks, one at a time. Output: nothing, except the words when `ECHO=1` (never for `--me`
or `--heard`). Exit: 0 done, 2 wrong use, 3 could not do it.

**`--forgot`** is run by a hook of the agent's own program when a new session starts, or the
program has cleared or compacted its context, and so may not have the standing instruction. It removes the thread's
`.primed` marker and does nothing else: no line in the record, no output, nothing sent to the
agent. The next message through `hear` then carries the instruction again. The thread is
`$HC_TERMINAL_ID` (or `--terminal`); with neither it does nothing and exits 0, so the same hook is
harmless in a session that runs outside herdr-core. How to set the hook up is in the program's
description under `../programs/`.

## hear

```
hear --terminal <t> [--device <id>] [--typed] [--interrupted "<last words heard>"]
                    [--unheard <n>] [--image <path>] [--] "<words>"
hear --terminal <t> --answer allow --shown "<request the person saw>"
hear --terminal <t> --answer deny [--shown "<request the person saw>"]
hear --terminal <t> --now
hear --terminal <t> --stop
hear --stdin ...        the free texts come from standard input
```

`<t>` is the terminal's herdr-core address. Use `--` before words that might start with `--`.
Every argument is checked; nothing from the arguments is run by the shell or taken by `hc` as an
option.

**`--stdin`.** The free texts (`<words>`, `--interrupted`, `--shown`, `--image`) are read from
standard input instead of the arguments, one per line, each line `<name><TAB><value>` with the
name `words`, `interrupted`, `shown` or `image`. A value runs to the end of its line. An unknown
name, a name given twice, a line without a tab, an empty input, and a field given both here and
as an argument are wrong use (exit 2). Every remaining argument is then a fixed token (a flag, a
terminal id, a device id, a number), so a client that calls `hear` over ssh needs no quoting for
whatever shell the account has. The values are checked and cleaned exactly like the arguments.

**Words.** Tabs and newlines become spaces, other control characters are dropped, the words are
trimmed and cut to 4000 characters. Every cut counts UTF-8 characters, whatever the locale, and
never ends inside a character. Spoken words (no `--typed`) are tidied with the two rules of
the contract: the sounds um, uh, er, erm are dropped, and a word or phrase (up to six words) said
twice in a row is kept once. Both only delete, and numbers are left alone. Typed words are never
tidied.

**The message.** `[voice; <notes>] [image: <path>] <words>`. Notes, in this order: `typed`,
`interrupted after: "…<words>"`, `N spoken lines not heard` (`1 spoken line not heard`). Without
notes the tag is `[voice]`. The first message to a thread, and the first after the instruction's
wording or the `YES` phrase changed, or after a slash command, ends with two spaces and the
standing instruction. The person's words (tidied, no tag) are written to the record through
`say --me`, so there is one writer of the record.

**Slash commands.** With `--typed`, words that match `/name` or `/name arguments` (letters,
digits and `_ : - . @ = , + /` in the arguments, 200 characters at most) are typed into the agent
key by key and then `enter`, as the program's description says (`slash=keys`). No tag, no
instruction; the thread's `.primed` marker is removed so the next message carries the instruction
again. A typed message that starts with `/` but does not match is refused. Without `--typed` a
message is never a command.

**Blocked agents.** Blocked on a permission, a message first presses the program's `deny` keys,
waits briefly, then reads the status again: if the terminal is still blocked (another request is
on screen), nothing is sent or recorded and the answer is `denied-not-sent`. Blocked on anything else, or reporting no agent program, nothing is sent.

**`--answer`** works only when blocked on a permission and the program has the key. `--answer allow`
needs `--shown` (without it: wrong use, exit 2, nothing pressed); `--answer deny` may omit it. The
request is compared to the current one (the status message without a leading `approve `,
whitespace collapsed), in full: if they differ nothing is pressed and the current request is
returned, cut to 400 characters for display only. **`--now`** needs a `now` key and a working agent. **`--stop`** runs `hc interrupt`,
up to 5 times with a short wait, while the agent still reports `working`. There is no stop key in
a description: stopping is herdr-core's own.

### Output

One line on stdout. The first word is the status; switch on it. Detail may follow.

| Line | Meaning | Exit |
|---|---|---|
| `sent` / `sent instruction` | the message was sent; the second form carried the standing instruction | 0 |
| `denied-sent` / `denied-sent instruction` | a waiting permission was denied, then the message was sent | 0 |
| `denied-not-sent <reason>` | a waiting permission was denied, but the terminal is blocked again (a new request); the message was NOT sent and not recorded | 0 |
| `command` | a slash command was typed and entered | 0 |
| `answered allow` / `answered deny` | the keys were pressed | 0 |
| `changed <request>` | the request is not the one shown; nothing pressed; this is the current one | 0 |
| `now` | the send-now keys were pressed | 0 |
| `stopped presses=<n>` | the turn stopped | 0 |
| `not-sent <reason>`, `not-answered <reason>`, `not-now <reason>` | a normal refusal, nothing pressed or sent | 0 |
| `not-stopped not-working` | there was nothing to stop | 0 |
| `not-stopped still-working` | five presses did not stop it | 3 |

Reasons: `empty` (nothing left after tidying), `bad-command` (typed, starts with `/`, does not
match), `busy` (a slash command while working), `blocked-<kind>` (`blocked-question`,
`blocked-auth`, `blocked-permission`; `blocked` when no kind), `no-agent` (herdr-core reports no
agent program), `no-program` (no description for it), `no-key` (the description lacks the key),
`no-slash`, `not-blocked`, `not-working`.

Errors go to stderr with no stdout line. Exit 2 is wrong use (a bad argument, nothing to do),
exit 3 is a failure (`hc` failed, no instruction file, a failed send). A failed send leaves the
`.primed` marker as it was, so the next message carries the instruction again. The person's words
are written to the record only once they are sent, so a message that failed and is tried again
is not there twice.

### Status text

The status reader decodes JSON `\uXXXX` escapes to UTF-8, surrogate pairs included, so a request
that holds one compares equal to the same text the client was shown. A lone surrogate is left as
written.

## hooks

```
hooks --terminal <id> [--check | --diff | --fix | --remove]
hooks --program <name> --config <dir> [--check | --diff | --fix | --remove]
```

An agent's program has the standing instruction only from the message that carried it: a new session, `/clear` and a
compaction leave it without. A hook of the program runs `say --forgot` then (see `say`), so the next message carries it
again. `hooks` keeps that hook in place.

**Which file.** With `--terminal`, the program is the one herdr-core names in the terminal's status (`app`), and the
folder is the one that program reads: the variable its description names (`configenv`), read from the environment of
the program's own process (`foreground.pid`; `/proc/<pid>/environ` on Linux, `ps -E` on macOS), else the description's
default (`configdir`). The file is the description's `hookfile` in that folder. So the same pane reports
`~/.claude-work/settings.json` when its Claude Code was started with `CLAUDE_CONFIG_DIR=~/.claude-work`, and nothing
about any one machine is built in. `--program` and `--config` name both by hand. A program whose description has no
`hookfile` has no hook (`no-hooks`).

**The hook.** In the file, under `hooks.SessionStart`, one group with the matcher `^(startup|clear|compact)$` and one
command: `[ -x <say> ] && <say> --forgot >/dev/null 2>&1; exit 0`, where `<say>` is this folder's `say` (under `~` when
it is in the home folder). A resumed or forked session keeps its conversation and is left out. Any other hook that runs
`say --forgot` (an older `PostCompact` one) is a voice hook too.

**Output**, one line, exit 0:

| Line | Meaning |
|---|---|
| `ok <program> <file> <from>` | the hook is there, and no other voice hook |
| `missing <program> <file> <from>` | no voice hook |
| `old <program> <file> <from>` | a voice hook, but not this one |
| `no-config <program> <dir> <from>` | the folder does not exist: the program is not set up there; nothing is made |
| `no-hooks <program>` / `no-agent` | nothing to do |
| `fixed <program> <file> <backup or ->` / `removed …` | `--fix` / `--remove` changed the file |
| `unchanged <program> <file>` | `--fix` / `--remove` found it already right |

`<from>` is `env`, `default` or `given`. `--check` is the default and changes nothing; `--diff` prints what `--fix` would
change as a unified diff and changes nothing. `--fix` and `--remove` change only voice hooks: every other setting and
hook stays, in its order. The old file is copied beside itself first (`<file>.bak-herdr-voice-<time>`, its mode kept),
and the new one is moved into place. A file that is not a JSON object is left alone (exit 3). Codex asks the person to
trust a new or changed hook before it runs it. Exit: 0 done, 2 wrong use, 3 could not do it (no `python3`, herdr-core
did not answer, a file it cannot read or write).

## Limits

- `say` trusts the terminal id it is given (`$HC_TERMINAL_ID` or `--terminal`). That keeps
  accidents out (an agent writing into the wrong thread by mistake). It is no protection against a
  program that lies about its id on purpose.
- The filler list of the tidying (um, uh, er, erm, and the number words that are never collapsed)
  is English. Speech in another language is not tidied by it.

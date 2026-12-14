# The herdr-voice contract

This file says how every herdr-voice client behaves and how clients, the machines agents run on,
and the agents themselves talk to each other. A client that follows it can be swapped for any
other in the middle of a conversation.

Status: the host commands are built (`host/`, `programs/`) and a first version of each client is here;
`README.md` says how far each has been tried. It was written by taking what
worked in several separate experiments (a Mac app with a server and a web page, an iPhone app
that connects over SSH, a client for a small handheld Linux device) and choosing one behaviour
where they differed. Sections marked **Proposed** are not decided.

## Words

| Word | Means |
|---|---|
| program | The agent software, also called a harness: Claude Code, Codex, opencode. herdr-core's word. |
| agent | One running instance of a program in a herdr-core terminal. |
| thread | The voice conversation with one agent: the person's words and the agent's spoken lines. |
| client | Something a person talks and listens through: the phone app, the Mac client, the web page, a handheld device. |
| host | A machine agents run on. It runs herdr-core. |
| device | One installed client. A person usually has several. |

## What it is for

- **Moving between clients is the first requirement.** A person starts a conversation at a desk,
  continues it on a phone in another room and ends it on a headset. The behaviour is the same on
  every client, and every client sees the same thread.
- **Speaking costs as little as possible.** Each spoken line is a command the agent runs, which
  costs one more pass over its conversation. The contract adds nothing on top of that, and avoids
  it where it can (see "The standing instruction").
- **Only herdr-core agents.** A program is supported when herdr-core reports a working state for
  it. There is no fallback for anything else.
- **Speech stays on the person's own devices.** No audio and no text goes to a speech service.

## Two channels

An agent has two ways to answer, and they are kept apart on purpose.

- **Spoken.** The agent runs the speak command with what it would say out loud. The spoken words
  are the answer, as short as the answer allows.
- **Written.** The agent's normal output in its terminal. It holds only what does not work
  spoken: tables, code, commands, file paths, long lists. It does not repeat what was said, and
  when something is put there the spoken words say so.

A person away from the terminal follows the spoken channel and looks at the written one when
the agent says there is something to see. Asking for a spoken answer also changes how an agent
talks, to something closer to conversation, and that is wanted.

**Every client that shows a terminal also shows the thread's spoken lines beside it**, both
sides, so nothing said is hidden from someone sitting at the terminal. The speak command can
also print its words back so they appear under the command. That is a setting, off by default:
the terminal already shows the command with the words in it, and printing them back makes the
agent read every spoken line twice.

## The person's words

- Every message from a client starts with `[voice]`, whether it was spoken or typed there. The
  agent never needs to know which client or device it came from.
- Notes go inside the brackets:

  ```
  [voice] <words>
  [voice; typed] <words>
  [voice; interrupted after: "…the last few words that were read out"] <words>
  [voice; 2 spoken lines not heard] <words>
  ```

  `[image: <path>]` after the tag is a picture the person sent.
- A typed message is treated like a spoken one, with one difference: its yes is a real yes.
- Text typed straight into the terminal carries no tag.
- **Slash commands.** In every client that has typing, a typed message that starts with `/` is
  passed to the agent as a command: no tag, nothing spoken back. A spoken message is never a
  command.
- **Tidying.** Two rules, applied to spoken messages on every client, and nothing else: sounds
  that are never words ("um", "uh", "er", "erm") are dropped, and a word or short phrase said
  twice in a row is kept once. Both only delete. No model rewrites what the person said: the
  reader is an agent that copes with untidy speech, and a rewritten instruction is a risk.

## The agent's words

```
say "<words>"                      an agent speaks in its own thread
say --show <file> "<words>"        the same, with a picture or file shown to the person
say --announce "<words>"           the same, read aloud whatever thread the person is in
say --to <terminal> "<words>"      speak into another thread, on purpose
```

- The command lives on the host and has no dependencies beyond a POSIX shell.
- An announcement is for being done, being blocked, or needing the person. Never for progress.
  It is read after the line being read has finished, starting with the agent's name.
- A line written with `--to` is shown and read as coming from the agent that wrote it.

## The record

The thread lives on the host, next to the agent, so every client reads the same thing.

- One record per thread, keyed by the agent's herdr-core terminal. Each line holds a number that
  only counts up, a time, who spoke (the agent, the person, an announcement), where it came
  from, an attached file if any, and the words.
- The person's own words are written to the record too, so every client shows both sides.
- A record is trimmed to a number of lines and a number of days. Both are settings.
- What has been heard and which device is pinned are kept in herdr-core's own shared notes on
  each host, not in any client.
- Which agents have had the standing instruction is kept on the host beside the record, because
  the host command that sends the instruction is the one that has to know (**Proposed**; it was
  first planned for the shared notes).

## Which device speaks

1. **A pinned device speaks for everything**, whatever the person types or talks from. Pinning
   is what makes this possible: hands on a desk keyboard, the voice in a headset that belongs to
   the phone.
2. With nothing pinned, the device the person most recently talked from speaks, for every
   thread (**Proposed**; the alternative is thread by thread). A signal that moves a device's
   reading to a thread (below) counts as talking from that device. With a device pinned, such
   a signal moves nothing and the client says so.
3. If that device is offline, nobody speaks and the line waits as unheard on every device.

On any one device:

- **One voice at a time.** One thread is the speaking thread. Lines for every other thread wait
  as unheard, and opening a thread reads what was missed, in order.
- **The reading moves only on a signal** on a client that follows which agent's pane the
  person is in (the Mac helper). Going to another pane moves nothing: the thread being read
  keeps being read, and its later lines too. The signals are talking to an agent, a quick
  press of the talk key in a pane that is not being read, and a click on that pane's count of
  waiting lines. The reading then moves to that pane's thread and its waiting lines are read,
  oldest first. An announcement is read whatever thread is open, as before.
- **A thread's lines are read in the record's order.** An announcement goes in front of other
  threads' waiting lines, never in front of an earlier waiting line of its own thread. On the
  Mac helper, an announcement that was read to its end while earlier lines of its thread were
  unheard is not read again when that thread's lines are read, and the pane's count of waiting
  lines leaves it out.
- A line counts as heard when it starts playing. When the person sends a message in a thread,
  every earlier line in it counts as heard, on every device. The message says what was not
  heard: where a line stopped when the person talked over it or the reading moved away from
  it, and how many lines it marks as heard that were never read. A line that was cut is not
  read again; the note carries its last words instead.
- **Talking over a reply** pauses it. What happens next depends on how the recording ends:
  - Sending the message drops the rest of that reply and that thread's waiting lines, and the
    message carries a note of how far the person heard.
  - Cancelling the recording resumes the reply where it stopped.
  - A quick press with nothing said skips the reply: it is not read again, and reading goes on
    with the next waiting line. On the Mac helper this holds in the pane of the thread being
    read; in another pane the same press moves the reading there (above). A click on the count
    of the pane whose line is being read skips that line too; that count includes the line
    being read. When that line is an announcement of a thread that is not being read, the
    click is also a signal: the reading moves to that thread. (The handheld client has not
    been checked against this rule.)
- A mute silences the whole client. Lines that arrive meanwhile stay unheard.

## Saying yes, and stopping

Speech-to-text turns silence and short noises into words such as "thank you" or "yeah", and a
phantom "yeah" reads as approval.

- **Allow is a tap, never a spoken word.** A permission request is answered on a card. A message
  spoken while a card waits means no.
- **The spoken yes is a phrase the person chooses**, "Oscar Kilo" to start with. The standing
  instruction names it and tells agents that a message consisting only of a short word such as
  yes, yeah, okay or thank you is to be asked again.
- **Phantom messages are not sent**: a clip that is near silent, or a transcript that is nothing
  but one of a fixed list of phantom phrases.
- **A second phrase stops the agent**, "Sierra Tango" to start with. When a whole spoken message
  is that phrase, the client stops the agent's current turn and sends no text. Stopping the agent
  and silencing the voice are different controls.

These three are judged on the message as it was heard, before tidying (a sound that is never
a word does not stop a phrase from being recognised), and the phantom guard
needs the sound itself. So they run where the speech is transcribed, in code shared by every
client that transcribes.

## Talking without looking

For a recording started with no finger on the screen (a headset button):

- It works like a walkie-talkie: the person starts the recording and the person ends it.
- The destination's name is spoken at the start, so a wrong destination is heard at once.
- A long silence ends the recording. Silence is measured in words, not in loudness. What was
  said is then kept in the thread, marked as not sent, with a way to send it: a message sent by
  mistake is worse than one said twice.
- It starts only with a command no device sends by itself (on a headset, the double press). Play and
  pause never start one, because headsets and cars send them unasked.
- While a line is read aloud, next track interrupts it and starts a recording as everywhere else.
- Previous track stops the reading and drops what waits in the speaking thread, which does not move;
  the person's next message to that thread says what was not heard.

## The standing instruction

Nothing is installed in a program. The first `[voice]` message to an agent carries the standing
instruction, and it is sent once more when its wording changes or the agent has lost it.

An agent loses the instruction when its program compacts or clears its context. Nothing is sent
to the agent when that happens: an idle agent stays idle. The program's own hook tells the host
that the instruction is gone (`say --forgot`), and the next `[voice]` message the person sends
carries it again. A program with no such hook keeps the older behaviour: the instruction comes
back after a slash command sent through a client, or when its wording changes.

The instruction covers, as rules and never as judgement calls:

- what `[voice]` and the notes in the brackets mean;
- the speak command, `--show` and `--announce`, and the two channels;
- the phrase for yes, and that a bare yes-like word is asked again;
- **narration:** for a request of more than a couple of steps, one short spoken line as each
  major step starts. The line is sent together with the first command of that step, not as a
  step of its own, so narration costs no extra pass;
- **acknowledgement:** a message that arrives in the middle of a task gets a few spoken words
  first, then the task carries on;
- never to answer with an on-screen form or a multiple-choice tool: ask in plain words.

**Always speaking is not a switch.** An agent that has the instruction speaks answers to
`[voice]` messages. A person who wants every reply spoken, including replies to text typed in
the terminal, tells the agent so in plain words, and tells it to stop the same way. This only
works for an agent that already has the instruction, since that is where it learns the command.

## Programs

Everything that differs between programs lives in `programs/`, one description per program,
named with herdr-core's own key for it. A description says which keys answer Allow and Deny,
which key stops a turn, which key makes the program take a waiting message at once, how a slash
command is entered, and what the program asks while it starts. Clients and host commands read
these and hold no knowledge of any one program. Adding a program is adding one description.

Claude Code is the program this has been used with most. Codex and opencode are to be
supported; what is known about each is recorded in its description, with what has and has not
been tried.

## Where the rules run

Clients are a microphone, a speaker and a screen. The rules that are about text run on the
host, in two commands that every client calls over its connection to the host: `say` for the
agent's words (above) and `hear` for the person's words.

```
hear --terminal <t> [--typed] [--interrupted "<words>"] [--unheard <n>] [--image <path>] "<words>"
hear --terminal <t> --answer allow|deny [--shown "<request>"]
hear --terminal <t> --now
hear --terminal <t> --stop
```

With words, `hear` tidies them if they were spoken, adds the tag and the notes, writes them to
the record, adds the standing instruction when it is due, answers Deny first when a permission
request is waiting, and types the message into the agent. A typed slash command is entered as
a command instead.

The other three forms are a client's actions on an agent: answering a permission request,
making the program take a waiting message at once, and stopping the turn. They are on the host
because the keys differ between programs (**Proposed**). An Allow carries the request the
person was shown, in full; if the request on screen is a different one by now, nothing is
pressed, so nobody approves something they have not seen.

A client that reaches the host through a login shell does not put a person's words on the
command line: `hear --stdin` reads them from standard input, so no client has to quote speech
for a shell it does not know.

What stays with the code that transcribes, shared by every client that transcribes:
transcription, the phantom guard, recognising the phrase for yes and the phrase that stops, and
knowing how far a reply was heard. The pin and the heard marks are written by clients too.

## Clients

| Client | Shape |
|---|---|
| Phone | Connects to each host over SSH, with no server. Speech on the phone. |
| Mac | As native to Herdr as possible: a Herdr mod shows the thread beside the terminal, Herdr's focus decides which agent hears the person, and a small helper with no rules in it holds the system-wide talk key, the microphone and the voice. The key is system-wide so a person can talk to an agent while looking at another app. |
| Server | Optional. A gateway for clients that cannot transcribe or connect by themselves: a web page, a handheld device. It follows this contract like any client. |

How the Mac client and the server are built (**Proposed**):

- The Mac helper has no rules of its own. It takes them from the same shared code as the phone app,
  transcribes with the same model, and speaks with the Mac's own voice. It reaches other hosts
  through herdr-core, not through a connection of its own.
- The server reaches hosts through herdr-core too. For its clients, the rules that need the sound
  run in the server, since that is where their speech is transcribed. The speech itself is done by
  a worker on the same machine that takes jobs from the server over the loopback address; the Mac
  helper is meant to be that worker.

A voice client does not copy what the Herdr app already does. It has no terminal view.

### The phone app

Does: connect to hosts; list agents in two views (by status, and as a tree of host, space and
tab); start and end an agent; talk, by holding, by tapping, and from a headset button with the
phone locked (through a call the app places itself); read replies aloud, one voice at a time;
show what the agent wrote during a turn; Allow and Deny; pictures in both directions; a short
guided tour.

- **Voice:** the phone's own text-to-speech only, in one voice for every line, including the
  short ones. The person chooses it from the voices the phone offers to apps; with no choice made
  it is the best one installed. A downloaded voice is loaded when the app opens so the first line
  does not wait.
- **Lock screen:** the thread's name, Allow and Deny, and one button that mutes the whole app or
  stops the agent. No talk button there.
- **Notifications:** a permission request, and an announcement.
- **Context size and permission mode** are asked for with the program's own slash commands.

## Not doing

- A cleanup model for transcripts (see "Tidying").
- A separate, shorter spoken summary of a full written reply. It pays for every answer twice.
- Reading the agent's written reply aloud. It forces one text to serve both channels.
- A per-agent voice switch in any client.

## Open

1. The fallback when nothing is pinned ("Which device speaks", 2).
2. Whether a client's actions on an agent (answer, send now, stop) stay in `hear` or get a
   command of their own, and where "has had the instruction" is kept ("Where the rules run",
   "The record").
3. Whether herdr-core offers a slash command's output, or the permission mode, in a way a
   client can read.
4. What a Herdr mod can do for sessions on another host, where it cannot watch a folder.
5. Codex and opencode against the host commands: so far they have only been run with Claude
   Code.
6. Tidying in other languages. The sounds that are dropped are English ones, and two of them
   ("um", "er") are real words in other languages. Either the list follows the language of the
   transcription or it is a setting.
7. Keeping the rules the same in every language they are written in. They are in Swift for the
   phone and the Mac and in TypeScript for the server, checked against the same test cases, and
   parts of the Swift code are tied to the phone's own connection so other clients repeat them.
8. The phrase that stops and the phantom guard have no setting on the host, only the phrase for
   yes has. Two clients can disagree about them.
9. What an agent wrote during a turn is read when herdr-core reports the turn has ended. An agent
   that keeps helpers running in the background is not reported as ended, so nothing is read.

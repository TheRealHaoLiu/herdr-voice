# Mac helper

An app with no Dock icon and no menu-bar item that holds what the Herdr mod cannot: the system-wide
talk key, the microphone and the voice. Its whole face is a small floating panel that stays visible
over a full-screen Herdr window, with a right-click menu and a settings window. It is also the speech
worker for the server (`../../server/`) on the same Mac, and it can run that server itself (see "The server").
It follows [CONTRACT.md](../../CONTRACT.md) and has no rules of its own.
The thread is shown by the mod (`../mod/`); see `../README.md` for how the two fit.

Status: first phase. It builds, its library is tested against the real host commands with a stub
`hc`, and the `.app` bundle assembles. **It has not been run on a Mac yet**: no key, microphone,
Herdr focus or voice has been tried (see "Not tried" below). The speech worker alone has been run
from the built bundle against a sealed copy of the server (see "The speech worker").

## What it does

1. Hold the talk key (Option+Command held by themselves, by default) anywhere. The line being read
   pauses (what was heard of it so far is kept), the microphone opens, and the terminal focused in
   the Herdr window is looked up at that moment (`herdr-app status`, `herdr-app ls`, then `hc get` to
   check it runs an agent). If Herdr is not running or the focused terminal is not an agent, the
   recording is dropped and the helper says so. (The focus is also followed while idle, for the
   panel: see "The indicator".)
2. Let go. The sound is transcribed on this Mac (Parakeet through FluidAudio, as on the phone) and
   judged by the Core: too short, nothing heard, near silent, a phantom phrase, the phrase that
   stops the agent ("Sierra Tango"), or words to send. Pressing another key while holding cancels.

   What becomes of the paused line depends on how the press ended:
   - **Cancelled** (another key pressed while holding): the line goes on from where it paused. It
     also goes on when the press came to nothing through no choice of the person: no agent in focus,
     the microphone refused or failed, the transcription failed, or a phantom phrase.
   - **A quick press with nothing said** (too short, nothing heard, or let go before the microphone
     was up) depends on whose pane has the focus:
     - **The pane of an agent that is not the speaking thread** (or there is no speaking thread yet):
       a signal. The reading moves there (rule 4): this Mac becomes the device that speaks for that
       agent, it becomes the speaking thread and its unheard lines are read, oldest first. The old
       thread's line stops; nothing is skipped and nothing is said (no "too short"). With another
       device pinned, nothing moves and the panel says so (rule 4).
     - **The speaking thread's pane**: as before. The line is skipped. It is not read again (it stays
       heard) and the next waiting line is read. Nothing is said for a skip; the panel shows "Skipped"
       for two seconds and the event log has `skipped a line`. So each quick press skips one line.
       With no line being read, a quick press reads the speaking thread's unheard lines that nothing
       else would read (left by a message the machine refused or that failed: its queue was dropped,
       its lines were not marked heard); with none, it says what it always said.
     - A pane that is not an agent, or no pane: what it always did (the problem is said, the line goes on).
   - **A message sent to that line's thread**: the rest of the line and the thread's waiting lines
     are dropped, and the message carries the interrupted note made from what had been heard when the
     key went down. A message to another thread, and the stop phrase, are as before.

   A notice of the helper's own that is being read is paused the same way; it goes on only after a
   cancel and is dropped otherwise. (CONTRACT.md's line on talking over a reply is being brought in
   line with this rule by the coordinator.)
3. Words go to that machine's `hear --stdin` with the terminal, the device id and, when the person
   talked over a reply, how far they heard it. `hear` adds the tag and the notes, tidies, records,
   adds the standing instruction when due and denies a waiting permission first.
4. The thread talked to becomes the speaking thread. Its new agent lines are read aloud in the
   Mac's system voice (the one chosen in System Settings, Accessibility, Read & Speak; it may be a
   Siri voice), one at a time, and marked heard when they start (in herdr-core's note and with
   `say --heard`). Lines of other threads wait as unheard; their announcements are read next. A
   voice changed in System Settings is used from the next line on.

   **The rendered voice** (the default since this change). The system voice played live sometimes
   ends a line early (about 6 lines in 94, losing 4 to 7 seconds), and reading on from the last word
   puts a restart in the middle of a sentence. Rendered to a file with `say -o` the sound was whole
   every time (30 of 30). So a line is cut into pieces at sentence ends, each piece is rendered to a
   sound file first, and the pieces are played back to back: a pause can only fall between sentences.
   See "The rendered voice" below. A piece that cannot be rendered hands the rest of the line to the
   live system voice described next.

   **The live system voice** (`voiceEngine` set to `live`, and the rendered voice's fallback). The
   line is read live by `NSSpeechSynthesizer(voice: nil)`. If it cannot start, that line is read by
   `AVSpeechSynthesizer` in the best American English voice installed. When the system voice
   reports the end of a line as finished with letters or digits left after the last word heard, the
   rest is read on by a new synthesizer from the start of the last word reported (that word may have
   been cut, so it can be heard twice), up to 5 times a line; the client still hears one line, ended
   once. A voice that reported no word is never read on. The log says `voice: ended early (...)` for
   each such end.

   **The reading moves only on a signal.** Clicking into another pane in Herdr changes nothing
   about the reading: the agent being read finishes its line and its later lines are read; only the
   panel's title and count follow the click. The signals are: talking to an agent (above); a quick
   press in the pane of an agent that is not the speaking thread (rule 2); and a click on the
   panel's count while no line of the focused agent is read here (while one is, the click skips it;
   see "The count"). On the last two the focused agent becomes the speaking thread (`open`) and its
   unheard lines are read, oldest first; the old thread's line stops and its waiting lines stay
   unheard (the line that was cut had been marked heard when it started, as every line is, so it is
   not read again; how far it was heard is kept for the next message to that agent, see "What an
   agent learns of what was not heard").

   **A signal makes this Mac the speaker.** A quick-press signal or a count click makes this Mac the
   device that speaks for that agent, as talking to it from here does: the same note writes as after
   a message (this device is the one the thread last heard from, and its `seen` time is fresh),
   nothing new on the host. Unless another device is pinned (in the note of the agent's machine as
   last read, at most five seconds old): then the pin wins, nothing moves (a paused line goes on),
   nothing is said, and the panel shows "Pinned to <device>. Nothing moved." for six seconds. With
   this Mac pinned, a signal moves the reading as usual.

   **What an agent learns of what was not heard.** Each agent's reading remembers where it stopped,
   so the person's next message to that agent says what he has not heard and the agent can repeat it:
   - **A cut line.** When the reading moves away from an agent while one of its lines is read (a
     quick press in another pane, a count click, talking to another agent, the stop phrase to another
     agent), how far that line was heard is kept for that agent (the Core's `SilencedReplies`, as the
     phone keeps a silenced reading): its last words heard, or one line not heard when nothing of it
     was. The next message to that agent carries it as the `interrupted after` note, however much
     later it comes, unless that same line was read to its end in the meantime (possible only for a
     line that was not marked heard, such as an announcement read while earlier lines of its thread
     waited). Several cuts before a message: the newest words, the counts added (`Interruption.then`).
   - **Lines never read.** A message to an agent that has unheard lines which were never read and
     which this message marks heard (lines that only waited, or whose reading moved away) carries how
     many: `N spoken lines not heard`. The record is read again just before the message, so a line
     that came a moment before counts too.
   - **Talking over a reply**, as before: the line being read and that thread's waiting lines.

   The three make one note (`Interruption.combine`), and no line is counted twice: a cut line is
   marked heard (it is counted only as cut), lines queued or being read when the person talks are
   counted only by the talk-over note, lines read here without a heard mark are not "never read",
   and lines read before the message are heard. A message the machine refuses, or that fails, keeps
   what it would have said about cut lines for the next one (the waiting lines are counted again then).
   While a message is on its way, no line of its thread is queued or read, so a poll cannot start the
   old lines; once it went in, every earlier line counts as heard and only what the agent wrote after it
   is read. A refused or failed message just lets the thread's waiting lines be read as before.
   **The kept notes are in memory only: they are lost when the helper restarts.** The event log has
   `read: cut <thread> seq <n>, heard words H of W; kept for the next message to it: tail present|absent,
   unheard N` and `send: not heard before this message: kept from a cut …; never read N; note …`:
   counts only, never the words.

   Announcements use the agent's session name (see "The indicator"), as the panel does.

5. **Double tap: send now.** A message sent while the agent is working waits until the agent's
   current step ends. Tap the talk key twice quickly to make the agent take it at once (`hear
   --terminal <t> --now`). See "Double tap: send now" below.

6. While it runs it is the server's speech worker (see "The speech worker").

7. When its Server switch is on, it runs the voice server as its own child process (see "The server").

## The panel, its menu and the settings window

**The panel** is the only way in, so it is always shown (a "hidden" setting from an earlier build is
ignored). It sits bottom right of the screen with the menu bar by default, is on every space
including another app's full screen, never takes the keyboard focus and never makes the helper the
active app. A drag moves it; its place is remembered, and it comes back onto a screen when the saved
place is off every screen. With no screen at all it waits and is placed again when one comes back.
A click on the count of unheard lines (below) moves the reading to the focused agent, or skips the line of it being
read; any other plain click does nothing. A press becomes a drag only after the mouse has moved 3 points, so a click with a
shaky hand stays a click.

**The menu** opens on a right click or a Control-click on the panel, as a context menu of the
non-activating panel (`NSMenu.popUpContextMenu`), so the app in front keeps the focus as far as AppKit
allows. Top to bottom: Mute (silences the whole client; lines wait as unheard; the worker goes on,
since mute is about this Mac's own reading, not the service to other devices), Pin This Mac (this
device speaks for every thread), the status lines (the talk key, the speech model, speech for the
server, the last notice; "Herdr is not running" first while that stands, then a voice hook that needs the person
with Fix the Voice Hook…, see "Reaching hosts"), then a group of its own for the
server (Server, ticked while it is on; its status in a short line; Open the Web Page; Connect a Device…), Settings…,
Quit Herdr Voice. Its items are `PanelMenu.items` in the Kit.

**The settings window** ("Herdr Voice Settings", from Settings…) is an ordinary window that can show
over a full-screen space. Opening it makes the helper the active app; closing it gives the focus back
to the app that was in front. Settings… again brings the one window forward. Every control acts at
once, through the same code the menu uses, and the window is refreshed whenever the state changes, so
the menu, the panel and the window agree:

- Talk key: a pop-up with the five presets and the person's own key when one is stored, "Record a
  key…" (the recorder below), the key in use in words, and "Double tap: send now" with a line on
  what it does.
- Speaking: Mute, Pin This Mac, and where the system voice is chosen.
- Audio: a Microphone and a Speaker pop-up, with a line saying a choice applies from the next recording and the next
  line (see "The microphone and the speaker").
- Server: the switch "Run the voice server on this Mac" with a status line under it ("Running at
  https://127.0.0.1:8443/ (this Mac only)", or both addresses in the network mode, as the server's own `status` words
  it; "Stopped"; "Starting…"; or the problem, with the last lines the server printed when it stopped by itself). The
  status takes the lines it needs (up to five) and what is below it moves up. Port: a number field (1024 to 65534, as
  `herdr-voice-server port` checks; anything else is refused beside the field), saved in the state folder's `port`
  file, with a line saying that each device needs the new address after a change. Listens on: "This Mac only" or
  "This Mac and the local network" (the state folder's `mode` file, `local` / `network`), with a line saying the network
  is for phones and handhelds and that switching may make a new certificate, which paired devices have to install again.
  A change of port or mode while the server runs restarts it. Buttons: Open the Web Page (`https://127.0.0.1:<port>/`
  in the default browser, while it runs), Copy Access Key (to the clipboard; never shown, never logged), Connect a
  Device… (below).
- Indicator: "Move back to the corner" puts the panel at its default place and forgets the saved one.
- Status: the speech model, speech for the server, this device's id, and the event log's path with
  "Show in Finder".

What it shows is `SettingsSnapshot` in the Kit. The phrase settings stay `defaults` settings.

## The indicator

The panel is a visual indicator of the focus. Out of talking and hearing, its title always names the
agent whose pane has the focus in the Herdr window, never the agent being read and never the speaking
thread; with no pane, a pane that is not an agent, or Herdr not running, it says "Herdr Voice".

**The title** is "space · session", as the agents list in the Herdr window reads: the space in gray,
then the session name in bold. The space is the space whose tab holds that terminal (`herdr-app ls`,
`spaces[].name`). The session name mirrors the agents list as far as these commands allow: the tab's
name when someone named the tab (a name that is not just a number and not the program's name) and the
tab holds no other agent; else `hc get`'s `name`; else its `title`, without what an agent puts before
it (a status glyph or spinner, a `[ ! ]` mark) and only when it says something (not the terminal's id,
the program's name, a path or a `user@host` prompt); else the last folder of `cwd`; else the terminal
id. When the line does not fit, the space is cut first ("customer-port… · tests") and left out when
fewer than a few letters would show; the session name is cut only when it does not fit alone. The same
form names the agent while recording and hearing (the agent talked to). Spoken announcements use the
session name alone, without the named tab (`hc get`'s name, title, folder).

**The count.** When the focused agent has unheard lines, their number stands beside the title in a small blue button
("99+" above 99). The line of it being read here counts too (`VoiceClient.linesLeft`), though it was marked heard when
it started: "3" is the line being read and two waiting. The count is what a click would still read here: a thread's
waiting lines are read in the record's order (an announcement never passes an earlier line of its own thread, so the heard
mark never hides lines that still wait), and an announcement already read to its end here while earlier lines of its
thread were unheard is not counted and not read again (the heard mark steps over it once those lines are heard, as over a
skipped line; in memory only, so after a restart of the helper such a line is read once more). While that line is read, one click skips it, as a quick press
in its pane does (rule 2): it is not read again, the next waiting line is read, the panel shows "Skipped" for two
seconds and the count drops by one; on the last line the count is 1 and a click leaves nothing to read. When the line
skipped is an announcement of an agent that is not the speaking thread, the click is a signal as well (rule 4): that agent
becomes the speaking thread and its own unheard lines are read next, not the old thread's. A skipped line is never read
again, even when it could not be marked heard (earlier lines of its thread were unheard); the heard mark steps over it once
those lines are heard. Otherwise one
click on it is a signal (see rule 4 above): this Mac becomes the device that speaks for the focused agent, which becomes the speaking
thread, and its unheard lines are read. When it is the speaking thread already, its lines are read
here from now on (they waited when another device spoke for it). With another device pinned, nothing
moves and the panel shows "Pinned to <device>. Nothing moved." (a notice, never read aloud). The panel never activates, so the click neither makes the helper the active app nor takes the
keyboard focus; dragging the panel and its right-click menu are as before. It is shown out of talking
and hearing, also while muted.

**Following the focus.** Every second the helper runs `herdr-app status` (about 20 ms on the build
Mac, measured over twenty runs: median 21 ms, at most 27 ms); only when the focused pane changed does
it run `herdr-app ls` and `hc get --json <address>`, and those two again every five seconds for a new
name. Every command only reads, and all of them run off the main thread. The focused thread's record is
read every second, as the speaking thread's is (others every five seconds), so its count is current. A
focused agent becomes a known thread (its record is read; its announcements are read like any other
thread's). Each press's own lookup counts as a look too. The event log gets one `focus:` line when the
focus changes, never one per look.

What the panel shows, in a symbol and words:

- idle: a waveform, the focused agent (or "Herdr Voice") and the talk key; dimmed.
- muted: a struck-through speaker, the focused agent, and "Muted." before the talk key.
- recording: a red microphone and frame, the agent being talked to once the focus lookup has
  answered, and the words said so far (below). Up to three lines; the end of longer words is shown.
- hearing (transcribing after the key went up): "…" and "Hearing…".
- reading aloud: a speaker, only while the line being read belongs to the focused agent. While
  another agent is read, the idle waveform shows (the title stays on the focused agent).
- a notice (such as "Nothing was sent"): for six seconds ("Skipped": two), then the state again.
- standing problems, while they last: the speech model loading or failed, the talk key taken by
  another app, Herdr not running. The menu and the settings window have the details.

**"Herdr is not running".** The helper reads and writes this Mac's note over `hc connect` anyway (every five seconds,
and with the heartbeat every thirty); no call is added for this. When `hc` is not found the problem is set at once;
when `hc connect` cannot be started, ends, or stays silent before answering, it is set after two such calls in a row
(so one slow answer does not flash it); any answer from herdr-core, a result or an error of its own, clears it. It
shows in the panel like the other problems and as the first status line of the menu. The rule is `HerdrReach` in the
Kit; the event log has one line when it is set and one when it clears. While it stands, the server is not started:
switching it on says "The server needs Herdr, which is not running. It starts when Herdr is back.", and it starts by
itself when Herdr answers again (a server already running is left alone).

What it shows is `IndicatorState` in the Kit (tested without AppKit).

**Words while talking.** While the key is held, the samples so far are transcribed again with the
same Parakeet the talk key uses, at the phone's pacing (a pass every fifth of the time recorded,
0.7 seconds at least; clips under half a second are skipped), and shown in the indicator. They are
display only: never sent, judged or written anywhere. What is sent is the one transcription of the
whole recording after the key goes up, as before. Letting go stops the passes at once; the final
transcription waits at most for a pass already running. A failed pass is not reported. The passes
go through the person's lane of the shared model, so a server job waits for them too.

**Pictures.** To look at the indicator without running the app:

    HerdrVoiceHelper.app/Contents/MacOS/HerdrVoiceHelper --indicator-pictures <folder>

draws it off screen in every state, light and dark, one PNG each (`indicator-<state>-<light|dark>.png`
on a plain backdrop, `problem-herdr-not-running` among them; for the focus: `idle-focused`, `idle-no-agent`, a long
title and a long space, the count at 1, 12 and over 99, `reading` and `reading-another-agent`, `notice-pinned`; the
spaces, sessions and devices in them are invented), the settings window's content with example values
(`settings-light.png`, `settings-dark.png`, a chosen microphone that is not connected:
`settings-audio-missing-<look>.png`, and its Server section off, running and with a problem:
`settings-server-<off|running|problem>-<look>.png`; the sound devices in them are invented), and the "Connect a Device" window in both modes with an invented
link (`connect-<local|network>-<look>.png`), prints the file names and exits. It opens no window, no talk key, no
microphone, no voice, no hosts and no speech worker, loads no model and reads no setting.

## The microphone and the speaker

The settings window's Audio group chooses which microphone the helper records from and which speaker it reads lines
through. Each pop-up starts with `System default (<the default device's name>)`, then every connected device with input
channels (Microphone) or output channels (Speaker) by name; two devices with the same name are numbered (`USB Audio`,
`USB Audio (2)`) and told apart by their UID. A chosen device that is not connected stays listed and selected as
`<name> (not connected)`: the system default is used until it comes back, and it is used again then; an unplug never
forgets the choice. While the window is open the lists follow devices coming and going and the defaults changing
(CoreAudio listeners on the device list and on both defaults). A choice applies from the next recording and the next line;
a line being read is not moved. The choice is kept by the device's CoreAudio UID (`kAudioDevicePropertyDeviceUID`) and its
name, never by its numeric id (that changes when it is plugged in again); nothing stored is the system default. The rules
are `AudioDevicePopUp`, `AudioDeviceUse` and `AudioDeviceSetting` in the Kit, tested with a made-up device list; the app's
`CoreAudioDevices` gives the real one.

- **Microphone.** With nothing chosen, nothing changes: a new `AVAudioEngine` per recording on the system default input,
  as before. With a chosen device connected, a recording gets an `AVCaptureSession` of its own (`ChosenMicrophone`): the
  device is found with `AVCaptureDevice(uniqueID:)` from the stored CoreAudio UID, its buffers come to an
  `AVCaptureAudioDataOutput` in the device's own format, and the same `SampleSink` as the default path turns them into
  16 kHz mono floats (so the words while holding work the same way). The system default input is never changed. All the
  session work (finding the device, wiring, `startRunning`, `stopRunning`) runs on the recording's own queue, never on the
  main thread. **The bound:** the talk key waits at most 3 seconds (`ChosenMicrophoneWords.startLimit`, through
  `BoundedWork`) for the chosen device to start; past that it records from the system default and writes one line. A start
  given up on is closed when it returns, and until it has returned the device is not tried again (one line each time,
  recording from the default). Stopping never waits: the session is stopped on its queue. Any other failure (no capture
  device with that UID, the device cannot be opened, the session refuses it or does not start) also falls back to the
  system default with one line. At the end of every recording the log says how many samples it kept and how loud they
  were (`microphone: <name> (chosen) stopped, <n> samples kept (<s> s), peak <p> dBFS, RMS <r> dBFS`, and
  `microphone: <name> (system default) stopped, …` in the same form for the default; `; no sound came from it` at
  zero), so a silent microphone, and silence against speech the model found no words in, show in the log.
- **Channels.** `SampleSink` (in the Kit) mixes any number of channels to mono by hand, the average of the channels, for
  Float32, Int16 and Int32 buffers, interleaved or not; `AVAudioConverter` then only changes the rate (mono in, 16 kHz
  mono out). Other sample formats go to the converter as they are, as before. A capture format with more than two
  channels and no channel layout gets an unlabelled one (`CaptureFormat`), because `AVAudioFormat` cannot be made for it
  otherwise. Why: a built-in microphone was seen delivering `48000 Hz, 3 ch` while another app held it for a call, and
  then the chosen path kept 0 samples and the default path kept seconds that held no words. With made-up buffers
  (`SampleSinkTests`): three channels with no layout give no `AVAudioFormat` at all, so the capture path dropped every
  buffer; three channels with an unlabelled layout give a converter to mono that reports no error and returns silence
  (its channel map is `[-1]`). What the built-in microphone really delivers in call mode, on either path, is not known
  until the probe below runs then.
- **Speaker, rendered voice.** The device is picked once per line with the same rule and the same log words as the live
  voice: the chosen speaker when it is connected, else the system default. Each piece's `AVAudioPlayer` gets the chosen
  device's CoreAudio UID as its `currentDevice`. Not tried with a real chosen speaker.
- **Speaker, live voice.** The system voice (`NSSpeechSynthesizer(voice: nil)`) is given the chosen device through the Speech
  Manager's "output to audio device" property (`opad`, the `AudioDeviceID` as a number, through `setObject(_:forProperty:)`)
  before the line starts. A device that cannot be set leaves the line on the system default, with a line in the event log.
  The `AVSpeechSynthesizer` fallback voice has no device choice: it reads on the system default output, and its event-log
  line says so.

What was tried for the speaker, on the build Mac, with throwaway programs outside the repository and with no sound on a
real device: the system voice routed to a virtual output device that nothing listens to, first at the synthesizer's volume 0 (so a misroute
could not be heard) and then at full volume. `setObject` threw nothing (reading the property back gives nil, so the
read-back proves nothing); CoreAudio's per-process list showed the program doing output on the chosen device only, never
on the default output, and the chosen device running during the line; all 13 word reports and the end report
(`didFinishSpeaking(true)`) came, also with a pause and a resume in the middle. Routing to a second virtual output moved
the output there, so the property decides the device.

**Why the microphone changed.** The first chosen-microphone path set `kAudioOutputUnitProperty_CurrentDevice` on a new
`AVAudioEngine`'s input unit, tapped with the device's format, set the device again after `prepare()` and started. In
real use (the built-in microphone chosen while a Bluetooth headset was the default input) two recordings started, logged
the chosen device and its format, and delivered no samples at all; the third hung the app for good. A sample of the hung
process showed the main thread in `-[AVAudioNode inputFormatForBus:]` waiting (`dispatch_sync`) on the engine's
`AVAudioIOUnit` queue, and that queue inside one call of the engine's own property listener
(`AVAudioIOUnit::IOUnitPropertyListener` → `_GetHWFormat` → sub-device and format reads from the HAL) that never
returned, at a steady share of a CPU. So switching the device under `AVAudioEngine`'s input unit left the engine's own
bookkeeping out of step with the unit: the tap got nothing, and a later engine's format read waited on a listener that
never ended. How exactly the listener loops was not found out; the path was dropped rather than corrected, because a
corrected `AVAudioEngine` use could not be shown to be safe without a recording. A plain AUHAL input unit of our own was
not tried either: `AVCaptureSession` selects a device without touching any unit's current device and keeps the work on a
queue that can be bounded.

**The voice cut probe.** To run the reading on from the last word with real sound, through the bundle:

    open -n -W HerdrVoiceHelper.app --args --voice-cut-probe --after-words <n> [--text "<text>"] [--out <abs file>]

**It plays sound** on the system default output. It reads a built-in text of about 40 words (or the one given) through the
app's own `SystemVoice` and, after n word reports, imitates the fault: the current synthesizer is stopped and its end is fed
to the same path a real end report takes. The file (or standard output without `--out`) gets the lines `SystemVoice`
logs, the time from the forced end to the first word report of the continuation, and the heard position at the end. It
exits 0 when the cut was made and the line finished with the heard position at the full length, 1 otherwise. No panel, no
talk key, no herdr; the settings and the event log are not touched. Not run by the build or the tests.

**The probe.** To check the microphone path with real recordings, through the app's own permission:

    open -n -W HerdrVoiceHelper.app --args --microphone-probe <device UID | default> [--rounds <n>] [--seconds <s>] [--ask-access] --out <file>

runs `AudioCapture` n times in one process (start, hold s seconds looking at the words-so-far samples four times, stop)
and writes one line per round: the device, how long `start()` took, whether it fell back to the default, the counts, the
number of samples kept and the peak level. Under it: each format the device delivered (rate, channels, interleaved or
not, sample format, and its channel layout: none, added, unlabelled or a tag), the buffers received and how many gave
nothing, the kept samples' peak and RMS in dBFS, each raw input channel's peak in dBFS, and the microphone's own log lines;
then `done:`. It exits 0 when every round kept samples and 1 when one kept none. It opens the microphone. It also lists
AVFoundation's audio capture devices against CoreAudio's UIDs. The samples stay in memory: no sound is written anywhere.
It makes no panel, registers no talk key, starts no voice client, does not reach herdr, and neither reads nor writes the
settings or the event log (the device is given through settings kept in memory). It never asks for microphone access
unless given `--ask-access`: without access it writes `stopped:` and opens nothing. macOS keeps the microphone permission
per signed build, and the bundle is signed ad hoc, so every new build starts out not asked.

Not tried: a recording from a chosen microphone with the new path. Every build made for this change was "not asked yet"
for the microphone, the probe stops there by design, and asking would have put a permission prompt in front of the
person, so no recording was made; the old path's failure was not reproduced by the probe either. Whether
`AVCaptureDevice(uniqueID:)` takes every CoreAudio UID (the probe prints the list to check it), how long a session takes
to start for a built-in, USB, Bluetooth or virtual device, whether 3 seconds is enough for a Bluetooth headset that has
to change profile, and what the capture output delivers for a two-channel virtual device are all unknown until the probe
runs on a build that has the permission. Also not tried: a line on a real chosen speaker that can be heard, a chosen
speaker unplugged in the middle of a line, a device that refuses the property, the Audio group on screen and its
listeners with a device really plugged in or out, and an aggregate or multi-output device.

**Holding the microphone as a call does.** To put the microphone in the state another app's call leaves it in, for the
probe to record against:

    open -n -W --stdout <file> HerdrVoiceHelper.app --args --microphone-hold-call-mode [--seconds <s>] [--ask-access]

opens the system default input through an `AVAudioEngine` with voice processing switched on
(`setVoiceProcessingEnabled(true)` on the input node), keeps it open s seconds (20 when not given) throwing every buffer
away, and closes it. It opens the microphone, and the output side of the voice-processing unit runs with nothing
connected to it, so nothing is played. It prints one line when it is open (the device, whether voice processing is on, the
rate and channels) and one when it closes (the buffers received), and writes no sound anywhere. No panel, no talk key, no
settings, no event log. Like the probe, it never asks for microphone access unless given `--ask-access`, and exits 3
without it; 1 when the input could not be opened. Run straight from a terminal
(`HerdrVoiceHelper.app/Contents/MacOS/HerdrVoiceHelper --microphone-hold-call-mode`) it prints to the terminal, and macOS
then asks about the terminal's microphone permission rather than the app's. Not tried: whether it really puts the built-in
microphone in the 3-channel state seen during a call.

## The rendered voice

`RenderedVoice` (Kit, `RenderedVoice.swift`) reads one line like this:

- **Pieces.** The line is cut at sentence starts (Foundation's sentence enumeration, any script). Every character belongs
  to exactly one piece, in order, with its UTF-16 range in the full line. A sentence longer than 220 UTF-16 units is cut
  again at the clause mark nearest its middle (comma, semicolon or colon, not between two digits; the full-width forms and
  `、`; an en or em dash; a hyphen with a space on each side), again while a part is still too long; with none it stays
  whole. A piece with no letter or digit (only punctuation, spaces, emoji) is joined to the piece before it, or to the next
  one when it is first. (`SpeechPieces`)
- **Rendering.** Each piece is rendered in the system voice by `/usr/bin/say -o <file> --file-format=WAVE
  --data-format=LEI16@48000` (no `-v`, so the voice chosen in System Settings), with the text on standard input, never
  in the arguments or a file. Each line has its own folder in the helper's temporary folder
  (`herdr-voice-rendered-<pid>-<random>`, mode 700), removed when the line ends or stops; each sound file is removed as
  soon as it is read. Folders of a helper that no longer runs are removed when the voice is made. A render that fails,
  writes nothing or an unreadable file, or takes longer than 15 seconds counts as failed. (`SystemVoiceRenderer`)
- **Silence.** The rendered files start with 100 to 380 ms of silence and end with 30 to 50 ms (below -50 dBFS, measured
  with the silent probe on the build Mac). Silence beyond 150 ms at either end is cut before a piece plays, so the first
  word is not late and the gap between sentences stays close to the voice's own. (`RenderedSound`)
- **Order.** The first piece plays as soon as it is rendered. The next pieces are rendered while earlier ones play, one
  render at a time, in order. Pieces play back to back (one `AVAudioPlayer` each, `RenderedPiecePlayer` in the app). When
  the next piece is not ready as one ends, the voice waits for it (the pause falls at a sentence end) and logs how long.
- **Pause, resume, stop.** Pause pauses the sound at once and resume goes on from the same place; rendering goes on while
  paused. Paused between pieces, the next piece starts on resume. Stop ends the line and tells the client once.
- **How far it was heard.** The start of the piece playing plus a share of it in proportion to the time played, moved to
  the end of the word that share ends in, never past the piece (`HeardEstimate`). Before the first sound: nothing.
- **Fallback.** A piece that cannot be rendered or played hands the rest of the line, from that piece on, to the live
  system voice (with its read-on net); with nothing played yet that is the whole line. The log says so.
- **Log.** `voice: speak (rendered), <size>, <n> pieces<where it plays>`; per piece `voice: piece <k> of <n> rendered,
  <chars> chars, render <ms> ms, sound <s> s` (and the silence trimmed); `voice: first sound <ms> ms after speak`;
  `voice: waited <ms> ms for piece <k> of <n>`; a fallback as `could not be rendered (<why>)` and `reading live from char
  <c> of <n>`; pause, resume and stop with where the line is; and `voice: finish (rendered, <ms> ms, <n> pieces, heard to
  char <c> of <n>, first sound <ms> ms[, waits][, the rest read live from char <c>])`. Never the text.

The cost is the first piece's render before the first sound: on the build Mac about 1.1 to 1.4 seconds for a sentence of
50 to 90 characters (most of it is starting `say`), where the live voice starts at once. Each render costs about 0.8 s
however short the piece, so short sentences followed by a long one can leave a wait between pieces: the silent probe
estimated 1.2 s for three sentences of about a second each followed by one of 222 characters.

The engine is chosen once at the start by the `voiceEngine` setting: `rendered` (the default) or `live`. To go back to
the live voice:

    defaults write local.herdr-voice.helper voiceEngine live

and quit and start the helper again (`defaults delete local.herdr-voice.helper voiceEngine` returns to the default).
The event log says `voice: engine rendered` or `voice: engine live` after the start line.

**The render probe, silent.** To see how a text is cut and rendered, with nothing played:

    HerdrVoiceHelper.app/Contents/MacOS/HerdrVoiceHelper --voice-render-probe --silent [--text "<text>"] [--out <abs file>]

It cuts a built-in text of about 60 words in 5 sentences (or the one given) and renders every piece exactly as the app
does, then writes per piece the characters, the render time, the sound's length as rendered and as played, and the
silence at its start and end; then the estimated time to the first sound (the first piece's render) and the waits the
schedule would have. It plays nothing, opens no microphone, makes no window, and touches neither the settings nor the
event log. It exits 0 when every piece rendered.

**The render probe, with sound.** Without `--silent`, **it plays sound** on the system default output, through the bundle:

    open -n -W HerdrVoiceHelper.app --args --voice-render-probe [--text "<text>"] [--out <abs file>]

The text goes through the real `RenderedVoice`, which writes what it would write to the event log; then the measured time
to the first sound, each wait between pieces, and whether any of it was read live. It exits 0 when the line finished,
rendered to its end, and 1 otherwise. No panel, no talk key, no herdr; the settings and the event log are not touched.
Neither probe is run by the build or the tests.

Not tried: the rendered voice with sound at all (only the silent probe was run), a chosen speaker, a device unplugged in
the middle of a piece (a player that stops by itself is noticed after two seconds and the line goes on with the next
piece), and whether the system voice of `say` is always the one the live voice uses (both take the voice chosen in
System Settings; they could not be compared without sound).

## The talk key

The settings window's pop-up has five fixed choices and the person's own key. "Record a key…" opens a
window: hold the keys you
want, then let go. It accepts an ordinary key or function key with at least one of Control, Option
or Command (Shift may be added but does not count alone), a function key F1 to F20 by itself (both
registered as a hot key), or two or more modifiers held with no other key (the "held by themselves"
kind). It refuses, in words, a plain key, a single modifier and Escape; Escape closes the window
without a change. While the window is open the talk key is stopped, so it does not start a
recording (nor swallow the keys being recorded). If the chosen key is taken by another app, the
window says so and stays open; the setting is not changed, and the old key listens again when the
window closes. A key recorded before stays in the pop-up, so a preset can be picked and the own key
picked back. Keys are named by their place on the keyboard (key code), as on
a US keyboard; keys whose meaning moves with the layout are named "key 43" and the like.
The rules and the names are `TalkKeyChoice` and `TalkKeyRecorder` in the Kit.

### Double tap: send now

A message sent while the agent is in the middle of a task waits until the agent's current step
ends. A double tap of the talk key makes the agent take it at once, through the same host access as
`hear` (`hear --terminal <t> --now`, which presses the program's own key for it; never the stop key).

- **The gesture.** A tap is a press and release shorter than the hold that starts a recording
  (0.35 s, `TalkKeyTiming.holdSeconds`). A double tap is two taps, the second press beginning within
  0.5 s of the first release. Any other key pressed during or between the taps spoils it. The rule is
  `DoubleTapRecognizer` in the Kit.
- **What it applies to.** The helper knows a message waits when it sent it to an agent that
  herdr-core reported `working` when the talk key went down (the Core's `Delivery` rule, the one the
  phone uses); `hear`'s reply alone does not say. The double tap applies to that thread, not to
  whatever is in focus now. Before pressing anything the helper looks again (`hc get`): if that agent
  is no longer working, or has finished the turn the message went in, nothing waits any more. With
  nothing waiting, a double tap does nothing and says nothing. A stop, and a message that went in
  while the agent was not working, also mean nothing waits there.
- **What is said.** "Sent now." when the program took it; otherwise "Not sent now." with the
  reason `hear` gave, or "Could not send it now." with the error. These are ordinary notices: read
  when nothing else is, shown on the panel, only shown while muted. The event log gets one
  `send now:` line with the thread and `hear`'s status words.
- **Never a recording.** A double tap never sends, keeps or cancels a recording, and the talk-over
  rule is unchanged. With the modifier keys a tap starts no recording, so nothing else changes. A key
  combination starts a recording at once and a very short press is a quick press (rule 2: in the
  speaking thread's pane it skips the line being read; in another agent's pane it moves the reading
  there); while a message waits, that first short press waits 0.5 s instead: a second tap makes it a
  double tap and the paused line goes on (the reading does not move); no second tap and the quick
  press acts then, by the focus at that moment. With nothing waiting, a short press is as it always
  was, with no wait.

## The speech worker

The server's web page and thin clients have no speech of their own; the server hands their clips
and the lines they are to hear to a worker on its machine (the protocol is in
`../../server/README.md`, "The speech worker"). The helper asks for the next job over HTTPS on
`127.0.0.1` (`GET /api/speech/next`, a long poll) and posts the result (`POST /api/speech/done`):

- `stt`: the 16 kHz mono 16-bit WAV becomes words with the same Parakeet the talk key uses. There is
  one model and one transcription at a time; the person's own talk key goes before any job that is
  waiting (a job already running is finished first; it takes a fraction of a second). A clip that
  comes while the model is still loading waits for it; if the model failed to load, the job is
  answered with that reason.
- `tts`: the words become a WAV in the Mac's system voice, the same voice the helper reads lines in
  (chosen in System Settings, Accessibility, Read & Speak), so there is one voice everywhere. The
  helper runs `/usr/bin/say -o <file>.aiff` with the words on standard input (no shell, and no word can
  be read as an option); `say` writes the sound to a file in the helper's own temporary folder and
  plays nothing. The file becomes a PCM 16-bit mono WAV at the rate `say` wrote (22050 Hz for the
  voices tried) and is deleted. A new `say` per job, so a voice changed in System Settings is used
  from the next job on; one job at a time; a job that takes longer than 25 seconds (under the server's
  own 30-second wait) is stopped. The job's `voice` field is read and ignored. (`say` rather than
  NSSpeechSynthesizer's `startSpeaking(_:to:)`: that one reports its end through a run loop, which
  the headless worker does not run, and a child process can be stopped when it takes too long.)
- A job that fails (no sound, `say` failing or too slow, a clip that is not 16 kHz mono WAV) is
  answered with its reason in words (`{id, error}`), and the loop goes on.

The worker starts with the app: voice jobs need no model, so it takes jobs at once. Nothing is
downloaded for the worker. (The talk key's Parakeet is still downloaded the first time the app
loads it, as before; the headless mode never downloads it.) Each job writes one line to the event
log: its kind, its size (characters, or seconds of sound), how long it took, and ok or the reason;
never its words.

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
stays quiet, shows the state in the menu and the settings window and tries again: every 12 seconds when nothing answers or
nothing is set up, every 30 seconds when the key or the certificate is refused. No dialogs.

**Headless**, for testing and for a Mac where nobody talks, the bundle's program runs only the
worker: no panel, no talk key, no microphone, no Herdr lookups, nothing read aloud. It runs
until it is killed and prints one line to standard error for each change of state and each job
(never the key, never the words). In this mode the speech model is not downloaded either. It makes
the worker with the same code as the app.

    HerdrVoiceHelper.app/Contents/MacOS/HerdrVoiceHelper --speech-worker [--server-state <folder>]

`--server-state` comes first, then the `serverState` setting, then the default folder.

What was tried, in an earlier phase: the headless worker from the built bundle, against a sealed copy
of the server (its own state folder in the build cache, the stub `hc`, loopback, a spare port), with
outbound network denied to the worker except loopback: a clip made by macOS's `say` sent to
`/api/hear` came back as its words (real Parakeet); after the worker was stopped, speech failed at
once in words. For the system voice: the Kit's tests run the real `say -o` into a scratch folder
(nothing is played) and check the WAV that comes back (RIFF, PCM, mono, 16-bit, a rate, sound in it)
and that the sound file is gone. Not tried: a voice job through a real server and a real client
playing it, the worker inside the app (the status line, sharing the model with a real talk key), a
server on its default port, a system voice other than the one chosen on this Mac, and how long `say`
takes for a long line.

## The server

The helper can run the voice server (`../../server/`) itself, so nothing has to be started from a terminal.

**What the bundle carries.** `build.sh` copies the server into `Contents/Resources/server-kit/`, in the layout the
server expects: `server/` (`server.ts`, `core.ts`, `rules.ts`, `speech.ts`, `index.html`, `config.example.json`,
`bin/herdr-voice-server`, `bin/setup`), `host/` (`say`, `hear`, `instruction`) and `programs/`; no tests. It also copies
the `bun` of the build machine into `server-kit/bin/bun` and signs it ad hoc on its own (without the hardened runtime,
so bun's JIT needs no entitlement), then signs the bundle as before, and checks that the bundled `bun --version`
still runs. A build machine without `bun` gives a helper without a bundled runtime (one line says so); that helper
looks for `bun` on the Mac it runs on: in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, the system folders,
then `~/.bun/bin`. With neither, the Server section says so in words. The bundle grows by about 84 MB (bun is most of it).

**What the Mac still needs.** herdr-core (`hc`), which the server reaches every agent through; `openssl` (the one in
`/usr/bin` will do; it makes the certificate); `ffmpeg` only for the web page's recordings; and `bun` only for a build
made without one.

**How it is run.** The helper runs `server-kit/server/bin/herdr-voice-server run` (the foreground form: it makes the key
and the certificate with `bin/setup` and keeps the home check of the network mode) as its own child, inside a small
guard (`ServerLaunch.guardScript`, run by `/bin/bash -c`) that leads a new process group. Its environment is the
helper's own with: `PATH` = the folder of the `bun` in use, the folder of `HERDR_VOICE_HC` when that names a program,
then the places above (so `hc`, `openssl` and `ffmpeg` are found); `HERDR_VOICE_STATE` = the speech worker's state
folder (`ServerStateFolder`), so the worker and the server always agree (the helper's own `HERDR_VOICE_STATE`, its
device-id folder, is not passed on); every other `HERDR_VOICE_*` the helper was started with passed through; and
`HC_TERMINAL_ID` removed. No other variable is set. The rules are `ServerLaunch` in the Kit.

**It never outlives the helper.** The guard's standard input is a pipe whose other end only the helper holds (closed on
exec, so no other child of the helper inherits it) and never writes to. When the helper ends in any way, a quit, a
crash or a kill, the kernel closes that end; the guard sees the end of its input and sends TERM to its whole process
group: the run script, bun, its `hc connect` and anything else they started. Quitting also sends that TERM at once.
Switching it off sends TERM to the group, KILL after five seconds, and waits until the port is free.

**When it stops by itself** the status shows the exit code and the last three lines it printed (a line holding the
access key has it replaced), and the helper tries again three times, three seconds apart; then it stays off and says
so until it is switched off and on (a run of a minute or more counts as a good one, so the count starts again). The
switch stays on, so the next start of the helper tries again. (`bin/herdr-voice-server run` now ends as soon as bun
ends, with bun's own exit status; before, it noticed only at its next home check, up to 30 seconds later, and ended with
0.)

**A port in use.** Before starting, the helper looks whether something answers on `127.0.0.1:<port>`. If so it starts
no second server, says "Port N is in use by another server, so this one was not started. Speech for the server works
with that one.", and its speech worker goes on with that server as before. It looks again every ten seconds and starts
its own once the port is free.

**On and off** is remembered (`defaults` key `serverOn`); at its start the helper starts the server when it was on last
time. A fresh install has it off.

**Connect a Device…** In the network mode with the server running, the helper asks the server for a one-time pairing code
(`POST /api/pair-code` from this Mac, with the key, trusting the state folder's certificate authority, as the speech link
calls the server) and shows the link the server gives (`https://<address>:<port>/#pair=<code>`, exactly as given) as a
QR code (CoreImage's generator), with the address in words under it, that the code works once within two minutes, and
where a first-time device gets the certificate (`cert_url`). After two minutes it says the code has run out; New Code
asks again. In the local mode it explains that the server has to listen on the local network too for a phone or a
handheld, and offers Open the Web Page and Copy Access Key for a browser on this Mac. The code itself is never logged.

**Allowing a device.** Scanning the code only asks: the device waits and the server holds its request for two minutes
(`server/README.md`, "Pairing"). While the server runs in the network mode, the helper reads the waiting requests
(`GET /api/pair-requests` from this Mac, with the key, trusting the state folder's certificate authority, every 1.5
seconds; not at all when the server is off or in the local mode). For each new request it shows a small window that
comes to the front, the one place the helper takes the focus because someone has to answer: "A device wants to pair",
"<name> at <address> wants to pair with this Mac.", with Allow and Deny. Neither is the default button: the window jumps in front of whatever
the person is typing, so a stray Return does nothing; Allow is a click, and Escape is Deny. Closing the window counts
as Deny. The answer goes back with `POST /api/pair-requests/answer`, and only Allow lets the server hand a key of its own to
that device. If the request runs out before the answer (the server drops it after two minutes), the window closes by
itself; switching the server off closes every open question. A request from the web page opened on this Mac needs no
question. What is decided is `PairApprovals` in the Kit (`PairApproval.swift`: each request shown once, taken away when
gone, no change on screen while the server does not answer); the window is `PairApprovalWindow` (the app). Tested with
a stand-in for the server's two routes (`PairApprovalTests`); the window itself and the real calls over TLS are not
tried by the tests.

**Paired devices.** Every paired device has its own key, so one can be cut off without pairing the others again. The settings
window's Server section lists them under "Paired devices": the name and when it was last seen ("5 min ago", "never" when it
has not used its key since it was paired), with a Remove button each. Remove asks "Remove <name>? It will have to pair
again." (Return confirms; it only affects that device). The list comes from `GET /api/devices` from this Mac, with the key, and
is read when the window opens, after every removal (`POST /api/devices/remove`) and every 5 seconds while it is open; with the
server off it says so. What is decided is `PairedDevices` and `PairedDeviceWords` in the Kit (`PairedDevices.swift`), tested
with a stand-in for the server's two routes (`PairedDevicesTests`); the list in the window and the real calls over TLS are not
tried by the tests. Devices that were paired with the shared key before this have to pair again.

**The event log** gets one line per server event: the kit and runtime found at the start, started (with the port),
stopped, exited with a code, retry N of 3, stopped by itself four times, port in use, and the settings changed (switch,
port, mode), the page opened, the key copied, a pairing code shown, a pairing request shown, allowed, denied or gone, a paired device removed (its name only)
before an answer (the device's name and address); never the key or a code.

## The event log

So a fault seen in use can be read afterwards, the helper writes one short line per event to
`events.log` in its state folder: `~/Library/Application Support/HerdrVoiceHelper/events.log`
(`$HERDR_VOICE_STATE` moves it, as it moves the device id). Each line starts with the local time to
the millisecond (`HH:mm:ss.SSS`); a date line comes first after each start and when the day changes.
The file is mode 0600. At a start a log longer than 4000 lines is cut to its last 2000. Lines are
written on a queue of their own, so the main thread does not wait for the disk, and a line that cannot
be written is dropped.

What it records: the start (bundle, talk key, device id, mute, panel), the speech model and the
worker's states, a talk key that cannot be registered; each press (key down and the phase it found,
the microphone, the focus lookup's answer, key up with seconds recorded, cancel, the live passes, the
outcome, `hear`'s reply and how long it took); what was being read when a message was sent (heard
words N of M, queued lines, the note that resulted); the client's reading (a line starting, why now,
heard marks, a queue stopped and why, the voice stopped and by what, the reading moved and by which
signal; a cut line kept for the next message, and what a message says was not heard, as counts); the focus in the Herdr
window when it changes, a click on the panel's count, and a signal that found another device pinned; the speaking thread, mute, pin,
and another device speaking for a thread with new lines (once per change); the chosen microphone or
speaker (a recording or a line on a chosen device, the system default because it is not connected, or a
device that could not be set, by name) and a choice made in the settings window; the voice engine in use
after the start line; the rendered voice's events (see "The rendered voice": the pieces, render times and
sound lengths, the first sound, waits between pieces, a fallback to the live voice, pause, resume, stop and
finish with the heard position); and the live system voice's
own events (start with engine and size, pause, resume, stop and finish with the time since the start, the
number of word reports, how far they reached, `isSpeaking`, and on finish whether the synthesizer said
it finished normally).

What it never contains: the person's words, the words shown while talking, the text of an agent's
line, keys, or anything from the server's state folder. For text only counts are written ("38 chars,
8 words"). The helper's own notices are written in full, except that an error text a host printed is
written as a count. Terminal addresses, agent names, device ids and the names of sound devices are written.

## Where the rules are

| Rule | Where |
|---|---|
| which lines are read, one voice at a time, the order | `SpeakingRules`, `SpeechQueue`, `UnheardCount` (Core) |
| which device speaks, the pin | `SpeakerRule`, `PinRule`, `VoiceNote` (Core) |
| the interrupted note; notes kept for a thread until its next message, and how they combine | `Interruption.forTalkingOver`, `SilencedReplies`, `Interruption.then` / `combine` (Core) |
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

**The host files and the voice hook** (`HostUpkeep` in the Kit). When the person starts talking to an agent, the
helper looks after that agent's machine and program in the background; nothing waits on it, what was said included.
- The host commands the bundle carries (`server-kit/host`: `say`, `hear`, `hooks`, `instruction`, and
  `server-kit/programs`) go into that machine's herdr-voice folder, as the server and the phone app put them there:
  each file is read, only what differs is written (beside itself, then moved into place, with `host/install`'s modes),
  `config` is never touched. Once per machine in ten minutes at most.
- `hooks --terminal <id> --check` says whether the program in that terminal has the hook that runs `say --forgot` in the
  settings file it reads (`../../host/README.md`, "hooks"). Once per terminal in ten minutes at most.
- A hook that is missing or out of date is a line in the menu, "Voice hook missing: ~/.claude-work/settings.json
  (Claude Code)", with the machine when it is not this Mac, and Fix the Voice Hook… under it. That opens a window with
  what would change (`hooks --diff`) and Apply (Return) or Not Now. Apply runs `hooks --fix`, which copies the file
  beside itself first; the helper says the outcome as a notice. Not Now puts that one off for as long as the helper
  runs and the file stays as it is. Nothing is written to a program's settings without Apply.
- Otherwise the menu has a status line for the hook of the agent in focus (else of the one looked at last), from its
  last look: "Voice hook of t13x: in place in ~/.codex-work/hooks.json (Codex)", "missing in …", "none for opencode".
  There is none before the first look.

The event log has a line for each look (`upkeep: …`).

## Build and test

From the repository root (build output stays out of the working copy):

    B=$HOME/Library/Caches/herdr-voice-build/mac-helper
    swift build --package-path mac/helper --scratch-path "$B/build"
    swift test  --package-path mac/helper --scratch-path "$B/build"
    sh mac/helper/build.sh "$B/out"        # makes $B/out/HerdrVoiceHelper.app

`build.sh` needs the output folder (there is no default, and it refuses one inside the working copy),
copies the server kit and the build machine's `bun` into the bundle (see "The server"), signs ad hoc, and moves an
older bundle there to the Trash. It opens nothing and adds no login item.

The server's process handling is tested against a stand-in for `bin/herdr-voice-server run` in a scratch kit
(`ServerTests.swift`: start, stop with what it started, an exit with a code and the three retries, a port already in
use, a restart for a new port, waiting for Herdr, and the server ending when a stand-in parent holding the helper's end
of the pipe is killed). A trial of a built bundle's kit, run the way the helper runs it (the bundled `bun`, the stand-in
`server/tests/hc`, throwaway folders, a free port; the page over HTTPS with the throwaway certificate authority, the
speech link, a pairing code in the network mode against a loopback-only bind, and the port free after off), is skipped
unless pointed at a bundle:

    HERDR_VOICE_TRIAL_APP="$B/out/HerdrVoiceHelper.app" swift test --package-path mac/helper --scratch-path "$B/build" --filter BundleTrialTests

The tests install `host/` into a scratch folder under `$B/tests/`, put the stub
`host/tests/hc-stub` first on `PATH` with its own `HOME`, and fake the focus, the microphone, the
transcription, the voice and the note. The real `hc` is never called. The worker's tests
(`WorkerTests.swift`) use a fake server, a fake transcriber and a fake voice; the real HTTPS
transport is only tried against folders and ports where nothing answers.

## Settings

| Setting | How |
|---|---|
| talk key | the settings window (`defaults` key `talkKey`: an index into the five choices, as always; `-1` is the person's own key, kept in `customTalkKey` as `{key, mods}`, Carbon key code and modifier flags) |
| mute | the panel's menu or the settings window (`muted`) |
| pin | the panel's menu or the settings window (kept in herdr-core's note, not in `defaults`) |
| the microphone and the speaker | the settings window (`microphoneDevice`, `speakerDevice`: `{uid, name}`; absent is the system default) |
| the voice engine | `defaults write local.herdr-voice.helper voiceEngine live` for the live system voice; `rendered` or absent is the rendered voice (default); read at the start, no window control (see "The rendered voice") |
| the panel's place | `indicatorFrame` (`[x, y, width, height]`), written when it is dragged; "Move back to the corner" in the settings window removes it. A `showIndicator` left by an earlier build is ignored. |
| phrase for yes | `defaults write local.herdr-voice.helper yesPhrase "…"`; must match `YES=` in the hosts' `config` |
| phrase that stops the agent | `defaults write local.herdr-voice.helper stopPhrase "…"` |
| device id | made once as `mac-<random>` in `~/Library/Application Support/HerdrVoiceHelper/device-id` (`$HERDR_VOICE_STATE` overrides the folder) |
| the server's state folder (speech worker, and the server the helper runs) | `defaults write local.herdr-voice.helper serverState <folder>`; default `~/.local/state/herdr-voice`; `--server-state` in the headless mode |
| the server on or off | the settings window or the panel's menu (`serverOn`; default off) |
| the server's port and where it listens | the settings window; the state folder's `port` and `mode` files, as `herdr-voice-server port` / `mode` write them (`HERDR_VOICE_PORT` / `HERDR_VOICE_MODE` passed to the helper go first, as for the server) |

## Files

| File | What |
|---|---|
| `Sources/HerdrVoiceHelperKit/VoiceClient.swift` | the flow: talk key to `hear`, records to the voice; following the focus; the signals that move the reading (a quick press in another agent's pane, the count clicked) |
| `Sources/HerdrVoiceHelperKit/Focus.swift` | the focused agent, from `herdr-app` and `hc get`: the cheap glance (`status`) and the full look; the session name rule, the space and a named tab (`AgentLabel`) |
| `Sources/HerdrVoiceHelperKit/VoiceHost.swift` | `hear`, `say --heard` and the records through a command runner |
| `Sources/HerdrVoiceHelperKit/Commands.swift` | running commands here, and on other machines through `hc exec --on` |
| `Sources/HerdrVoiceHelperKit/Notes.swift` | the note over `hc connect` |
| `Sources/HerdrVoiceHelperKit/Hosts.swift`, `Address.swift`, `Speech.swift` | which host, terminal addresses, the speech protocols, the device id |
| `Sources/HerdrVoiceHelperKit/SpeechWorker.swift` | the speech worker: jobs, answers, the loop and its states, one model for the talk key and the jobs, the voice choice, the command line |
| `Sources/HerdrVoiceHelperKit/SpeechServerLink.swift` | the server's state folder, and its speech routes over HTTPS with its own certificate authority |
| `Sources/HerdrVoiceHelperKit/Indicator.swift` | what the indicator shows for each state (`IndicatorState`: the focused agent's space and session, the count, the symbol), its problems, and its place on the screens |
| `Sources/HerdrVoiceHelperKit/TalkKeyChoice.swift` | the talk key choice: the presets, key names, what the recorder accepts, how it is stored |
| `Sources/HerdrVoiceHelperKit/DoubleTap.swift` | the talk key's times and the double tap (`DoubleTapRecognizer`) |
| `Sources/HerdrVoiceHelperKit/AudioDevices.swift` | the microphone and speaker choice: devices, the stored choice, which device is used, the pop-ups |
| `Sources/HerdrVoiceHelperKit/ChosenMicrophone.swift` | the chosen microphone's time limit (`BoundedWork`) and the microphone's event-log lines (both paths' "stopped" line) |
| `Sources/HerdrVoiceHelperKit/SampleSink.swift` | `SampleSink` (16 kHz mono from both paths), `MonoMix` (channels to mono by hand), `CaptureFormat`, `Loudness`, what a sink was given |
| `Sources/HerdrVoiceHelperKit/MicrophoneProbe.swift` | the microphone probe's arguments and its lines, and `--microphone-hold-call-mode`'s arguments |
| `Sources/HerdrVoiceHelperKit/SettingsModel.swift` | what the panel's menu (`PanelMenu`) and the settings window (`SettingsSnapshot`) show |
| `Sources/HerdrVoiceHelperKit/EventLog.swift` | the event log |
| `Sources/HerdrVoiceHelperKit/LocalServer.swift` | the server the helper runs: its settings and their checks, the kit, the runtime, the launch (arguments, environment, the guard), the status words, the retry rule, the pairing link and the "Connect a Device" content, the Server section |
| `Sources/HerdrVoiceHelperKit/ServerProcess.swift` | running it: its process group and the pipe that ends with the helper, its last lines, the port probe, `ServerSupervisor` (start, stop, retries, port in use, restart), the pairing calls and the paired-device calls |
| `Sources/HerdrVoiceHelperKit/PairedDevices.swift` | the paired devices: the server's list, the words beside each (last seen), the removal question, `PairedDevices` |
| `Sources/HerdrVoiceHelperKit/HerdrReach.swift` | "Herdr is not running" |
| `Sources/HerdrVoiceHelperKit/LineReading.swift` | `LineReading`: follows a line across readings and says what to read when the system voice ends early; the voice cut probe's arguments |
| `Sources/HerdrVoiceHelperKit/SystemSpeech.swift` | the server's voice jobs in the system voice (`say -o`), AIFF to WAV |
| `Sources/HerdrVoiceHelperKit/RenderedVoice.swift` | the rendered voice: the pieces (`SpeechPieces`), the heard position (`HeardEstimate`), the sequence (`RenderedVoice`), the `voiceEngine` setting, the render probe's arguments |
| `Sources/HerdrVoiceHelperKit/RenderedSound.swift` | the rendered voice's sound: `say -o` per piece in a private folder (`SystemVoiceRenderer`), the WAV read, its silent ends measured and trimmed |
| `Sources/HerdrVoiceHelper/` | the app: talk key, microphone, Parakeet, system voice, the headless worker (`main.swift`) |
| `Sources/HerdrVoiceHelper/Indicator.swift` | the panel and its drawing (the title line with the space cut first, the count button and its click), and `--indicator-pictures` |
| `Sources/HerdrVoiceHelper/RightClickMenu.swift` | the panel's menu |
| `Sources/HerdrVoiceHelper/AudioDevices.swift` | the Mac's sound devices from CoreAudio, found by UID, and the listeners for the settings window |
| `Sources/HerdrVoiceHelper/AudioCapture.swift`, `ChosenMicrophone.swift` | the microphone: the default path (`AVAudioEngine`) and the chosen device (`AVCaptureSession`) |
| `Sources/HerdrVoiceHelper/MicrophoneProbe.swift` | `--microphone-probe` |
| `Sources/HerdrVoiceHelper/MicrophoneHoldCallMode.swift` | `--microphone-hold-call-mode` |
| `Sources/HerdrVoiceHelper/VoiceCutProbe.swift` | `--voice-cut-probe` (plays sound) |
| `Sources/HerdrVoiceHelper/RenderedPiecePlayer.swift` | the rendered voice's player: one `AVAudioPlayer` per piece, on the chosen speaker |
| `Sources/HerdrVoiceHelper/VoiceRenderProbe.swift` | `--voice-render-probe` (`--silent` plays nothing; without it, plays sound) |
| `Sources/HerdrVoiceHelper/SettingsWindow.swift` | the settings window |
| `Sources/HerdrVoiceHelper/ConnectDeviceWindow.swift` | the "Connect a Device" window and its QR code |
| `Sources/HerdrVoiceHelper/TalkKeyRecorderWindow.swift` | the "Record a key…" window |
| `Tests/HerdrVoiceHelperKitTests/` | the tests and their test bed (`FocusTests.swift`: the name rule and the follower; `SignalTests.swift`: what moves the reading; `NotHeardTests.swift`: the notes on what was not heard, and a signal making this Mac the speaker) |

## Not tried

Everything that needs the real Mac: the key (both kinds), the microphone and its permission
prompt, the Parakeet download and transcription, the system voice and its pause, the Herdr focus
lookup against a running Herdr (its shape was first taken from the earlier Mac app; for the focus
indicator `herdr-app status`, `herdr-app ls` and `hc get` were run by hand on the build Mac, read
only, to check their shape and time them, but never by the helper), `hc connect` for the note, `hc exec --on` passing standard input to a remote `hear`, and the
bundle starting at all as an app (its program has run headless as the speech worker, with
Parakeet transcribing a clip from a model already on disk; see "The speech worker"). The talk key is
the same one the earlier Mac app uses: do not run both.

Not tried in the second phase (built and tested in the Kit only; the indicator was looked at only
through `--indicator-pictures`): the panel on screen at all, over a real full-screen space, on a
second screen, and dragged; the "Custom…" window with real keys (key events, the Command quirk,
activation and giving the focus back to the app before it), a custom hot key registered or refused
for real; the words while talking with a real microphone and Parakeet; reading aloud in the system
voice through `NSSpeechSynthesizer` (its words, pause and resume, the fallback). Nothing was played.
(The coordinator has since tried the panel, the words while talking and the system voice with the
person.)

Not tried in the third phase (built and tested in the Kit only): the right click and Control-click on
a real panel, its menu over a full-screen space and whether the app in front keeps the focus, the
settings window on screen (it was looked at only as `settings-*.png`), over full screen, and giving
the focus back; the three endings of a press with a real key and voice; the event log written by the
running app.

Not tried in the fourth phase: the server's voice jobs in the system voice end to end (a real server
handing a job to the worker and the web page or the handheld playing the WAV); only `say -o` into a
file and the WAV made from it were checked, in the Kit's tests, with nothing played. A clip that
comes while Parakeet is still loading (it waits) was not tried with the real model.

Not tried for the server the helper runs (built and tested in the Kit, and the built bundle's kit run against the
stand-in `hc` only): the app itself running the server (the switch, the menu, the status updating on screen, the window
resizing with the status); the server against a real herdr-core; the network mode on a real network address (only a
loopback-only bind was tried), so the pairing QR code scanned by a real phone or handheld and the certificate installed
from `cert_url`; the home check stopping it; the helper killed for real with the server running (a stand-in parent was);
the bundled `bun` on another Mac (only on the build machine, after signing); a build without `bun` and its fallback;
Open the Web Page and Copy Access Key; what `hc connect` really does when herdr-core is not running or `hc` is not
installed (the "Herdr is not running" rule was tried with stand-ins that end at once, are missing, or answer with an
error); and how long a real first start takes (the certificate is made then).

Not tried for the panel as a focus indicator (built and tested in the Kit, against a stand-in `herdr-app` and the stub
`hc`; looked at only through `--indicator-pictures`): the focus followed from a real Herdr window (clicking between
panes, spaces and tabs, a remote space, Herdr quitting and coming back) and how quickly the title follows; the session
name and the named tab against real `hc get` titles and real tab names (`herdr-app status`, `ls` and `hc get` were run
on the build Mac only to learn their shape and to time them); the count button clicked on a real panel over other apps
and over a full-screen space (that the app in front keeps the focus, and that a drag that starts on the button still
moves the panel); a real quick press with the real key in another agent's pane, and with the double-tap window; the
the takeover of the speaker against a real phone or handheld (that it stops reading the moved-to agent, and the pin
notice with a real pinned device); the notes on what was not heard as a real agent receives and acts on them; the cost of
a `herdr-app status` every second over a long day.

Not tried for the double tap (built and tested in the Kit only): either kind of real key, the
other-key check between taps (for a key combination it looks at the newest key-down every 20 ms,
and a key-down within 50 ms before the second press is taken for the press itself), `hear --now`
against a real agent from the helper, and `hc get`'s turn count read from a real herdr-core.

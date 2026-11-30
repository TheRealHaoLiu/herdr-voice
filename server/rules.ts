// The rules this server shares with the phone app, ported from the Swift package in
// ios/Core/Sources/HerdrVoiceCore. Pure functions, no network, no audio device. Each block names
// the Swift file it follows; tests/rules.test.ts runs the Swift tests' cases against them.
// A change to a rule belongs in both places (see README.md, "Rules held twice").

// ---- VoiceGuard.swift: phantom guard and the phrase for yes ----------------------------------

export const FRAME_SAMPLES = 320; // 20 ms at 16 kHz
export const RMS_FLOOR = 0.005;
export const MIN_SOUND_SHARE = 0.04;

/** True when the samples (16 kHz mono, -1..1) hold no sound worth transcribing. */
export function isNearSilent(samples: ArrayLike<number>): boolean {
  const frames = Math.floor(samples.length / FRAME_SAMPLES);
  if (frames <= 0) return true;
  let loud = 0;
  for (let f = 0; f < frames; f++) {
    let sum = 0;
    for (let i = f * FRAME_SAMPLES; i < (f + 1) * FRAME_SAMPLES; i++) sum += samples[i] * samples[i];
    if (Math.sqrt(sum / FRAME_SAMPLES) > RMS_FLOOR) loud++;
  }
  return loud / frames < MIN_SOUND_SHARE;
}

/** Whole-transcript phrases that speech models invent from silence and noise. "no" is deliberately absent. */
export const PHANTOM_PHRASES = new Set([
  "thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
  "yeah", "yes", "yep", "yup", "yeah yeah", "okay", "ok", "you", "bye", "bye bye",
  "mm", "mhm", "mm hmm", "uh", "um", "hmm", "oh", "so",
]);

const ALNUM = /[\p{L}\p{M}\p{N}]/u;
/** Lower case, everything but letters and digits turned into spaces, runs of spaces collapsed. */
export function squash(text: string): string {
  let out = "";
  for (const c of text.toLowerCase()) out += ALNUM.test(c) ? c : " ";
  return out.split(" ").filter(Boolean).join(" ");
}
const words = (s: string) => (s === "" ? [] : s.split(" "));

export function isPhantom(transcript: string): boolean {
  return PHANTOM_PHRASES.has(squash(transcript));
}

export const DEFAULT_YES = "Oscar Kilo";
export const MAX_PHRASE = 40;
const LS = String.fromCharCode(0x2028), PS = String.fromCharCode(0x2029);
const NEWLINES = new Set(["\n", "\u000b", "\u000c", "\r", "\u0085", LS, PS]);
const graphemes = (s: string) => [...new Intl.Segmenter("en", { granularity: "grapheme" }).segment(s)].map(x => x.segment);

/** The cleaning both phrases get: line breaks and tabs become spaces, double quotes single ones, spaces collapsed, at most
 * 40 characters. Empty, a phrase with no letter or digit, or the default in other case or punctuation, means the default. */
export function resolvePhraseWith(setting: string | null | undefined, fallback: string): string {
  let s = "";
  for (const c of setting ?? "") {
    if (NEWLINES.has(c) || c === "\t") s += " ";
    else if (c === "\"" || c === "“" || c === "”") s += "'";
    else s += c;
  }
  s = s.split(" ").filter(Boolean).join(" ");
  const g = graphemes(s);
  if (g.length > MAX_PHRASE) s = g.slice(0, MAX_PHRASE).join("").replace(/^[\s]+|[\s]+$/gu, "");
  const key = squash(s);
  return key === "" || key === squash(fallback) ? fallback : s;
}
export const resolvePhrase = (setting?: string | null) => resolvePhraseWith(setting, DEFAULT_YES);

// \b as the Swift code's regular expressions see it: a letter, mark, digit or underscore on one side only.
const WB_BEFORE = "(?<![\\p{L}\\p{M}\\p{N}_])", WB_AFTER = "(?![\\p{L}\\p{M}\\p{N}_])";
const DEFAULT_PATTERN = WB_BEFORE + "(?:oscar|oskar|oscor|osker|oskr)[\\s,.;:!?\\-]*(?:kilo|killo|kilow|kiloh)" + WB_AFTER;
const escapeRe = (s: string) => s.replace(/[.*+?^${}()|[\]\\\/-]/g, "\\$&");

function patternFor(phrase: string): RegExp {
  if (phrase === DEFAULT_YES) return new RegExp(DEFAULT_PATTERN, "giu");
  const ws = words(squash(phrase)).map(escapeRe);
  return new RegExp("(?<![\\p{L}\\p{N}])" + ws.join("[^\\p{L}\\p{N}]*") + "(?![\\p{L}\\p{N}])", "giu");
}

/** A rough consonant skeleton of a word: vowels and w, h, y dropped, c/q/k and s/z merged, ph is f, repeats collapse. */
export function soundKey(word: string): string {
  const letters = [...word.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "")].filter(c => c >= "a" && c <= "z");
  const out: string[] = [];
  const put = (c: string) => { if (out[out.length - 1] !== c) out.push(c); };
  for (let i = 0; i < letters.length; i++) {
    const c = letters[i], next = letters[i + 1];
    switch (c) {
      case "a": case "e": case "i": case "o": case "u": case "w": case "h": case "y": break;
      case "q": case "k": put("k"); break;
      case "c": put(next !== undefined && "eiy".includes(next) ? "s" : "k"); break;
      case "z": put("s"); break;
      case "x": put("k"); put("s"); break;
      case "p": if (next === "h") { put("f"); i++; } else put("p"); break;
      default: put(c);
    }
  }
  return out.join("");
}

/** The whole transcript is the phrase as it sounds: as many words, each with the same sound key. Words whose key has fewer
 * than two letters are only taken when spelt the same. */
export function soundsLikePhrase(transcript: string, phrase: string): boolean {
  const heard = words(squash(transcript)), want = words(squash(phrase));
  if (!want.length || heard.length !== want.length) return false;
  for (let i = 0; i < want.length; i++) {
    const h = heard[i], w = want[i];
    if (h === w) continue;
    const k = soundKey(w);
    if (k.length < 2 || soundKey(h) !== k) return false;
  }
  return true;
}

/** Every spelling of the phrase for yes becomes the phrase as written in the setting. */
export function normaliseKeyword(transcript: string, phrase?: string | null): string {
  const p = resolvePhrase(phrase);
  if (soundsLikePhrase(transcript, p)) return p;
  const replaced = transcript.replace(patternFor(p), () => p);
  return squash(replaced) === squash(p) ? p : replaced;
}

export type DropReason = "nearSilent" | "phantom";
export function droppedNotice(heard: string, reason: DropReason, phrase?: string | null): string {
  const p = resolvePhrase(phrase);
  const shown = heard.replace(/^[.,!?;\s]+|[.,!?;\s]+$/gu, "");
  const what = reason === "phantom" || heard !== "" ? `I heard “${shown}”` : "I heard nothing clear";
  return `${what}. Not sent. The word for yes is “${p}”.`;
}

/** Sounds that are never words. Only for judging a message; what is sent is tidied on the host. */
export const SOUNDS = new Set(["um", "uh", "uhm", "erm", "er", "mm"]);
export function withoutSounds(text: string): string {
  return text.split(/\s+/u).filter(Boolean)
    .filter(t => !SOUNDS.has(t.toLowerCase().replace(/^[^\p{L}\p{M}\p{N}]+|[^\p{L}\p{M}\p{N}]+$/gu, ""))).join(" ");
}

export type Verdict = { send: string } | { drop: { heard: string; reason: DropReason } };
/** One voice message. `samples` null: the sound was judged already (or there is none), only the words are. */
export function judge(transcript: string, samples: ArrayLike<number> | null, enabled = true, phrase?: string | null): Verdict {
  const w = transcript.trim();
  const bare = withoutSounds(w);
  if (enabled) {
    if (samples && isNearSilent(samples)) return { drop: { heard: w, reason: "nearSilent" } };
    if (isPhantom(w)) return { drop: { heard: w, reason: "phantom" } };
    if (bare !== "" && isPhantom(bare)) return { drop: { heard: bare, reason: "phantom" } };
  }
  const p = resolvePhrase(phrase);
  if (bare !== w && bare !== "" && normaliseKeyword(bare, phrase) === p) return { send: p };
  return { send: normaliseKeyword(w, phrase) };
}

// ---- StopPhrase.swift: the phrase that stops the agent ---------------------------------------

export const DEFAULT_STOP = "Sierra Tango";
export const resolveStop = (setting?: string | null) => resolvePhraseWith(setting, DEFAULT_STOP);

export type Conflict = { same: true } | { sharedWord: string };
export function stopConflict(yes?: string | null, stop?: string | null): Conflict | null {
  const yk = squash(resolvePhrase(yes)), sk = squash(resolveStop(stop));
  if (yk === sk) return { same: true };
  for (const a of words(sk)) for (const b of words(yk)) {
    if (a === b) return { sharedWord: a };
    const ka = soundKey(a);
    if (ka.length >= 2 && ka === soundKey(b)) return { sharedWord: a };
    if (ka.length >= 3 && oneApart(soundKey(b), ka)) return { sharedWord: a };
  }
  return null;
}
/** The stop phrase as it counts now: null while it clashes with the phrase for yes. */
export const stopInUse = (stop?: string | null, yes?: string | null) => (stopConflict(yes, stop) === null ? resolveStop(stop) : null);

export function oneApart(a: string, b: string): boolean {
  const x = [...a], y = [...b];
  if (a === b) return false;
  const d = x.length - y.length;
  if (d === 0) return x.filter((c, i) => c !== y[i]).length === 1;
  if (d === 1 || d === -1) {
    const [long, short] = x.length > y.length ? [x, y] : [y, x];
    let i = 0;
    while (i < short.length && long[i] === short[i]) i++;
    return long.slice(i + 1).join("") === short.slice(i).join("");
  }
  return false;
}

export function wordMatches(h: string, w: string, yesWords: string[]): boolean {
  if (h === w) return true;
  const k = soundKey(w);
  if (k.length < 2) return false;
  const hk = soundKey(h);
  if (hk === k) return true;
  if (!(k.length >= 3 && oneApart(hk, k))) return false;
  for (const y of yesWords) if (h === y || soundKey(y) === hk) return false;
  return true;
}

/** The whole message is the stop phrase: as written, as it sounds, or a word off by one sound (keys of three letters or more).
 * A message the rules of the phrase for yes take for it is a yes and never a stop. */
export function stopMatches(text: string, phrase: string, yes?: string | null): boolean {
  const heard = squash(text), want = squash(phrase);
  if (!want || !heard) return false;
  const yesPhrase = resolvePhrase(yes);
  if (heard === squash(yesPhrase) || soundsLikePhrase(text, yesPhrase)) return false;
  if (heard === want || soundsLikePhrase(text, phrase)) return true;
  const h = words(heard), w = words(want);
  if (h.length !== w.length) return false;
  const yesWords = words(squash(yesPhrase));
  return h.every((x, i) => wordMatches(x, w[i], yesWords));
}

export type Outcome = { dropped: { heard: string; reason: DropReason } } | { stopAgent: true } | { send: string };
/** What a finished voice message becomes (VoiceMessageOutcome): the guard first, then the stop phrase. */
export function outcomeOf(heard: string, samples: ArrayLike<number> | null, guardOn: boolean, yes: string | null, stop: string | null): Outcome {
  const v = judge(heard, samples, guardOn, yes);
  if ("drop" in v) return { dropped: v.drop };
  if (stop && stopMatches(withoutSounds(v.send), stop, yes)) return { stopAgent: true };
  return { send: v.send };
}

// ---- Message.swift: the record, interruptions ------------------------------------------------

export type Who = "agent" | "me" | "announce";
export type RecordLine = { seq: number; at: number; who: Who; device: string | null; file: string | null; words: string };

/** `<seq> TAB <time> TAB <agent|me|announce> TAB <from or -> TAB <file or -> TAB <words>`; null when unreadable. */
export function parseRecordLine(line: string): RecordLine | null {
  const s = line.replace(/^[\r\n]+|[\r\n]+$/g, "");
  const f: string[] = [];
  let rest = s;
  for (let i = 0; i < 5; i++) { const t = rest.indexOf("\t"); if (t < 0) return null; f.push(rest.slice(0, t)); rest = rest.slice(t + 1); }
  f.push(rest);
  if (!/^[+-]?\d+$/.test(f[0]) || !/^[+-]?\d+$/.test(f[1])) return null;
  if (f[2] !== "agent" && f[2] !== "me" && f[2] !== "announce") return null;
  return {
    seq: Number(f[0]), at: Number(f[1]), who: f[2],
    device: f[3] === "-" || f[3] === "" ? null : f[3],
    file: f[4] === "-" || f[4] === "" ? null : f[4],
    words: f[5].replaceAll("\t", " "),
  };
}
export const parseRecord = (text: string) => text.split("\n").filter(Boolean).map(parseRecordLine).filter((x): x is RecordLine => !!x);
export const isAgentLine = (l: RecordLine) => l.who !== "me";
export const fromTerminal = (l: RecordLine) => (l.who === "me" ? null : l.device);

/** The last `n` words of what was read out, for the note. */
export function heardTail(text: string, n = 8): string | null {
  const ws = text.split(/\s+/u).filter(Boolean);
  return ws.length ? ws.slice(-n).join(" ") : null;
}

// ---- Hear.swift: one call of the host's hear, and its one-line reply --------------------------

export type HearCall = { args: string[]; input: string | null };
const LINE_BREAKS = new RegExp("\\r\\n|[\\n\\r\\u000b\\u000c\\u0085\\u2028\\u2029]", "u");
const field = (name: string, value: string) => name + "\t" + value.split(LINE_BREAKS).filter(Boolean).join(" ") + "\n";

export function hearMessage(terminal: string, device: string, wordsText: string, typed: boolean,
                            interruption?: { heardTail?: string | null; unheardLines?: number }, image?: string | null): HearCall {
  const args = ["--stdin", "--terminal", terminal, "--device", device];
  if (typed) args.push("--typed");
  let text = field("words", wordsText);
  const tail = interruption?.heardTail?.trim();
  if (tail) text += field("interrupted", tail);
  const n = interruption?.unheardLines ?? 0;
  if (n > 0) args.push("--unheard", String(Math.min(n, 9999)));
  if (image) text += field("image", image);
  return { args, input: text };
}
/** The request as one line: every ASCII control character is a space, nothing else changes. */
export function shownLine(request: string): string {
  let out = "";
  for (const c of request) { const v = c.codePointAt(0)!; out += v < 0x20 || v === 0x7f ? " " : c; }
  return out;
}
export function hearAnswer(terminal: string, allow: boolean, shown: string | null): HearCall {
  if (allow || shown !== null) return { args: ["--stdin", "--terminal", terminal, "--answer", allow ? "allow" : "deny"], input: "shown\t" + shownLine(shown ?? "") + "\n" };
  return { args: ["--terminal", terminal, "--answer", "deny"], input: null };
}
export const hearNow = (terminal: string): HearCall => ({ args: ["--terminal", terminal, "--now"], input: null });
export const hearStop = (terminal: string): HearCall => ({ args: ["--terminal", terminal, "--stop"], input: null });

export type HearReply = { status: string; detail: string };
export function parseHearReply(output: string): HearReply | null {
  const line = output.split(/\r?\n/)[0]?.trim() ?? "";
  if (!line) return null;
  const sp = line.indexOf(" ");
  return sp < 0 ? { status: line, detail: "" } : { status: line.slice(0, sp), detail: line.slice(sp + 1).trim() };
}
export const replySent = (r: HearReply) => r.status === "sent" || r.status === "denied-sent";
export const replyDeniedFirst = (r: HearReply) => r.status === "denied-sent" || r.status === "denied-not-sent";
export const replyEntered = (r: HearReply) => r.status === "command";
export const replyCarriedInstruction = (r: HearReply) => replySent(r) && r.detail === "instruction";

export function hearReason(r: string): string {
  switch (r) {
    case "empty": return "Nothing was left to send once the words were tidied.";
    case "bad-command": return "That is not a command the agent can take. A command is a slash, a name and plain words after it.";
    case "busy": return "The agent is working. A command can only be entered while it is not.";
    case "blocked-question": return "The agent is waiting for an answer to a question. Answer it in Herdr first.";
    case "blocked-auth": return "The agent is waiting for a sign-in. Do that in Herdr first.";
    case "blocked-permission": return "The agent is waiting for permission. Answer the card first.";
    case "no-agent": return "herdr-core reports no agent program in that session.";
    case "no-program": return "This program is not one the machine has a description for, so nothing was pressed. Answer it in Herdr.";
    case "no-key": return "This program has no known key for that, so nothing was pressed.";
    case "no-slash": return "Commands cannot be entered for this program from here.";
    case "not-blocked": return "That session is not waiting for permission any more.";
    case "not-working": return "The agent is not working, so there was nothing to do.";
    case "still-working": return "The agent has not stopped yet.";
    default:
      if (r.startsWith("blocked")) return "The agent is waiting for something. Answer it in Herdr first.";
      return `The machine did not do it (${r}).`;
  }
}
/** Why nothing was sent, answered or pressed, in plain words; null when something was. */
export function replyRefusal(r: HearReply): string | null {
  switch (r.status) {
    case "not-sent": case "not-answered": case "not-now": case "not-stopped": return hearReason(r.detail);
    case "denied-not-sent": return "Deny was answered, but the agent asked something new at once, so the message was not sent. Read the new request first.";
    case "changed": return "The request changed before it was answered, so nothing was pressed. Read the new one.";
    default: return null;
  }
}

// ---- Note.swift: the shared note "herdr-voice" on each host ---------------------------------

export const NOTE_NAME = "herdr-voice";
export const NOTE_VERSION = 1;
export type Json = null | boolean | number | string | Json[] | { [k: string]: Json };
export type Note = { [k: string]: Json };
export type Pin = { device: string | null; at: number };
export type Marks = { heard: number | null; from: string | null; fromAt: number | null };
export type DeviceInfo = { name: string; seen: number };

const obj = (v: Json | undefined): { [k: string]: Json } | null => (v && typeof v === "object" && !Array.isArray(v) ? v : null);
const int = (v: Json | undefined): number | null => (typeof v === "number" && Number.isInteger(v) ? v : null);
const str = (v: Json | undefined): string | null => (typeof v === "string" ? v : null);
const clone = <T>(v: T): T => JSON.parse(JSON.stringify(v));

/** A note of this version as it is (unknown fields kept), or a fresh one. */
export function noteFrom(value: Json | undefined): Note {
  const o = obj(value);
  return o && o.v === NOTE_VERSION ? clone(o) : { v: NOTE_VERSION };
}
export function notePin(n: Note): Pin | null {
  const p = obj(n.pin); const at = p ? int(p.at) : null;
  return p && at !== null ? { device: str(p.device), at } : null;
}
export function setNotePin(n: Note, pin: Pin | null) {
  if (pin) n.pin = { device: pin.device, at: pin.at }; else delete n.pin;
}
export function noteDevices(n: Note): Record<string, DeviceInfo> {
  const out: Record<string, DeviceInfo> = {};
  for (const [id, v] of Object.entries(obj(n.devices) ?? {})) { const o = obj(v); out[id] = { name: str(o?.name) ?? "", seen: int(o?.seen) ?? 0 }; }
  return out;
}
export function touchDevice(n: Note, id: string, name: string, now: number) {
  const d = obj(n.devices) ?? {};
  const e = obj(d[id]) ?? {};
  e.name = name; e.seen = now; d[id] = e; n.devices = d;
}
export function noteMarks(n: Note, terminal: string): Marks | null {
  const t = obj(obj(n.threads)?.[terminal]);
  return t ? { heard: int(t.heard), from: str(t.from), fromAt: int(t.fromAt) } : null;
}
function editThread(n: Note, terminal: string, body: (t: { [k: string]: Json }) => void) {
  const all = obj(n.threads) ?? {};
  const t = obj(all[terminal]) ?? {};
  body(t); all[terminal] = t; n.threads = all;
}
/** Marks lines up to `seq` heard; never moves backwards. */
export function markHeard(n: Note, terminal: string, seq: number) {
  editThread(n, terminal, t => { if (seq > (int(t.heard) ?? 0)) t.heard = seq; });
}
export function markFrom(n: Note, terminal: string, device: string, at: number) {
  editThread(n, terminal, t => { t.from = device; t.fromAt = at; });
}
export function removeThread(n: Note, terminal: string) {
  const all = obj(n.threads) ?? {}; delete all[terminal]; n.threads = all;
}

// ---- Rules.swift: which pin wins, and who speaks ---------------------------------------------

export function newestPin(pins: (Pin | null)[]): Pin | null {
  let best: Pin | null = null;
  for (const p of pins) {
    if (!p) continue;
    if (!best || p.at > best.at || (p.at === best.at && (p.device ?? "") > (best.device ?? ""))) best = p;
  }
  return best;
}
export function reconcilePins(byHost: Record<string, Pin | null>): { winner: Pin | null; toUpdate: string[] } {
  const winner = newestPin(Object.values(byHost));
  if (!winner) return { winner: null, toUpdate: [] };
  const same = (p: Pin | null) => !!p && p.device === winner.device && p.at === winner.at;
  return { winner, toUpdate: Object.keys(byHost).filter(k => !same(byHost[k])).sort() };
}

export const PRESENCE_WINDOW_MS = 120_000;
/** 1. a pinned device speaks, for every thread; 2. otherwise the device the person last spoke to that thread from;
 * 3. with neither, or when that device is offline, nobody speaks. */
export function speakingDevice(pin: Pin | null, marks: Marks | null, devices: Record<string, DeviceInfo>, now: number,
                               window = PRESENCE_WINDOW_MS): string | null {
  const id = pin?.device ?? marks?.from ?? null;
  if (!id) return null;
  const d = devices[id];
  return d && now - d.seen <= window ? id : null;
}

// ---- SpeakingRules.swift: one voice at a time -------------------------------------------------

export type SpeakingState = { speakingThread: string | null; muted: boolean; announcements: boolean };
export type Decision = "speak" | "speakNext" | "leaveUnheard";
export function decide(line: { thread: string; isAnnouncement: boolean }, s: SpeakingState): Decision {
  if (s.muted) return "leaveUnheard";
  if (line.isAnnouncement && s.announcements) return "speakNext";
  return line.thread === s.speakingThread ? "speak" : "leaveUnheard";
}
/** What is read aloud: an announcement starts with the session's name, a line from another session with "From <name>." */
export function spokenText(wordsText: string, line: { isAnnouncement: boolean; fromTerminal: string | null }, decision: Decision,
                           sessionName: string, fromName: string | null): string {
  const parts: string[] = [];
  if (line.isAnnouncement && decision === "speakNext") parts.push(sessionName + ".");
  if (line.fromTerminal !== null) { const n = (fromName ?? "").trim(); parts.push(`From ${n || "another session"}.`); }
  parts.push(wordsText);
  return parts.join(" ");
}

/** The seq at or below which no line is unheard: the heard mark, or the person's latest message when that is higher. */
export function unheardFloor(lines: RecordLine[], heard: number | null): number {
  let mine = 0;
  for (const l of lines) if (l.who === "me") mine = l.seq;
  return Math.max(heard ?? 0, mine);
}
export function unheardLines(lines: RecordLine[], heard: number | null): RecordLine[] {
  const f = unheardFloor(lines, heard);
  return lines.filter(l => isAgentLine(l) && l.seq > f);
}
/** What a message sent now marks heard: the last line before it, when that is above the mark already there. */
export function markOnSending(lines: RecordLine[], messageSeq: number, heard: number | null): number | null {
  let last: number | null = null;
  for (const l of lines) if (l.seq < messageSeq) last = l.seq;
  return last !== null && last > (heard ?? 0) ? last : null;
}

// ---- Herdr.swift and Rules.swift: a permission request, terminal names ------------------------

/** What is asked, for reading: herdr-core's leading "approve" removed, white space tidied, cut to `limit`. Never what an
 * Allow names: that is the request exactly as herdr-core gave it. */
export function requestShown(msg: string, limit = 400): string {
  const w = msg.replace(/^\s*approve\s+/iu, "").split(/\s+/u).filter(Boolean).join(" ");
  return graphemes(w).slice(0, limit).join("");
}
export function displayName(t: { address: string; name?: string | null; title?: string | null; cwd?: string | null; status?: { title?: string | null } | null }): string {
  if (t.name) return t.name;
  const title = (t.title ?? t.status?.title ?? "").trim();
  if (title && !["claude code", "claude", "zsh", "bash", "sh"].includes(title.toLowerCase())) return title;
  const folder = (t.cwd ?? "").split("/").filter(Boolean).pop() ?? "";
  return folder || t.address;
}
/** Terminal ids that may reach a shell or a path: what herdr-core hands out (`t7`). */
export function isSafeTerminalId(id: string): boolean {
  return id.length > 0 && id !== "." && id !== ".." && Buffer.byteLength(id) <= 64 && /^[A-Za-z0-9._-]+$/.test(id);
}

// ---- Thread.swift: what the agent wrote during a turn ----------------------------------------

export const TURN_MAX_LINES = 45;
const isMessageLine = (l: string) => /^\s*\S{0,2}\s*\[voice[;\]]/u.test(l);
const isRule = (l: string) => /^\s*[╭╰┌└]?[─━═]{10,}[╮╯┐┘]?\s*$/u.test(l);
const isBareBar = (l: string) => /^\s*┃\s*$/u.test(l);
const isHeavyRule = (l: string) => /^\s*╹?▀{20,}/u.test(l);
const isBoxEdge = (l: string) => /^\s*[┃╹/]/u.test(l);

/** The text after the last `[voice` line on the screen, without the program's input box and without the lines that run the
 * speak command; at most the last 45 lines; null when nothing is left. */
export function turnText(screen: string): string | null {
  let lines = screen.split("\n").map(l => l.replace(/[ \t\r]+$/, ""));
  let at = -1;
  for (let i = lines.length - 1; i >= 0; i--) if (isMessageLine(lines[i])) { at = i; break; }
  const rules = lines.map((l, i) => (i > at && isRule(l) ? i : -1)).filter(i => i >= 0);
  if (rules.length >= 2 && lines.length - rules[rules.length - 2] <= 14 && rules[rules.length - 1] - rules[rules.length - 2] <= 8) {
    lines = lines.slice(0, rules[rules.length - 2]);
  } else if (rules.length && lines.slice(rules[rules.length - 1] + 1).filter(l => l !== "").length <= 3) {
    lines = lines.slice(0, rules[rules.length - 1]);
  }
  lines = lines.filter(l => !isRule(l));
  for (let i = Math.max(at + 1, lines.length - 12); i < lines.length; i++) {
    const tail = lines.slice(i);
    if (isBareBar(lines[i]) && tail.some(isHeavyRule) && tail.every(l => l === "" || isBoxEdge(l))) { lines = lines.slice(0, i); break; }
  }
  let rest = lines;
  if (at >= 0) {
    let j = at + 1;
    while (j < lines.length && lines[j] !== "") j++;
    rest = lines.slice(Math.min(j, lines.length));
  }
  const own = rest.filter(l => !l.includes("herdr-voice/say"));
  const out: string[] = [];
  for (const l of own) { if (l === "") { if (out.length && out[out.length - 1] !== "") out.push(""); } else out.push(l); }
  while (out.length && out[out.length - 1] === "") out.pop();
  const kept = out.slice(-TURN_MAX_LINES);
  while (kept.length && kept[0] === "") kept.shift();
  const joined = kept.join("\n");
  return joined === "" ? null : joined;
}

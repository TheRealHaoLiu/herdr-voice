// herdr-voice server: an optional gateway for clients that cannot transcribe or reach a host by themselves (the web page in
// index.html, the handheld client in ../clients/handheld). It follows CONTRACT.md like any other client:
//   - the person's words go through `hear` on the agent's host (tag, notes, instruction, tidying and sending are hear's);
//   - the agent's words come from the host's record (`threads/<terminal>.tsv`, written by `say`);
//   - heard marks, the pin and which device speaks live in herdr-core's shared note on each host, as the phone app keeps them;
//   - the rules that need the sound (phantom guard, the phrase for yes, the phrase that stops) run here, where speech is
//     transcribed, ported from the phone app (rules.ts);
//   - speech itself is done by a worker on this machine that takes jobs over loopback-only routes (speech.ts).
import { createHash, timingSafeEqual } from "node:crypto";
import { chmodSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { Core, Host, RPCError, installedFiles, loadPrograms } from "./core.ts";
import { SpeechJobs, toSpeechWav } from "./speech.ts";
import {
  type Note, type Pin, type RecordLine, decide, displayName, droppedNotice, fromTerminal, hearAnswer, hearMessage, hearNow, hearStop,
  isNearSilent, isSafeTerminalId, judge, markFrom, markHeard, markOnSending, noteDevices, noteMarks, notePin, reconcilePins,
  replyEntered, replyRefusal, replySent, requestShown, setNotePin, shownLine, speakingDevice, spokenText, stopInUse, stopMatches,
  touchDevice, turnText, unheardLines, withoutSounds,
} from "./rules.ts";

const ROOT = import.meta.dir;
const REPO = `${ROOT}/..`;
const STATE = process.env.HERDR_VOICE_STATE ?? `${homedir()}/.local/state/herdr-voice`; // key, certificate, settings
// Settings a person writes (see config.example.json): read at start.
const CONFIG_F = process.env.HERDR_VOICE_CONFIG ?? `${homedir()}/.config/herdr-voice/config.json`;
const CONFIG: any = (() => { try { return JSON.parse(readFileSync(CONFIG_F, "utf8")); } catch { return {}; } })();
// The data folder of the host commands on this machine. Unset, it is `~/.local/share/herdr-voice`, as on every other host.
const LOCAL_DIR = process.env.HERDR_VOICE_DIR || null;
const FFMPEG = process.env.HERDR_VOICE_FFMPEG ?? "ffmpeg";
const HC = process.env.HERDR_VOICE_HC ?? "hc";
const num = (v: string | undefined, d: number) => { const n = Number(v); return Number.isFinite(n) && n >= 0 ? n : d; };
const COLLECT_WAIT_MS = num(process.env.HERDR_VOICE_COLLECT_WAIT_MS, 25000); // longest a collect waits for a change
const GRACE_MS = num(process.env.HERDR_VOICE_GRACE_MS, 6000);   // how long a sent message may take to start a turn
const POLL_MS = num(process.env.HERDR_VOICE_POLL_MS, 700);      // status reads while a collect waits
const WATCH_MS = num(process.env.HERDR_VOICE_WATCH_MS, 1000);   // the records of this machine are looked at this often
const LIVE_MS = 40000;                                           // a client counts as connected this long after a request

// Where the server listens. Always on this computer's loopback address. In the mode "network" (state file `mode`) also on
// one address of this computer for phones and handhelds: the one setup found and wrote to the state file `address`.
const LOOP = "127.0.0.1";
const readState = (name: string) => { try { return readFileSync(`${STATE}/${name}`, "utf8").trim(); } catch { return ""; } };
const MODE = (process.env.HERDR_VOICE_MODE ?? readState("mode")) === "network" ? "network" : "local";
const LAN = MODE === "network" ? (process.env.HERDR_VOICE_BIND ?? readState("address")) : "";
if (MODE === "network" && !/^\d{1,3}(\.\d{1,3}){3}$/.test(LAN)) { console.error(`The network mode is on but no address is recorded. Run: bin/setup  (it writes ${STATE}/address)`); process.exit(1); }
function savedPort(): number {
  const n = Number(readState("port"));
  return Number.isInteger(n) && n >= 1024 && n <= 65534 ? n : 8443;
}
const PORT = Number(process.env.HERDR_VOICE_PORT ?? savedPort());
// Source addresses allowed in (optional, a regular expression). Without it the access key and HTTPS are the gate.
const ALLOW_SRC = process.env.HERDR_VOICE_ALLOW ?? (typeof CONFIG.allow === "string" ? CONFIG.allow.trim() : "");
const ALLOW = ALLOW_SRC ? new RegExp(ALLOW_SRC) : null;
const refusedAt = new Map<string, number>();
function allowed(ip: string): boolean {
  if (ip === LOOP || !ALLOW || ALLOW.test(ip)) return true;
  if (Date.now() - (refusedAt.get(ip) ?? 0) > 60000) { refusedAt.set(ip, Date.now()); console.log(`refused a request from ${ip || "an unknown address"}`); }
  return false;
}
// The rules that need the sound. `guard`: the phantom guard (default on). `stop`: the phrase that stops the agent.
const GUARD_ON = CONFIG.guard !== false;
const STOP_SETTING: string | null = typeof CONFIG.stop === "string" ? CONFIG.stop : null;

const PSK = readFileSync(`${STATE}/psk`, "utf8").trim();
mkdirSync(`${STATE}/tmp`, { recursive: true, mode: 0o700 });

// This server speaks for the person, not for an agent: if it was started inside an hc terminal, that identity is dropped
// so herdr-core does not stamp what it does as a peer terminal's. The environment is handed over explicitly.
const CHILD_ENV: Record<string, string> = Object.fromEntries(Object.entries(process.env).filter(([k, v]) => k !== "HC_TERMINAL_ID" && v !== undefined)) as Record<string, string>;

const core = new Core([HC, "connect"], CHILD_ENV);
const PROGRAMS = loadPrograms(`${REPO}/programs`);
const FILES = installedFiles(REPO);
const speech = new SpeechJobs();
const EPOCH = Date.now(); // lets clients notice a restarted server, whose item numbers start again

// ---- hosts and addresses ---------------------------------------------------------------------
type Addr = { machine: string | null; tid: string; full: string };
function parseAddr(a: string): Addr | null {
  const m = /^(?:([A-Za-z0-9._-]{1,64})\/)?([A-Za-z0-9._-]{1,64})$/.exec(a);
  if (!m || !isSafeTerminalId(m[2]) || m[1] === "." || m[1] === "..") return null;
  return { machine: m[1] ?? null, tid: m[2], full: a };
}
const hosts = new Map<string, Host>();
function hostOf(machine: string | null): Host {
  const k = machine ?? "";
  let h = hosts.get(k);
  if (!h) { h = new Host(core, machine, () => FILES, LOCAL_DIR); hosts.set(k, h); }
  return h;
}
let machineCache = { at: 0, names: [] as string[] };
async function liveMachines(): Promise<string[]> {
  if (Date.now() - machineCache.at < 30000) return machineCache.names;
  try {
    const names = (await core.machines()).filter(m => m.state === "connected" && /^[A-Za-z0-9._-]{1,64}$/.test(String(m.name))).map(m => String(m.name));
    machineCache = { at: Date.now(), names };
  } catch {}
  return machineCache.names;
}
const allHosts = async () => [hostOf(null), ...(await liveMachines()).map(hostOf)];

const labels = new Map<string, { at: number; label: string }>();
async function labelOf(address: string): Promise<string> {
  const hit = labels.get(address);
  if (hit && Date.now() - hit.at < 60000) return hit.label;
  let label = address.split("/").pop()!;
  try { label = displayName(await core.terminal(address)); } catch {}
  labels.set(address, { at: Date.now(), label });
  return label;
}
type Status = { state: string; kind: string; msg: string; app: string; turn: number | null };
async function statusOf(address: string): Promise<Status> {
  try {
    const t = await core.terminal(address);
    const s = typeof t?.status === "object" && t.status ? t.status : null;
    return { state: String(s?.state ?? (typeof t?.status === "string" ? t.status : "unknown")), kind: String(s?.kind ?? ""), msg: String(s?.msg ?? ""),
             app: String(s?.app ?? ""), turn: typeof t?.turn === "number" ? t.turn : null };
  } catch { return { state: "unknown", kind: "", msg: "", app: "", turn: null }; }
}
async function screenOf(a: Addr): Promise<string> {
  try { return turnText(await core.screen(a.full, 300)) ?? ""; } catch { return ""; }
}
const has = (app: string, key: string) => !!PROGRAMS[app]?.[key];

// ---- speech -------------------------------------------------------------------------------
const STT_FAILED = "Could not turn that into text. Speech is done by a worker on the server's machine, and none is running. Until there is one, type instead.";
async function tts(text: string): Promise<string | null> { // WAV, base64; null when it cannot be voiced right now
  try { const r = await speech.run({ kind: "tts", text }, 30000); return typeof r.audio === "string" && r.audio.length > 200 ? r.audio : null; }
  catch { return null; }
}

// ---- devices: each page or handheld that connects -------------------------------------------
// A device is known by the id it sends (x-voice-client), its name by x-voice-name. Its open thread is the one it last
// opened or talked to; with one voice at a time, that is the only thread whose lines it reads aloud (announcements aside).
type Item = { id: number; kind: "progress" | "announcement" | "me"; address: string; seq: number; at: number; who: string; from: string;
              relayed: string | null; text: string; file: boolean; play: boolean; spoken: string; audio?: string | null;
              deviceName?: string | null };
type Client = { id: string; name: string; seen: number; open: string | null; announcements: boolean; wantAudio: boolean; muted: boolean;
                outbox: Item[]; waiters: Set<() => void>;
                /** The newest line of each thread handed to this device to be read aloud. */
                handed: Map<string, number> };
const clients = new Map<string, Client>();
let itemSeq = 0;
const isLive = (c: Client) => Date.now() - c.seen < LIVE_MS;
const liveClients = () => [...clients.values()].filter(isLive);
function deviceId(raw: string | null): string {
  const s = (raw ?? "").replace(/[^A-Za-z0-9._-]/g, "-").slice(0, 64).replace(/^[.-]+/, "");
  return s && isSafeTerminalId(s) ? s : "unknown";
}
function clientOf(req: Request): Client {
  const id = deviceId(req.headers.get("x-voice-client"));
  let c = clients.get(id);
  const fresh = !c || !isLive(c);
  if (!c) {
    const named = (req.headers.get("x-voice-name") ?? "").replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, 60);
    c = { id, name: named || (id.startsWith("page-") ? "Web page" : id), seen: 0, open: null, announcements: true, wantAudio: true, muted: false, outbox: [], waiters: new Set(), handed: new Map() };
    clients.set(id, c);
  }
  c.seen = Date.now();
  if (fresh) void presence([c]);
  return c;
}
/** The note's devices, with this server's connected devices counted as seen now (their next heartbeat may not be in yet). */
function devicesOf(note: Note) {
  const d = noteDevices(note);
  for (const c of liveClients()) d[c.id] = { name: c.name, seen: Date.now() };
  return d;
}
/** A device's name as the note knows it, for the page's "from <device>" label; null when it is not known. */
const deviceNameOf = (devices: Record<string, { name: string }>, id: string | null) => (id && devices[id]?.name) || null;
/** Where a thread's replies are read aloud, for the page's reply line. Display only: who speaks is speakingDevice's.
 * `name` is the device the rules point at (the pin, else the device the person last talked from), even while it is
 * offline and its lines wait; `mine` is whether this device is the one that speaks now. */
function speakerOf(c: Client, note: Note | null, tid: string) {
  if (!note) return { mine: false, name: null, pinned: false };
  const pin = notePin(note), marks = noteMarks(note, tid), devices = devicesOf(note);
  const id = pin?.device ?? marks?.from ?? null;
  return { mine: !!id && speakingDevice(pin, marks, devices, Date.now()) === c.id, name: deviceNameOf(devices, id), pinned: !!pin?.device };
}
/** Keeps the connected devices' `seen` time fresh in every host's note, so other devices know they are online. */
async function presence(list = liveClients()) {
  if (!list.length) return;
  for (const h of await allHosts()) {
    try { await h.noteUpdate(n => { for (const c of list) touchDevice(n, c.id, c.name, Date.now()); }); } catch {}
  }
}
let beats = 0;
setInterval(() => { void presence(); if (++beats % 10 === 1) void reconcilePin(); }, 30000);

/** On start and now and then: the newest pin over every host is copied over the older ones (PinSync.reconcile). */
async function reconcilePin(): Promise<Pin | null> {
  const byHost: Record<string, Pin | null> = {};
  const hs = await allHosts();
  for (const h of hs) { try { byHost[h.machine ?? ""] = notePin((await h.noteRead()).note); } catch {} }
  const { winner, toUpdate } = reconcilePins(byHost);
  for (const h of hs) if (toUpdate.includes(h.machine ?? "")) { try { await h.noteUpdate(n => setNotePin(n, winner)); } catch {} }
  return winner;
}
async function setPin(pin: Pin | null) {
  for (const h of await allHosts()) await h.noteUpdate(n => setNotePin(n, pin));
}

/** Hands an item to a device; false when that line is already there, or was already handed to be read (it is not handed over twice). */
function push(c: Client, x: Omit<Item, "id">): boolean {
  if (clients.get(c.id) !== c) return false; // it has left (see `leave`)
  if (c.outbox.some(o => o.address === x.address && o.seq === x.seq && o.kind === x.kind)) return false;
  // nor a line it was already handed to be read and has taken off its stream (opening a thread can hand a new line over
  // before the watch does)
  if (x.play && x.seq <= (c.handed.get(x.address) ?? 0)) return false;
  c.outbox.push({ id: ++itemSeq, ...x });
  if (x.play) c.handed.set(x.address, Math.max(c.handed.get(x.address) ?? 0, x.seq));
  if (c.outbox.length > 300) c.outbox.shift();
  for (const wake of c.waiters) wake(); c.waiters.clear();
  return true;
}
/**
 * A device says it has stopped listening (its app closed, or went over to working by itself). It is forgotten at once: without
 * this it would count as connected for `LIVE_MS` more, and a line handed to it in that time would be marked heard though
 * nobody heard it. A stream of its that is still waiting ends empty. Its next request makes it a new device again.
 */
function leave(c: Client) {
  if (clients.get(c.id) === c) clients.delete(c.id);
  c.outbox = [];
  for (const wake of c.waiters) wake(); c.waiters.clear();
}
/** Lines up to `seq` were heard: in the note (never backwards) and on the host. Failures never fail what caused them. */
async function heard(h: Host, tid: string, seq: number) {
  try { await h.noteUpdate(n => markHeard(n, tid, seq)); await h.heardOnHost(tid, seq); } catch {}
}
async function itemFor(h: Host, tid: string, l: RecordLine, c: Client, speaker: string | null, name: string): Promise<Omit<Item, "id">> {
  const address = h.address(tid);
  const isAnn = l.who === "announce";
  const decision = c.id === speaker ? decide({ thread: address, isAnnouncement: isAnn }, { speakingThread: c.open, muted: c.muted, announcements: c.announcements }) : "leaveUnheard";
  const ft = fromTerminal(l);
  const relayed = ft && isSafeTerminalId(ft) ? await labelOf(h.address(ft)) : null;
  const shownAs = decision === "leaveUnheard" ? (isAnn ? "speakNext" : "speak") : decision;
  return {
    kind: l.who === "me" ? "me" : address === c.open ? "progress" : "announcement", address, seq: l.seq, at: l.at * 1000, who: l.who,
    from: h.machine ? `${name}, on ${h.machine}` : name, relayed, text: l.words, file: !!l.file,
    play: l.who !== "me" && decision !== "leaveUnheard",
    spoken: spokenText(l.words, { isAnnouncement: isAnn, fromTerminal: ft }, shownAs, name, relayed),
  };
}

// New lines in a thread: each connected device that has the thread open gets them, and every device that takes announcements
// gets announcements; only the device that speaks reads them aloud (CONTRACT.md, "Which device speaks").
async function deliver(h: Host, tid: string, lines: RecordLine[]) {
  const live = liveClients();
  if (!live.length || !lines.length) return;
  const address = h.address(tid);
  let note: Note = { v: 1 }; // without the note nobody is known to speak, and the lines are still shown
  try { note = (await h.noteRead()).note; } catch {}
  const speaker = speakingDevice(notePin(note), noteMarks(note, tid), devicesOf(note), Date.now());
  const name = await labelOf(address);
  const devices = devicesOf(note);
  let played = 0;
  for (const l of lines) for (const c of live) {
    if (l.who === "me") { if (l.device !== c.id && c.open === address) push(c, { ...await itemFor(h, tid, l, c, speaker, name), deviceName: deviceNameOf(devices, l.device) }); continue; }
    if (c.open !== address && !(l.who === "announce" && c.announcements)) continue;
    const x = await itemFor(h, tid, l, c, speaker, name);
    if (push(c, x) && x.play) played = Math.max(played, l.seq); // a line already handed over is not marked heard again
  }
  // a line counts as heard when it starts playing; for a thin client that is when it is handed over to be played
  if (played) await heard(h, tid, played);
}

// The watch: one call per host lists the newest seq of every thread; only threads that moved are read.
// A thread a device is sending to is left until the send is done: who speaks is decided from the note's `from`, which the
// send writes only after `hear` has come back, and a fast reply would otherwise be decided before it (seen with a real
// herdr-core, whose one channel answers calls in order, so the watch's calls fall in between the send's).
const known = new Map<string, Map<string, number>>();
const watching = new Set<string>();
const sending = new Map<string, number>(); // address -> sends in progress
async function watchHost(h: Host) {
  const key = h.machine ?? "";
  if (watching.has(key)) return;
  watching.add(key);
  try {
    const seqs = await h.seqs();
    const prev = known.get(key);
    if (!prev || !liveClients().length) { known.set(key, seqs); return; } // first look, or nobody to tell: start from now
    for (const [tid, seq] of seqs) {
      const was = prev.get(tid) ?? 0;
      if (seq === was || sending.has(h.address(tid))) continue;
      prev.set(tid, seq);
      if (seq < was) continue; // the counter went back (the record was deleted): start again from there
      const lines = await h.readRecord(tid, was);
      // a line written after the counters were read is delivered now, so the next look starts after it
      for (const l of lines) if (l.seq > (prev.get(tid) ?? 0)) prev.set(tid, l.seq);
      await deliver(h, tid, lines);
    }
  } catch {} finally { watching.delete(key); }
}
setInterval(() => void watchHost(hostOf(null)), WATCH_MS);
let remoteTick = 0;
setInterval(async () => { if (remoteTick++ % 3 === 0) for (const m of await liveMachines()) void watchHost(hostOf(m)); }, WATCH_MS);

/** A device opens a thread: it becomes its speaking thread, and when this device is the one that speaks, what was missed is
 * read in order (SpeakingState.open, UnheardCount). Returns the record and the lines that are being read. */
async function openThread(c: Client, a: Addr): Promise<{ lines: RecordLine[]; reading: Set<number>; note: Note | null }> {
  const old = c.open;
  c.open = a.full;
  if (old !== a.full) c.outbox = c.outbox.filter(x => x.address !== old || x.kind !== "progress" || !x.play); // the old thread's voice stops
  const h = hostOf(a.machine);
  await h.ensureInstalled();
  const lines = await h.readRecord(a.tid);
  const reading = new Set<number>();
  let note: Note;
  try { note = (await h.noteRead()).note; } catch { return { lines, reading, note: null }; }
  const marks = noteMarks(note, a.tid);
  const missed = unheardLines(lines, marks?.heard ?? null);
  if (!missed.length || speakingDevice(notePin(note), marks, devicesOf(note), Date.now()) !== c.id) return { lines, reading, note };
  const name = await labelOf(a.full);
  // A line already handed to this device to be read is not handed over again. Its heard mark is written just after it is
  // handed over; a thread opened again in that moment (the apps do so right after a send) found it missed, and the device
  // read it twice (seen on the phone).
  const handed = c.handed.get(a.full) ?? 0;
  for (const l of missed) {
    if (l.seq <= handed) continue;
    const x = await itemFor(h, a.tid, l, c, c.id, name);
    if (!x.play) continue;
    c.outbox = c.outbox.filter(o => !(o.address === a.full && o.seq === l.seq));
    push(c, x); reading.add(l.seq);
  }
  if (reading.size) await heard(h, a.tid, Math.max(...reading));
  return { lines, reading, note };
}

// ---- asking, sending, following a turn ------------------------------------------------------
/** A request on screen. `what` is the request exactly as herdr-core gave it (one line), which an Allow names in full;
 * `shown` is the same request tidied for reading, not cut: what the card shows is what it approves. */
async function askOf(st: Status, wantAudio: boolean) {
  const permission = st.kind === "permission";
  const shown = permission ? requestShown(st.msg, 100000) : "";
  const text = permission ? (shown ? `It is asking for permission: ${shown}` : "It is asking for permission.") : "It has stopped to ask you something. Answer it in Herdr.";
  const can = permission && has(st.app, "allow") && has(st.app, "deny");
  const say = permission ? "It is asking for your permission." : text; // the request itself is shown, not read out
  return { text, what: permission ? shownLine(st.msg) : "", shown, can, permission, say, audio: wantAudio ? await tts(say) : null };
}

// A message that was just sent: a reply is expected even while the agent has not started yet.
const pending = new Map<string, { turn: number | null; at: number; sawWorking: boolean }>();

async function markDelivered(h: Host, tid: string, c: Client, heardBefore: number | null) {
  try {
    const lines = await h.readRecord(tid, heardBefore ?? 0);
    let mine: RecordLine | null = null;
    for (const l of lines) if (l.who === "me" && l.device === c.id) mine = l;
    const seq = mine ? markOnSending(lines, mine.seq, heardBefore) : null;
    if (seq !== null) await heard(h, tid, seq);
    await h.noteUpdate(n => markFrom(n, tid, c.id, Date.now()));
  } catch {}
}

/** Runs a send with the watch holding off its thread until the send has marked who talked (see `sending`). */
async function whileSending<T>(address: string, f: () => Promise<T>): Promise<T> {
  sending.set(address, (sending.get(address) ?? 0) + 1);
  try { return await f(); }
  finally { const n = (sending.get(address) ?? 1) - 1; if (n > 0) sending.set(address, n); else sending.delete(address); }
}

async function say(c: Client, a: Addr, body: any, spoken: boolean, wantAudio: boolean) {
  c.open = a.full;
  const h = hostOf(a.machine);
  const yes = await h.yesPhrase();
  let words = String(body?.text ?? "").trim().slice(0, 4000);
  if (!words) return { heard: "", error: "I didn't catch anything." };
  if (spoken) {
    // the rules of "Saying yes, and stopping", judged on the words as heard (the sound was judged by /api/hear)
    const v = judge(words, null, GUARD_ON, yes);
    if ("drop" in v) return { heard: v.drop.heard, dropped: v.drop.reason, error: droppedNotice(v.drop.heard, v.drop.reason, yes) };
    words = v.send;
    const stop = stopInUse(STOP_SETTING, yes);
    if (stop && stopMatches(withoutSounds(words), stop, yes)) {
      const r = await h.hear(hearStop(a.tid));
      const stopped = r.status === "stopped";
      return { heard: words, stopAgent: true, stopped, status: (await statusOf(a.full)).state, note: stopped ? "Stopped." : "Nothing to stop." };
    }
  }
  let image: string | null = null;
  if (body?.image && typeof body.image.data === "string") {
    const name = String(body.image.name ?? "picture.jpg").replace(/[^A-Za-z0-9._-]/g, "_").slice(0, 80) || "picture.jpg";
    const data = new Uint8Array(Buffer.from(body.image.data, "base64"));
    if (!data.length || data.length > 8 * 1024 * 1024) return { heard: words, error: "That picture is too large to send (8 MB at most)." };
    image = await core.put(a.full, name, data);
  }
  const before = await statusOf(a.full);
  let heardMark: number | null = null, unheard = 0;
  try {
    const marks = noteMarks((await h.noteRead()).note, a.tid);
    heardMark = marks?.heard ?? null;
    unheard = unheardLines(await h.readRecord(a.tid), heardMark).length;
  } catch {}
  const interrupted = typeof body?.interrupted === "string" ? body.interrupted : null;
  const r = await h.hear(hearMessage(a.tid, c.id, words, !spoken, { heardTail: interrupted, unheardLines: unheard }, image));
  if (replySent(r) || replyEntered(r)) await markDelivered(h, a.tid, c, heardMark);
  if (replyEntered(r)) return { heard: words, command: true, status: (await statusOf(a.full)).state, spoken: "", audio: null };
  if (!replySent(r)) {
    const out: any = { heard: words, error: replyRefusal(r) ?? `The machine answered ${r.status}.`, status: (await statusOf(a.full)).state };
    if (r.status === "denied-not-sent" || r.detail === "blocked-permission") { const st = await statusOf(a.full); if (st.state === "blocked") out.ask = await askOf(st, wantAudio); }
    return out;
  }
  const note = r.status === "denied-sent" ? "A waiting permission request was denied first." : undefined;
  // a message to a working agent waits until its current step ends; "send now" has it read at once
  if (before.state === "working") return { heard: words, steered: true, status: "working", ...(note ? { note } : {}) };
  pending.set(a.full, { turn: before.turn, at: Date.now(), sawWorking: false });
  return { heard: words, status: "working", spoken: "", audio: null, ...(note ? { note } : {}) };
}

/** Waits for the turn to move on: blocked (with what is asked), or no longer working, or the wait runs out (still working).
 * The agent's spoken lines are not in the answer: they arrive on the device's stream (/api/announcements). */
async function collect(c: Client, a: Addr, wantAudio: boolean) {
  c.open = a.full;
  const deadline = Date.now() + COLLECT_WAIT_MS;
  for (;;) {
    const st = await statusOf(a.full);
    const p = pending.get(a.full);
    if (st.state === "blocked") {
      pending.delete(a.full);
      return { status: "blocked", spoken: "", audio: null, blocked: true, ask: await askOf(st, wantAudio), screen: await screenOf(a) };
    }
    if (st.state === "working") { if (p) p.sawWorking = true; }
    else {
      const waiting = p && !p.sawWorking && !(st.turn !== null && p.turn !== null && st.turn > p.turn) && Date.now() - p.at < GRACE_MS;
      if (!waiting) { pending.delete(a.full); return { status: st.state, spoken: "", audio: null, screen: await screenOf(a) }; }
    }
    if (Date.now() >= deadline) return { status: "working", spoken: "", audio: null };
    await Bun.sleep(POLL_MS);
  }
}

async function answer(c: Client, a: Addr, choice: string, what: string | null, wantAudio: boolean) {
  if (choice !== "allow" && choice !== "deny") return { answered: false, error: "Say allow or deny." };
  c.open = a.full;
  const h = hostOf(a.machine);
  const before = await statusOf(a.full);
  // an Allow carries the request the person was shown, in full; hear presses nothing when the one on screen differs
  const r = await h.hear(hearAnswer(a.tid, choice === "allow", choice === "allow" ? (what ?? "") : (what || null)));
  if (r.status === "answered") {
    pending.set(a.full, { turn: before.turn, at: Date.now(), sawWorking: false });
    return { answered: true, choice, status: (await statusOf(a.full)).state };
  }
  if (r.status === "changed") {
    const st = await statusOf(a.full);
    return { answered: false, changed: true, error: replyRefusal(r), ...(st.state === "blocked" ? { ask: await askOf(st, wantAudio) } : {}) };
  }
  return { answered: false, error: replyRefusal(r) ?? `The machine answered ${r.status}.` };
}

async function sessions() {
  const out: any[] = [];
  const remote = new Set(await liveMachines());
  const all = await core.terminals();
  const byAddress = new Map<string, any>();
  for (const t of all) { const a = parseAddr(String(t?.address ?? "")); if (a) byAddress.set(a.full, t); }
  for (const t of all) {
    const a = parseAddr(String(t?.address ?? ""));
    const st = typeof t?.status === "object" && t.status ? t.status : null;
    if (!a || t.state !== "live" || !st || (a.machine && !remote.has(a.machine))) continue;
    const title = typeof (t.title ?? st.title) === "string" && !/^(claude code|claude|zsh|bash|sh)?$/i.test(String(t.title ?? st.title).trim()) ? String(t.title ?? st.title).trim() : null;
    out.push({ address: a.full, machine: a.machine ?? "This machine", name: t.name ?? null, title, status: st.state ?? null, app: st.app ?? null,
               folder: String(t.cwd ?? "").split("/").filter(Boolean).pop() ?? "", active_ms: t.status_ms ?? t.created_ms ?? 0,
               can_now: has(String(st.app ?? ""), "now") });
  }
  // how many lines wait unheard in each thread: the number a phone shows beside it
  const notes = new Map<string, Note | null>();
  for (const s of out) {
    const a = parseAddr(s.address)!, key = a.machine ?? "", h = hostOf(a.machine);
    if (!notes.has(key)) notes.set(key, await h.noteRead().then(r => r.note, () => null));
    const n = notes.get(key);
    s.unheard = n ? await unheardOf(h, a.tid, known.get(key)?.get(a.tid) ?? 0, noteMarks(n, a.tid)?.heard ?? null) : 0;
  }
  const listed = new Set(out.map(s => s.address));
  const parents = new Map(out.map(s => [s.address, listedParent(s.address, byAddress, listed)]));
  for (const s of out) { // a loop among listed sessions: none of its members has a parent
    const seen = new Set<string>(); let p = parents.get(s.address) ?? null;
    while (p && p !== s.address && !seen.has(p)) { seen.add(p); p = parents.get(p) ?? null; }
    s.parent = p === s.address ? null : parents.get(s.address) ?? null;
  }
  return out.sort((x, y) => y.active_ms - x.active_ms);
}
// A thread's record is read only when its newest line is above the heard mark, and the count is kept until either moves.
const unheardKept = new Map<string, { top: number; heard: number; n: number }>();
async function unheardOf(h: Host, tid: string, top: number, heard: number | null): Promise<number> {
  const mark = heard ?? 0;
  if (top <= mark) return 0;
  const key = h.address(tid), kept = unheardKept.get(key);
  if (kept && kept.top === top && kept.heard === mark) return kept.n;
  let n = 0;
  try { n = unheardLines(await h.readRecord(tid, mark), heard).length; } catch { return kept?.n ?? 0; }
  unheardKept.set(key, { top, heard: mark, n });
  return n;
}
/** The session that started this one: herdr-core gives each terminal the id of the terminal that started it (`parent`, a
 * terminal of the same machine). The nearest ancestor that is itself listed, in the same address form; ancestors that are not
 * listed (not live, not an agent) are passed over. None, a parent named on another machine, or a loop: null. */
function listedParent(address: string, byAddress: Map<string, any>, listed: Set<string>): string | null {
  const machine = parseAddr(address)?.machine ?? null;
  const seen = new Set([address]);
  let t = byAddress.get(address);
  for (;;) {
    const p = t?.parent;
    if (typeof p !== "string" || !isSafeTerminalId(p)) return null; // none, or not a terminal id (an address on another machine)
    const up = machine ? `${machine}/${p}` : p;
    if (seen.has(up)) return null;
    seen.add(up);
    if (listed.has(up)) return up;
    t = byAddress.get(up);
    if (!t) return null;
  }
}

async function history(c: Client, a: Addr, limit: number) {
  const { lines, reading, note } = await openThread(c, a);
  const h = hostOf(a.machine);
  const devices = note ? devicesOf(note) : {};
  const items = [];
  for (const l of lines.filter(l => !reading.has(l.seq)).slice(-Math.max(1, Math.min(limit || 60, 300)))) {
    const ft = fromTerminal(l);
    items.push({ seq: l.seq, at: l.at * 1000, who: l.who, text: l.words, file: !!l.file,
                 ...(l.who === "me" ? { device: l.device, deviceName: deviceNameOf(devices, l.device) } : {}),
                 ...(ft && isSafeTerminalId(ft) ? { relayed: await labelOf(h.address(ft)) } : {}) });
  }
  return { items, reading: reading.size, speaker: speakerOf(c, note, a.tid) };
}

async function stream(c: Client, after: number, waitSecs: number) {
  if (after > itemSeq) after = -1; // a number from before a restart: start from now, and keep what waits for this device
  c.outbox = c.outbox.filter(x => x.id > after);
  if (after < 0) return { items: [], last: c.outbox.length ? c.outbox[0].id - 1 : itemSeq, epoch: EPOCH }; // a new client starts from now
  if (!c.outbox.length && waitSecs > 0)
    await new Promise<void>(res => { const t = setTimeout(res, Math.min(waitSecs, 30) * 1000); c.waiters.add(() => { clearTimeout(t); res(); }); });
  if (clients.get(c.id) !== c) return { items: [], last: after, epoch: EPOCH }; // it left while this waited
  c.seen = Date.now();
  const items = [];
  for (const x of c.outbox.filter(x => x.id > after)) {
    if (x.play && c.wantAudio && x.audio === undefined) x.audio = await tts(x.spoken);
    items.push({ id: x.id, kind: x.kind, address: x.address, seq: x.seq, at: x.at, who: x.who, from: x.from, relayed: x.relayed, text: x.text,
                 file: x.file, play: x.play, say: x.play ? x.spoken : "", audio: x.play && c.wantAudio ? x.audio ?? null : null,
                 ...(x.kind === "me" ? { deviceName: x.deviceName ?? null } : {}) });
  }
  return { items, last: items.length ? items[items.length - 1].id : after, epoch: EPOCH };
}

// ---- http -----------------------------------------------------------------------------------
const ipOf = (req: Request, server: any) => String(server.requestIP(req)?.address ?? "").replace(/^::ffff:/, "");
// One key per paired device (devices.json in the state folder keeps only a SHA-256 of each, never the key). The shared key
// (`psk`) is for programs on this machine only: the helper, its speech worker and the page opened here.
type Device = { id: string; name: string; ip_at_pairing: string; hash: string; created: number; last_seen: number };
const DEVICES_FILE = `${STATE}/devices.json`;
let devices: Device[] = (() => { try { const d = JSON.parse(readFileSync(DEVICES_FILE, "utf8")); return Array.isArray(d) ? d.filter((x: any) => x && typeof x.hash === "string") : []; } catch { return []; } })();
let devicesSaved = 0;
function saveDevices() {
  const tmp = `${DEVICES_FILE}.tmp-${process.pid}`;
  writeFileSync(tmp, JSON.stringify(devices, null, 1), { mode: 0o600 });
  chmodSync(tmp, 0o600); renameSync(tmp, DEVICES_FILE); devicesSaved = Date.now();
}
const sha256 = (s: string) => createHash("sha256").update(s).digest();
function addDevice(name: string, ip: string): string {
  const key = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
  const now = Date.now();
  devices.push({ id: Buffer.from(crypto.getRandomValues(new Uint8Array(9))).toString("base64url"), name, ip_at_pairing: ip, hash: sha256(key).toString("hex"), created: now, last_seen: now });
  saveDevices();
  console.log(`device added: ${name}`);
  return key;
}
function deviceOf(key: string): Device | null {
  const h = sha256(key);
  let found: Device | null = null;
  for (const d of devices) { const dh = Buffer.from(d.hash, "hex"); if (dh.length === h.length && timingSafeEqual(dh, h)) found = d; }
  return found;
}
function authed(req: Request, ip: string) {
  const given = req.headers.get("x-voice-key") ?? "";
  if (ip === LOOP) { const k = Buffer.from(given), p = Buffer.from(PSK); if (k.length === p.length && timingSafeEqual(k, p)) return true; }
  const d = given ? deviceOf(given) : null;
  if (!d) return false;
  d.last_seen = Date.now();
  if (Date.now() - devicesSaved > 60000) try { saveDevices(); } catch {}
  return true;
}
const NOT_PAIRED = "This device is not paired with this Mac (or was removed). Pair it again.";
// Pairing: a program on this machine asks for a one-time code (2 minutes, single use) and shows it as a QR code. The page or
// the handheld trades it for the access key, so the long-lived key itself is never put on screen.
const pairCodes = new Map<string, number>();
let pairMisses = 0;
const LAN_HOST = LAN || LOOP;
function newPairCode() {
  for (const [c, exp] of pairCodes) if (exp < Date.now()) pairCodes.delete(c);
  const code = Buffer.from(crypto.getRandomValues(new Uint8Array(24))).toString("base64url");
  pairCodes.set(code, Date.now() + 120000);
  return { code, expires_in: 120, url: `https://${LAN_HOST}:${PORT}/#pair=${code}`, cert_url: `http://${LAN_HOST}:${PORT + 1}/ca.crt` };
}
function redeemPairCode(code: string): boolean {
  const exp = pairCodes.get(code);
  if (!exp || exp < Date.now()) { if (++pairMisses >= 5) { pairCodes.clear(); pairMisses = 0; } return false; } // repeated wrong guesses void every code
  pairCodes.delete(code); pairMisses = 0;
  return true;
}
// A valid code only asks: the person on this machine answers Allow or Deny (the Mac helper shows the question), and only
// Allow releases the key, once, to the device that asked. A request lives two minutes from the moment it was made.
type PairRequest = { id: string; name: string; ip: string; created: number; state: "pending" | "allowed" | "denied"; wake: Set<() => void> };
const pairRequests = new Map<string, PairRequest>();
const PAIR_LIFE_MS = Math.max(200, num(process.env.HERDR_VOICE_PAIR_LIFE_MS, 120000)); // tests shorten it
const PAIR_WAIT_MS = num(process.env.HERDR_VOICE_PAIR_WAIT_MS, 25000); // longest one /api/pair/wait holds
// Test hook: ask for approval even when the request comes from this machine (normally it needs none).
const PAIR_ASK_LOCAL = process.env.HERDR_VOICE_PAIR_APPROVAL === "always";
const pairName = (v: unknown) => (typeof v === "string" ? v : "").replace(/[\u0000-\u001f\u007f-\u009f]/g, "").trim().slice(0, 40) || "A device";
function sweepPairRequests() {
  for (const [id, r] of pairRequests) if (r.created + PAIR_LIFE_MS < Date.now()) {
    pairRequests.delete(id);
    if (r.state === "pending") console.log(`pairing request expired: ${r.name} at ${r.ip}`);
    for (const w of r.wake) w();
  }
}
setInterval(sweepPairRequests, 2000).unref?.();
function newPairRequest(name: unknown, ip: string) {
  sweepPairRequests();
  const id = Buffer.from(crypto.getRandomValues(new Uint8Array(18))).toString("base64url");
  const r: PairRequest = { id, name: pairName(name), ip, created: Date.now(), state: "pending", wake: new Set() };
  pairRequests.set(id, r);
  console.log(`pairing request: ${r.name} at ${ip}`);
  return { request: id, expires_in: Math.round(PAIR_LIFE_MS / 1000) };
}
const pairGone = () => json({ error: "That pairing request has expired. Scan a new code." }, 403);
async function pairWait(id: string): Promise<Response> {
  sweepPairRequests();
  let r = pairRequests.get(id);
  if (!r) return pairGone();
  if (r.state === "pending" && PAIR_WAIT_MS > 0) {
    const mine = r;
    await new Promise<void>(res => { const t = setTimeout(res, PAIR_WAIT_MS); mine.wake.add(() => { clearTimeout(t); res(); }); });
    r = pairRequests.get(id);
    if (!r) return pairGone();
  }
  if (r.state === "allowed") { pairRequests.delete(id); return json({ key: addDevice(r.name, r.ip) }); } // handed out once, and only its hash is kept
  if (r.state === "denied") { pairRequests.delete(id); return json({ error: "The pairing was refused on the Mac." }, 403); }
  return json({ pending: true });
}
function pairAnswer(id: string, allow: boolean): boolean {
  sweepPairRequests();
  const r = pairRequests.get(id);
  if (!r || r.state !== "pending") return false;
  r.state = allow ? "allowed" : "denied";
  console.log(`pairing request ${allow ? "allowed" : "denied"}: ${r.name} at ${r.ip}`);
  for (const w of r.wake) w();
  return true;
}
const json = (o: unknown, code = 200) => new Response(JSON.stringify(o), { status: code, headers: { "content-type": "application/json", "cache-control": "no-store" } });
const MIME: Record<string, string> = { png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", gif: "image/gif", webp: "image/webp", heic: "image/heic", pdf: "application/pdf", txt: "text/plain; charset=utf-8" };

async function route(req: Request, server: any): Promise<Response> {
  const u = new URL(req.url);
  if (req.method === "GET" && u.pathname === "/")
    return new Response(Bun.file(`${ROOT}/index.html`), { headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
  if (!u.pathname.startsWith("/api/")) return new Response("not found", { status: 404 });
  if (req.method === "POST" && u.pathname === "/api/pair") {
    let code = "", name: unknown = ""; try { const b = await req.json(); code = String(b.code ?? ""); name = b.name; } catch {}
    if (!redeemPairCode(code)) return json({ error: "That code has expired or was already used. Show a new one." }, 403);
    const ip = ipOf(req, server);
    if (ip === LOOP && !PAIR_ASK_LOCAL) return json({ key: addDevice(pairName(name), ip) }); // the page opened on this machine needs no approval
    return json(newPairRequest(name, ip), 202);
  }
  if (req.method === "POST" && u.pathname === "/api/pair/wait") {
    let id = ""; try { id = String((await req.json()).request ?? ""); } catch {}
    return pairWait(id);
  }
  if (!authed(req, ipOf(req, server))) return json({ error: NOT_PAIRED }, 401);
  if (u.pathname.startsWith("/api/speech/")) { // the speech worker taking and returning jobs: this machine only
    if (ipOf(req, server) !== LOOP) return json({ error: "only from this machine" }, 403);
    if (req.method === "GET" && u.pathname === "/api/speech/next") return json({ job: await speech.next(Number(u.searchParams.get("wait") ?? 0)) });
    if (req.method === "POST" && u.pathname === "/api/speech/done") { let b: any = {}; try { b = await req.json(); } catch {} return json({ ok: speech.finish(String(b.id ?? ""), b) }); }
    return json({ error: "not found" }, 404);
  }
  if (req.method === "POST" && u.pathname === "/api/pair-code") {
    if (ipOf(req, server) !== LOOP) return json({ error: "only from this machine" }, 403);
    return MODE === "network" ? json(newPairCode()) : json({ error: "The network mode is off: the server only listens on this machine. Switch it on first." }, 409);
  }
  if (u.pathname === "/api/devices" || u.pathname === "/api/devices/remove") { // listing and cutting off devices: this machine only
    if (ipOf(req, server) !== LOOP) return json({ error: "only from this machine" }, 403);
    if (req.method === "GET" && u.pathname === "/api/devices") return json({ devices: devices.map(d => ({ id: d.id, name: d.name, created: d.created, last_seen: d.last_seen })) });
    if (req.method === "POST" && u.pathname === "/api/devices/remove") {
      let b: any = {}; try { b = await req.json(); } catch {}
      const i = devices.findIndex(d => d.id === String(b.id ?? ""));
      if (i < 0) return json({ error: "no such device" }, 404);
      const [d] = devices.splice(i, 1); saveDevices();
      console.log(`device removed: ${d.name}`);
      return json({ ok: true });
    }
  }
  if (u.pathname === "/api/pair-requests" || u.pathname === "/api/pair-requests/answer") { // the helper on this machine asking and answering
    if (ipOf(req, server) !== LOOP) return json({ error: "only from this machine" }, 403);
    if (req.method === "GET" && u.pathname === "/api/pair-requests") {
      sweepPairRequests();
      return json({ requests: [...pairRequests.values()].filter(r => r.state === "pending").map(r => ({ id: r.id, name: r.name, ip: r.ip, age_s: Math.floor((Date.now() - r.created) / 1000) })) });
    }
    if (req.method === "POST" && u.pathname === "/api/pair-requests/answer") {
      let b: any = {}; try { b = await req.json(); } catch {}
      return pairAnswer(String(b.request ?? ""), b.allow === true) ? json({ ok: true }) : json({ error: "no such pairing request" }, 404);
    }
  }
  const c = clientOf(req);
  const wantAudio = u.searchParams.get("audio") !== "0";
  c.wantAudio = wantAudio;
  if (req.method === "GET" && u.pathname === "/api/sessions") {
    let pin: Pin | null = null; try { pin = notePin((await hostOf(null).noteRead()).note); } catch {}
    return json({ sessions: await sessions(), device: c.id, pin: { device: pin?.device ?? null, mine: !!pin?.device && pin.device === c.id } });
  }
  if (req.method === "GET" && u.pathname === "/api/announcements") {
    const ann = u.searchParams.get("announce"); if (ann === "0" || ann === "1") c.announcements = ann === "1";
    // a muted device is shown its lines and reads none: they stay unheard, and are read when it opens the thread unmuted
    const mu = u.searchParams.get("muted"); if (mu === "0" || mu === "1") c.muted = mu === "1";
    return json(await stream(c, Number(u.searchParams.get("after") ?? -1), Number(u.searchParams.get("wait") ?? 0)));
  }
  if (req.method === "POST" && u.pathname === "/api/leave") { leave(c); return json({ left: true }); }
  if (req.method === "POST" && u.pathname === "/api/pin") {
    let on = true; try { on = (await req.json()).on !== false; } catch {}
    await setPin({ device: on ? c.id : null, at: Date.now() });
    return json({ pin: { device: on ? c.id : null, mine: on } });
  }
  // Speech to text by itself, so a client can show what was heard before the agent has answered; the client then sends the
  // words with /api/say?spoken=1. The sound is judged here (near silence), the words here and again in /api/say.
  if (req.method === "POST" && u.pathname === "/api/hear") {
    const ta = parseAddr(u.searchParams.get("t") ?? "") ?? (c.open ? parseAddr(c.open) : null);
    const yes = await hostOf(ta?.machine ?? null).yesPhrase().catch(() => null);
    let clip;
    try { clip = await toSpeechWav(new Uint8Array(await req.arrayBuffer()), `${STATE}/tmp`, FFMPEG); }
    catch { return json({ heard: "", error: "Could not read that recording." }); }
    if (GUARD_ON && isNearSilent(clip.samples)) return json({ heard: "", dropped: "nearSilent", error: droppedNotice("", "nearSilent", yes) });
    let text = "";
    try { text = String((await speech.run({ kind: "stt", wav: Buffer.from(clip.wav).toString("base64") }, 20000)).text ?? "").trim(); }
    catch { return json({ heard: "", error: STT_FAILED }); }
    if (!text) return json({ heard: "", error: "I didn't catch anything." });
    const v = judge(text, null, GUARD_ON, yes);
    return "drop" in v ? json({ heard: "", dropped: v.drop.reason, error: droppedNotice(v.drop.heard, v.drop.reason, yes) }) : json({ heard: v.send });
  }
  const a = parseAddr(u.searchParams.get("t") ?? "");
  if (!a || (a.machine && !(await liveMachines()).includes(a.machine))) return json({ error: "unknown session" }, 400);
  if (req.method === "GET" && u.pathname === "/api/history") return json(await history(c, a, Number(u.searchParams.get("limit") ?? 60)));
  if (req.method === "GET" && u.pathname === "/api/screen") {
    const st = await statusOf(a.full);
    return json({ status: st.state, screen: await screenOf(a), ...(st.state === "blocked" ? { blocked: true, ask: await askOf(st, false) } : {}) });
  }
  if (req.method === "GET" && u.pathname === "/api/file") {
    const seq = Number(u.searchParams.get("seq"));
    const h = hostOf(a.machine);
    const l = (await h.readRecord(a.tid, Math.max(0, seq - 1))).find(x => x.seq === seq);
    if (!l?.file) return json({ error: "no such file" }, 404);
    const ext = (l.file.split(".").pop() ?? "").toLowerCase();
    return new Response(await h.fetchFile(l.file), { headers: { "content-type": MIME[ext] ?? "application/octet-stream", "cache-control": "no-store", "x-content-type-options": "nosniff" } });
  }
  if (req.method === "POST" && u.pathname === "/api/say") {
    let body: any = {}; try { body = await req.json(); } catch {}
    return json(await whileSending(a.full, () => say(c, a, body, u.searchParams.get("spoken") === "1", wantAudio)));
  }
  if (req.method === "POST" && u.pathname === "/api/collect") return json(await collect(c, a, wantAudio));
  if (req.method === "POST" && u.pathname === "/api/answer") {
    let what: string | null = null; try { const b = await req.json(); if (typeof b.what === "string") what = b.what; } catch {}
    return json(await answer(c, a, u.searchParams.get("choice") ?? "", what, wantAudio));
  }
  if (req.method === "POST" && u.pathname === "/api/stop") {
    const r = await hostOf(a.machine).hear(hearStop(a.tid));
    return json({ stopped: r.status === "stopped", status: (await statusOf(a.full)).state, ...(r.status === "stopped" ? {} : { error: replyRefusal(r) }) });
  }
  if (req.method === "POST" && u.pathname === "/api/now") {
    const r = await hostOf(a.machine).hear(hearNow(a.tid));
    return json(r.status === "now" ? { sent: true } : { sent: false, error: replyRefusal(r) ?? `The machine answered ${r.status}.` });
  }
  return json({ error: "not found" }, 404);
}

const listen = (hostname: string) => Bun.serve({
  hostname, port: PORT, idleTimeout: 255, maxRequestBodySize: 12 * 1024 * 1024,
  tls: { cert: Bun.file(`${STATE}/tls/leaf.crt`), key: Bun.file(`${STATE}/tls/leaf.key`) },
  async fetch(req, server) {
    if (!allowed(ipOf(req, server))) return new Response("forbidden", { status: 403 });
    try { return await route(req, server); }
    catch (e: any) { return json({ error: e instanceof RPCError ? `herdr-core: ${e.message}` : String(e?.message ?? e).slice(0, 300) }, 500); }
  },
});
listen(LOOP);

// The network mode: the same server on the network address, plus a plain-HTTP side door serving ONLY the public CA
// certificate, for the one-time install on a phone or handheld.
if (LAN) {
  if (LAN !== LOOP) listen(LAN);
  Bun.serve({
    hostname: LAN, port: PORT + 1,
    fetch(req, server) {
      if (!allowed(ipOf(req, server))) return new Response("forbidden", { status: 403 });
      if (new URL(req.url).pathname !== "/ca.crt") return new Response("not found", { status: 404 });
      return new Response(Bun.file(`${STATE}/tls/ca.crt`), { headers: { "content-type": "application/x-x509-ca-cert" } });
    },
  });
}
void reconcilePin().catch(() => {});
console.log(LAN && LAN !== LOOP ? `herdr-voice ready: https://${LOOP}:${PORT}/ and https://${LAN}:${PORT}/  (CA cert: http://${LAN}:${PORT + 1}/ca.crt)`
                                : `herdr-voice ready: https://${LOOP}:${PORT}/${LAN ? `  (CA cert: http://${LAN}:${PORT + 1}/ca.crt)` : "  (this machine only)"}`);

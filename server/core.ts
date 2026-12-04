// herdr-core, reached the way the phone app reaches it: JSON-RPC over one `hc connect` channel, one message per line.
// Other machines are reached through this machine's herdr-core (`on: <machine>`, addresses like `machine/t7`).
// Host is everything the server does with one machine: the installed host commands, the records, `hear`, the shared note.
// The phone app's counterparts are ios/Core/Sources/HerdrVoiceCore/{Herdr,VoiceHost,VoiceMachine,Note}.swift.
import { readFileSync, readdirSync } from "node:fs";
import {
  type HearCall, type HearReply, type Json, type Note, type RecordLine,
  NOTE_NAME, isSafeTerminalId, noteFrom, parseHearReply, parseRecord, resolvePhrase,
} from "./rules.ts";

export class RPCError extends Error {
  constructor(public kind: string, message: string) { super(message); }
}

type Pending = { ok: (v: any) => void; fail: (e: Error) => void; timer: ReturnType<typeof setTimeout> };

/** One `hc connect` channel. Started on first use and again after it ends. */
export class Core {
  private proc: ReturnType<typeof Bun.spawn> | null = null;
  private nextId = 1;
  private pending = new Map<number, Pending>();
  private starting: Promise<void> | null = null;
  constructor(private argv: string[], private env: Record<string, string>) {}

  private start(): Promise<void> {
    if (this.proc) return Promise.resolve();
    if (this.starting) return this.starting;
    this.starting = (async () => {
      const p = Bun.spawn(this.argv, { stdin: "pipe", stdout: "pipe", stderr: "pipe", env: this.env });
      this.proc = p;
      void this.read(p);
      void new Response(p.stderr as ReadableStream).text().then(t => { if (t.trim()) console.log(`hc connect: ${t.trim().split("\n")[0].slice(0, 200)}`); });
      void p.exited.then(() => this.closed(p));
      await this.callNow("hello", { generation: 1 }, 15000);
    })().finally(() => { this.starting = null; });
    return this.starting;
  }
  private async read(p: ReturnType<typeof Bun.spawn>) {
    const dec = new TextDecoder();
    let buf = "";
    for await (const chunk of p.stdout as ReadableStream<Uint8Array>) {
      buf += dec.decode(chunk, { stream: true });
      let nl: number;
      while ((nl = buf.indexOf("\n")) >= 0) {
        const line = buf.slice(0, nl); buf = buf.slice(nl + 1);
        let m: any; try { m = JSON.parse(line); } catch { continue; }
        if (typeof m?.id !== "number") continue;
        const w = this.pending.get(m.id); if (!w) continue;
        this.pending.delete(m.id); clearTimeout(w.timer);
        if (m.error) w.fail(new RPCError(String(m.error?.data?.kind ?? "error"), String(m.error?.message ?? "herdr-core refused it")));
        else w.ok(m.result ?? null);
      }
    }
  }
  private closed(p: ReturnType<typeof Bun.spawn>) {
    if (this.proc !== p) return;
    this.proc = null;
    for (const [, w] of this.pending) { clearTimeout(w.timer); w.fail(new RPCError("closed", "the connection to herdr-core ended")); }
    this.pending.clear();
  }
  private callNow(method: string, params: Record<string, unknown>, timeoutMs: number): Promise<any> {
    const p = this.proc;
    if (!p) return Promise.reject(new RPCError("closed", "not connected to herdr-core"));
    const id = this.nextId++;
    return new Promise((ok, fail) => {
      const timer = setTimeout(() => { this.pending.delete(id); fail(new RPCError("timeout", `${method} took too long`)); }, timeoutMs);
      this.pending.set(id, { ok, fail, timer });
      try { (p.stdin as any).write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n"); (p.stdin as any).flush?.(); }
      catch (e: any) { this.pending.delete(id); clearTimeout(timer); fail(new RPCError("closed", String(e?.message ?? e))); }
    });
  }
  async call(method: string, params: Record<string, unknown> = {}, timeoutMs = 30000): Promise<any> {
    await this.start();
    return this.callNow(method, params, timeoutMs);
  }
  close() { try { this.proc?.kill(); } catch {} }

  // typed calls (Herdr.swift)
  async terminals(all = false): Promise<any[]> { return (await this.call("terminal.list", all ? { all: true } : {}))?.terminals ?? []; }
  terminal(address: string): Promise<any> { return this.call("terminal.get", { terminal: address }); }
  async screen(address: string, lines = 300): Promise<string> { return String((await this.call("terminal.read", { terminal: address, lines }))?.text ?? ""); }
  async put(address: string, name: string, data: Uint8Array): Promise<string> {
    return String((await this.call("terminal.put", { terminal: address, name, data: Buffer.from(data).toString("base64") }, 120000))?.path ?? "");
  }
  async machines(): Promise<{ name: string; state?: string }[]> { return (await this.call("machine.list"))?.machines ?? []; }
}

export type Exec = { code: number | null; stdout: Uint8Array; stderr: string; timedOut: boolean; text: string; ok: boolean };

/** The programs/ descriptions: which actions a program has. The keys themselves are pressed by `hear` on the host. */
export function loadPrograms(dir: string): Record<string, Record<string, string>> {
  const out: Record<string, Record<string, string>> = {};
  let names: string[] = []; try { names = readdirSync(dir); } catch {}
  for (const n of names) {
    if (n.startsWith(".") || n === "README.md" || !isSafeTerminalId(n)) continue;
    const kv: Record<string, string> = {};
    for (const raw of readFileSync(`${dir}/${n}`, "utf8").split(/\r?\n/)) {
      const t = raw.trim(); const eq = t.indexOf("=");
      if (t.startsWith("#") || eq < 0) continue;
      kv[t.slice(0, eq).trim()] = t.slice(eq + 1).trim();
    }
    out[n] = kv;
  }
  return out;
}

/** What is installed in a host's data folder, from this repository's host/ and programs/ (the phone app ships the same). */
export function installedFiles(repo: string): { path: string; data: string; mode: string }[] {
  const out = [
    { path: "say", data: readFileSync(`${repo}/host/say`, "utf8"), mode: "700" },
    { path: "hear", data: readFileSync(`${repo}/host/hear`, "utf8"), mode: "700" },
    { path: "hooks", data: readFileSync(`${repo}/host/hooks`, "utf8"), mode: "700" },
    { path: "instruction", data: readFileSync(`${repo}/host/instruction`, "utf8"), mode: "600" },
  ];
  for (const n of readdirSync(`${repo}/programs`).sort()) {
    if (n.startsWith(".") || n === "README.md" || !isSafeTerminalId(n)) continue;
    out.push({ path: `programs/${n}`, data: readFileSync(`${repo}/programs/${n}`, "utf8"), mode: "600" });
  }
  return out;
}

/** One machine: this one (`machine` null) or one herdr-core reaches (`on`). */
export class Host {
  private dir: string | null = null;
  private installedAt = 0;
  private yes: { at: number; phrase: string } | null = null;
  constructor(public core: Core, public machine: string | null, private files: () => { path: string; data: string; mode: string }[],
              private localDir: string | null) {}
  private on(): Record<string, string> { return this.machine ? { on: this.machine } : {}; }
  /** The address of one of this host's terminals as this machine's herdr-core names it. */
  address(tid: string) { return this.machine ? `${this.machine}/${tid}` : tid; }

  async exec(argv: string[], input: string | null = null, timeoutSecs = 60): Promise<Exec> {
    const p: Record<string, unknown> = { argv, timeout: timeoutSecs, ...this.on() };
    if (input !== null) p.input = Buffer.from(input, "utf8").toString("base64");
    const r = await this.core.call("machine.exec", p, (timeoutSecs + 15) * 1000);
    const stdout = new Uint8Array(Buffer.from(String(r?.stdout ?? ""), "base64"));
    const code = typeof r?.code === "number" ? r.code : null, timedOut = !!r?.timed_out;
    return { code, stdout, stderr: Buffer.from(String(r?.stderr ?? ""), "base64").toString("utf8"), timedOut,
             text: new TextDecoder().decode(stdout), ok: code === 0 && !timedOut };
  }
  async fileRead(path: string): Promise<string | null> {
    try { return String((await this.core.call("file.read", { path, ...this.on() }))?.text ?? ""); }
    catch (e) { if (e instanceof RPCError && e.kind === "not_found") return null; throw e; }
  }
  async fileWrite(path: string, data: string) {
    await this.core.call("file.write", { path, data: Buffer.from(data, "utf8").toString("base64"), ...this.on() }, 120000);
  }

  /** `~/.local/share/herdr-voice` on that machine, as the phone app uses it; on this machine $HERDR_VOICE_DIR when set. */
  async dataDir(): Promise<string> {
    if (this.dir) return this.dir;
    if (!this.machine && this.localDir) return (this.dir = this.localDir);
    const r = await this.exec(["sh", "-c", 'printf %s "$HOME/.local/share/herdr-voice"']);
    const p = r.text.trim();
    if (!r.ok || !p.startsWith("/")) throw new Error(`could not find the home folder${this.machine ? ` on ${this.machine}` : ""}`);
    return (this.dir = p);
  }

  /** Puts the host commands and program descriptions in place, as the phone app does (VoiceHost.install), at most every ten
   * minutes. `config` is left to the phone app, which owns those settings; the commands have defaults without it. */
  async ensureInstalled(force = false) {
    if (!force && Date.now() - this.installedAt < 600000) return;
    const dir = await this.dataDir();
    const files = this.files();
    const mk = await this.exec(["sh", "-c", 'mkdir -p -m 700 "$1" "$1/threads" "$1/programs" && chmod 700 "$1" "$1/threads" "$1/programs"', "sh", dir]);
    if (!mk.ok) throw new Error(`could not make ${dir}: ${mk.stderr.trim().slice(0, 200)}`);
    let changed = false;
    for (const f of files) {
      if ((await this.fileRead(`${dir}/${f.path}`)) === f.data) continue;
      await this.fileWrite(`${dir}/${f.path}`, f.data); changed = true;
    }
    const modes = files.flatMap(f => [f.mode, `${dir}/${f.path}`]);
    const ch = await this.exec(["sh", "-c", 'while [ $# -ge 2 ]; do chmod "$1" "$2" || exit 1; shift 2; done', "sh", ...modes]);
    if (!ch.ok) throw new Error(`could not set the modes in ${dir}`);
    if (changed) console.log(`placed the host commands on ${this.machine ?? "this machine"}`);
    this.installedAt = Date.now();
  }

  /** The phrase for yes this host's `hear` names in the standing instruction (its `config`), cleaned as the phone does. */
  async yesPhrase(): Promise<string> {
    if (this.yes && Date.now() - this.yes.at < 60000) return this.yes.phrase;
    let v: string | null = null;
    try {
      const t = await this.fileRead(`${await this.dataDir()}/config`);
      for (const l of (t ?? "").split("\n")) if (l.startsWith("YES=")) v = l.slice(4);
    } catch {}
    const phrase = resolvePhrase(v);
    this.yes = { at: Date.now(), phrase };
    return phrase;
  }

  /** The lines of a thread's record with seq above `after`. */
  async readRecord(tid: string, after = 0): Promise<RecordLine[]> {
    if (!isSafeTerminalId(tid)) throw new Error("bad terminal id");
    const r = await this.exec(["sh", "-c", `[ -f "$1" ] && awk -F '\\t' -v a="$2" '$1 + 0 > a + 0' "$1"; exit 0`,
                               "sh", `${await this.dataDir()}/threads/${tid}.tsv`, String(after)]);
    if (!r.ok) throw new Error(r.stderr.trim().slice(0, 200) || "could not read the record");
    return parseRecord(r.text);
  }
  /** The newest seq of every thread on this host, from the counters `say` keeps. One call for all threads. */
  async seqs(): Promise<Map<string, number>> {
    const r = await this.exec(["sh", "-c",
      'cd "$1" 2>/dev/null || exit 0; for f in *.seq; do [ -f "$f" ] && printf "%s\\t%s\\n" "${f%.seq}" "$(head -n 1 "$f")"; done; exit 0',
      "sh", `${await this.dataDir()}/threads`], null, 20);
    const out = new Map<string, number>();
    if (!r.ok) return out;
    for (const l of r.text.split("\n")) {
      const [t, s] = l.split("\t");
      if (t && isSafeTerminalId(t) && /^\d+$/.test(s ?? "")) out.set(t, Number(s));
    }
    return out;
  }
  /** Tells the host lines up to `seq` were heard (with KEEP=none it removes them). */
  async heardOnHost(tid: string, seq: number) {
    const r = await this.exec([`${await this.dataDir()}/say`, "--heard", String(Math.max(0, seq)), "--terminal", tid]);
    if (!r.ok) throw new Error(r.stderr.trim().slice(0, 200) || "say --heard failed");
  }
  /** A file an agent attached with `say --show`, only from this host's files folder. */
  async fetchFile(path: string): Promise<Uint8Array> {
    const dir = await this.dataDir();
    if (!path.startsWith(`${dir}/files/`) || path.includes("/../")) throw new Error("not a file of the record");
    const r = await this.exec(["sh", "-c", 'f=$1; s=$(wc -c < "$f") || exit 1; [ "$s" -le 10485760 ] || exit 1; cat "$f"', "sh", path], null, 120);
    if (!r.ok) throw new Error("could not read that file");
    return r.stdout;
  }

  /** Runs `hear` on the host (argv and standard input, no shell). Exit 2 and 3 are errors, except the line `hear --stop` prints
   * when the agent did not stop. */
  async hear(call: HearCall, timeoutSecs = 90): Promise<HearReply> {
    await this.ensureInstalled();
    const r = await this.exec([`${await this.dataDir()}/hear`, ...call.args], call.input, timeoutSecs);
    const reply = parseHearReply(r.text);
    if (r.ok && reply) return reply;
    if (r.code === 3 && reply?.status === "not-stopped") return reply;
    if (r.timedOut) throw new Error("the machine took too long to deliver it");
    const why = (r.stderr.split("\n")[0] ?? "").replace(/^hear: /, "").trim();
    throw new Error(why || `hear ended with status ${r.code ?? "none"}`);
  }

  // the shared note (Note.swift, NoteStore)
  async noteRead(): Promise<{ note: Note; version: number }> {
    const r = await this.core.call("doc.get", { name: NOTE_NAME, ...this.on() });
    return { note: noteFrom(r?.value === null ? undefined : (r?.value as Json)), version: Number(r?.version ?? 0) };
  }
  /** Applies `mutate` to the current note and writes it against its version, reading again on a conflict. */
  async noteUpdate(mutate: (n: Note) => void, attempts = 30): Promise<Note> {
    for (let attempt = 1; ; attempt++) {
      const { note, version } = await this.noteRead();
      const next: Note = JSON.parse(JSON.stringify(note));
      mutate(next);
      if (JSON.stringify(next) === JSON.stringify(note)) return note;
      try { await this.core.call("doc.set", { name: NOTE_NAME, value: next, version, ...this.on() }); return next; }
      catch (e) {
        if (!(e instanceof RPCError && e.kind === "conflict") || attempt >= attempts) throw e;
        await Bun.sleep(5 + Math.random() * (15 + 5 * Math.min(attempt, 12)));
      }
    }
  }
}

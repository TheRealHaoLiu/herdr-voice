// What the server tests share: a scratch folder under the build cache, the stub hc (tests/hc) first on PATH, the server
// started on the loopback address on a free port (never its default), a mock speech worker. Nothing here reaches the real
// herdr-core, the real data folder or the real state folder.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";

export const SERVER_DIR = `${import.meta.dir}/..`;
export const TESTS = import.meta.dir;
export const REPO = `${SERVER_DIR}/..`;
export const CACHE = `${homedir()}/Library/Caches/herdr-voice-monorepo-build/server`;
const SYS_PATH = "/usr/bin:/bin:/usr/sbin:/sbin";
// Bun's TLS check does not take the name constraint the server's certificate authority carries (it may vouch only for the
// addresses it names), so these tests do not check the chain; the handheld test does, with Python's OpenSSL.
export const TLS = { rejectUnauthorized: false };

/** A free loopback port with the next one free too (the certificate door), never the server's default. */
export function freePort(): number {
  for (;;) {
    const s = Bun.listen({ hostname: "127.0.0.1", port: 0, socket: { data() {} } });
    const p = s.port; s.stop(true);
    if (p < 20000 || p >= 65000 || p === 8443 || p === 8444) continue;
    try { const t = Bun.listen({ hostname: "127.0.0.1", port: p + 1, socket: { data() {} } }); t.stop(true); return p; } catch {}
  }
}

export type Run = {
  dir: string; state: string; fake: string; localData: string; port: number; base: string; ca: string; key: string;
  proc: ReturnType<typeof Bun.spawn>; log: () => string;
};

function guard(path: string) {
  if (!path.startsWith(CACHE + "/") || path.includes("..")) throw new Error(`refusing a path outside the cache: ${path}`);
}

/** A fresh scratch folder with a state folder made by bin/setup (a throwaway key and certificate). */
export async function makeRun(name: string): Promise<Omit<Run, "proc" | "log" | "port" | "base">> {
  const dir = `${CACHE}/run-${name}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
  guard(dir);
  const state = `${dir}/state`, fake = `${dir}/fake`, localData = `${fake}/hosts/local/data`;
  for (const d of [state, fake, `${dir}/home`, `${fake}/hosts/local/home`, `${fake}/hosts/box/home`]) mkdirSync(d, { recursive: true, mode: 0o700 });
  const p = Bun.spawn(["bash", `${SERVER_DIR}/bin/setup`], { env: { PATH: SYS_PATH, HOME: `${dir}/home`, HERDR_VOICE_STATE: state }, stdout: "pipe", stderr: "pipe" });
  if ((await p.exited) !== 0) throw new Error(`setup failed: ${await new Response(p.stderr).text()}`);
  writeFileSync(`${dir}/config.json`, JSON.stringify({}));
  return { dir, state, fake, localData, ca: readFileSync(`${state}/tls/ca.crt`, "utf8"), key: readFileSync(`${state}/psk`, "utf8").trim() };
}

/** Starts the server against the stub. `env` adds or overrides settings. */
export async function startServer(r: Omit<Run, "proc" | "log" | "port" | "base">, env: Record<string, string> = {}, config: any = {}): Promise<Run> {
  // the only hc on the server's PATH is the stub
  for (const d of SYS_PATH.split(":")) if (existsSync(`${d}/hc`)) throw new Error(`an hc in ${d} would be found`);
  writeFileSync(`${r.dir}/config.json`, JSON.stringify(config));
  const port = freePort();
  const ffmpeg = Bun.which("ffmpeg") ?? "ffmpeg";
  const proc = Bun.spawn([process.execPath, "server.ts"], {
    cwd: SERVER_DIR, stdout: "pipe", stderr: "pipe",
    env: {
      PATH: `${TESTS}:${SYS_PATH}`, HOME: `${r.dir}/home`, LANG: "en_US.UTF-8",
      HC_FAKE_DIR: r.fake, HERDR_VOICE_STATE: r.state, HERDR_VOICE_CONFIG: `${r.dir}/config.json`, HERDR_VOICE_DIR: r.localData,
      HERDR_VOICE_PORT: String(port), HERDR_VOICE_MODE: "local", HERDR_VOICE_PAUSE: "0", HERDR_VOICE_FFMPEG: ffmpeg,
      HERDR_VOICE_COLLECT_WAIT_MS: "6000", HERDR_VOICE_GRACE_MS: "1500", HERDR_VOICE_POLL_MS: "100", HERDR_VOICE_WATCH_MS: "150",
      ...env,
    },
  });
  let out = "";
  const dec = new TextDecoder();
  const pump = async (s: ReadableStream<Uint8Array>) => { for await (const c of s) out += dec.decode(c); };
  void pump(proc.stdout as ReadableStream<Uint8Array>); void pump(proc.stderr as ReadableStream<Uint8Array>);
  for (let i = 0; i < 100 && !out.includes("herdr-voice ready"); i++) await Bun.sleep(50);
  if (!out.includes("herdr-voice ready")) { proc.kill(); throw new Error(`server did not start: ${out}`); }
  return { ...r, port, base: `https://127.0.0.1:${port}`, proc, log: () => out };
}

export function api(run: Run, client = "page-test1", name = "") {
  return async (path: string, opts: { method?: string; body?: any; raw?: Uint8Array; key?: string; type?: string } = {}) => {
    const headers: Record<string, string> = { "x-voice-key": opts.key ?? run.key, "x-voice-client": client };
    if (name) headers["x-voice-name"] = name;
    let body: any;
    if (opts.raw) { body = opts.raw; headers["content-type"] = opts.type ?? "audio/wav"; }
    else if (opts.body !== undefined) { body = JSON.stringify(opts.body); headers["content-type"] = "application/json"; }
    const res = await fetch(run.base + path, { method: opts.method ?? (body ? "POST" : "GET"), headers, body, tls: TLS } as any);
    const text = await res.text();
    let j: any; try { j = JSON.parse(text); } catch { j = text; }
    return { status: res.status, j };
  };
}

/** The stub's admin commands. */
export async function stub(run: { fake: string }, ...args: string[]): Promise<string> {
  const p = Bun.spawn([`${TESTS}/hc`, "__stub", ...args], { env: { PATH: SYS_PATH, HC_FAKE_DIR: run.fake }, stdout: "pipe", stderr: "pipe" });
  const out = await new Response(p.stdout).text();
  if ((await p.exited) !== 0) throw new Error(`stub ${args[0]} failed: ${await new Response(p.stderr).text()}`);
  return out;
}
export const status = (state: string, extra: Record<string, unknown> = {}) => JSON.stringify({ status: { state, app: "claude-code", ...extra } });
export async function setTerminal(run: { fake: string }, key: string, fields: Record<string, unknown>) { await stub(run, "terminal", key, JSON.stringify(fields)); }
export async function terminal(run: { fake: string }, key: string): Promise<any> { return JSON.parse(await stub(run, "show", key)); }
export async function note(run: { fake: string }, machine: string): Promise<any> { const d = JSON.parse(await stub(run, "doc", machine)); return d?.value ?? null; }

/** Every call the stub saw. */
export function calls(run: { fake: string }): any[] {
  try { return readFileSync(`${run.fake}/calls.jsonl`, "utf8").split("\n").filter(Boolean).map(l => JSON.parse(l)); } catch { return []; }
}

/** The data folder of the host commands on a stub machine. */
export const dataDir = (run: { fake: string; localData: string }, machine: string) =>
  machine === "local" ? run.localData : `${run.fake}/hosts/${machine}/home/.local/share/herdr-voice`;

/** An agent speaking, the way the standing instruction tells it to: the host's installed `say`, with its terminal id. */
export async function agentSay(run: { fake: string; localData: string }, machine: string, tid: string, ...args: string[]) {
  const dir = dataDir(run, machine);
  guard(dir);
  const p = Bun.spawn(["sh", `${dir}/say`, ...args], { env: { PATH: SYS_PATH, HOME: `${run.fake}/hosts/${machine}/home`, HC_TERMINAL_ID: tid }, stdout: "pipe", stderr: "pipe" });
  if ((await p.exited) !== 0) throw new Error(`say failed: ${await new Response(p.stderr).text()}`);
}
export function record(run: { fake: string; localData: string }, machine: string, tid: string): string[][] {
  try { return readFileSync(`${dataDir(run, machine)}/threads/${tid}.tsv`, "utf8").split("\n").filter(Boolean).map(l => l.split("\t")); } catch { return []; }
}

// ---- the mock speech worker --------------------------------------------------------------------
/** A 16 kHz mono 16-bit WAV of `n` samples: a tone, or silence. The mock worker knows a clip by its length. */
export function wav(n: number, loud = true): Uint8Array {
  const out = new Uint8Array(44 + n * 2), dv = new DataView(out.buffer);
  const w = (o: number, s: string) => { for (let k = 0; k < 4; k++) out[o + k] = s.charCodeAt(k); };
  w(0, "RIFF"); dv.setUint32(4, 36 + n * 2, true); w(8, "WAVE"); w(12, "fmt "); dv.setUint32(16, 16, true); dv.setUint16(20, 1, true);
  dv.setUint16(22, 1, true); dv.setUint32(24, 16000, true); dv.setUint32(28, 32000, true); dv.setUint16(32, 2, true); dv.setUint16(34, 16, true);
  w(36, "data"); dv.setUint32(40, n * 2, true);
  for (let i = 0; i < n; i++) dv.setInt16(44 + i * 2, loud ? Math.round(3000 * Math.sin(i * 2 * Math.PI * 220 / 16000)) : 0, true);
  return out;
}
export class MockWorker {
  transcripts = new Map<number, string>(); // samples -> text
  jobs: any[] = [];
  private running = true;
  constructor(private run: Run) { void this.loop(); }
  private async loop() {
    while (this.running) {
      try {
        const r = await fetch(`${this.run.base}/api/speech/next?wait=1`, { headers: { "x-voice-key": this.run.key }, tls: TLS } as any);
        const { job } = await r.json() as any;
        if (!job) continue;
        this.jobs.push(job);
        let result: any;
        if (job.kind === "stt") {
          const b = Buffer.from(job.wav, "base64");
          const n = (b.length - 44) / 2;
          const rate = b.readUInt32LE(24), ch = b.readUInt16LE(22);
          result = this.transcripts.has(n) ? { text: this.transcripts.get(n) } : { text: `clip of ${n} samples at ${rate} Hz, ${ch} channel` };
        } else result = { audio: Buffer.from(wav(1600)).toString("base64") };
        await fetch(`${this.run.base}/api/speech/done`, { method: "POST", headers: { "x-voice-key": this.run.key, "content-type": "application/json" },
          body: JSON.stringify({ id: job.id, ...result }), tls: TLS } as any);
      } catch { await Bun.sleep(100); }
    }
  }
  stop() { this.running = false; }
}

export async function until<T>(f: () => Promise<T> | T, ok: (v: T) => boolean, ms = 5000): Promise<T> {
  const end = Date.now() + ms;
  let v = await f();
  while (!ok(v) && Date.now() < end) { await Bun.sleep(50); v = await f(); }
  return v;
}

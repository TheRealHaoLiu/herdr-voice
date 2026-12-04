// The handheld client's own server calls (clients/handheld/hvc/api.py, through tests/against_server.py) against this
// server in the network mode on the loopback address: pairing with a one-time code, the certificate door, Python's
// check of the certificate chain, and the routes the handheld uses, unchanged. Also: no speech worker means speech fails
// at once.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdirSync } from "node:fs";
import { MockWorker, type Run, TLS, agentSay, api, makeRun, setTerminal, startServer, status, stub, terminal, wav, REPO } from "./lib.ts";

let run: Run, py: ReturnType<typeof Bun.spawn>, worker: MockWorker | null = null;
let lines: string[] = [], buf = "";
async function ask(req: any): Promise<any> {
  (py.stdin as any).write(JSON.stringify(req) + "\n"); (py.stdin as any).flush();
  const end = Date.now() + 30000;
  while (!lines.length && Date.now() < end) await Bun.sleep(20);
  if (!lines.length) throw new Error("the handheld driver did not answer");
  return JSON.parse(lines.shift()!);
}
const call = (fn: string, ...args: any[]) => ask({ op: "call", fn, args });

beforeAll(async () => {
  const r = await makeRun("handheld");
  await setTerminal(r, "local/t7", { name: "build", cwd: "/w/build", turn: 1, ...JSON.parse(status("idle")) });
  run = await startServer(r, { HERDR_VOICE_MODE: "network", HERDR_VOICE_BIND: "127.0.0.1", HERDR_VOICE_PAIR_APPROVAL: "always" });
  const exe = (await new Response(Bun.spawn(["python3", "-c", "import sys; print(sys.executable)"], { stdout: "pipe" }).stdout).text()).trim();
  const cfg = `${run.dir}/handheld-config`; mkdirSync(cfg, { recursive: true });
  py = Bun.spawn([exe, `${REPO}/clients/handheld/tests/against_server.py`], {
    stdin: "pipe", stdout: "pipe", stderr: "inherit",
    env: { PATH: "/usr/bin:/bin", HOME: `${run.dir}/home`, XDG_CONFIG_HOME: cfg, PYTHONDONTWRITEBYTECODE: "1" },
  });
  void (async () => { const d = new TextDecoder(); for await (const c of py.stdout as ReadableStream<Uint8Array>) { buf += d.decode(c); let i; while ((i = buf.indexOf("\n")) >= 0) { lines.push(buf.slice(0, i)); buf = buf.slice(i + 1); } } })();
});
afterAll(() => { worker?.stop(); py?.kill(); run?.proc.kill(); });

describe("pairing", () => {
  test("a pairing code is only handed out on this machine, with the key", async () => {
    expect((await api(run)("/api/pair-code", { method: "POST", key: "wrong" })).status).toBe(401);
  });
  test("the handheld pairs with a one-time code: certificate door, then the key over a checked chain", async () => {
    const { j } = await api(run)("/api/pair-code", { method: "POST" });
    expect(j.url).toMatch(new RegExp(`^https://127\\.0\\.0\\.1:${run.port}/#pair=`));
    expect(j.cert_url).toBe(`http://127.0.0.1:${run.port + 1}/ca.crt`);
    const ca = await (await fetch(j.cert_url)).text();
    expect(ca).toBe(run.ca);
    // the server is told to ask even for this machine: the handheld waits until the Mac answers Allow
    const paired = ask({ op: "pair", url: j.url, client: "handheld-2" });
    let req: any;
    for (let i = 0; i < 100 && !req; i++) { req = (await api(run)("/api/pair-requests")).j.requests?.[0]; if (!req) await Bun.sleep(50); }
    expect(req.name).toBe("Handheld");
    expect((await api(run)("/api/pair-requests/answer", { method: "POST", body: { request: req.id, allow: true } })).status).toBe(200);
    expect(await paired).toEqual({ server: `https://127.0.0.1:${run.port}` });
    // the code worked once
    const again = await fetch(`${run.base}/api/pair`, { method: "POST", body: JSON.stringify({ code: j.url.split("#pair=")[1] }), headers: { "content-type": "application/json" }, tls: TLS } as any);
    expect(again.status).toBe(403);
  });
});

describe("the routes the handheld uses", () => {
  test("no speech worker: a clip fails at once with words for the screen", async () => {
    const t0 = Date.now();
    const r = await call("hear", { b64: Buffer.from(wav(16000)).toString("base64") });
    expect(r.result.heard).toBe("");
    expect(r.result.error).toContain("worker on the server's machine, and none is running");
    expect(Date.now() - t0).toBeLessThan(3000);
  });
  test("sessions and history", async () => {
    expect((await call("sessions")).result.map((s: any) => s.address)).toEqual(["t7"]);
    expect((await call("history", "t7")).result).toEqual([]);
  });
  test("a spoken turn: hear, say, the reply on the stream, collect until idle", async () => {
    worker = new MockWorker(run);
    worker.transcripts.set(16000, "check the build");
    const last = (await call("announcements", -1, 0)).result.last;
    const h = (await call("hear", { b64: Buffer.from(wav(16000)).toString("base64") })).result;
    expect(h).toEqual({ heard: "check the build" });
    const s = (await call("say", "t7", h.heard, true)).result;
    expect(s).toMatchObject({ heard: "check the build", status: "working" });
    expect((await terminal(run, "local/t7")).inbox.at(-1).startsWith("[voice] check the build  (Standing instruction")).toBe(true);
    const c = call("collect", "t7");
    await Bun.sleep(200);
    await setTerminal(run, "local/t7", JSON.parse(status("working")));
    await agentSay(run, "local", "t7", "The build is green.");
    await setTerminal(run, "local/t7", { turn: 2, ...JSON.parse(status("idle")) });
    expect((await c).result.status).toBe("idle");
    const a = (await call("announcements", last, 3)).result;
    expect(a.items.map((x: any) => [x.kind, x.text, x.play, !!x.audio])).toEqual([["progress", "The build is green.", true, true]]);
    expect(a.last).toBe(a.items[0].id);
    expect((await call("history", "t7")).result.map((x: any) => [x.who, x.text])).toEqual([["me", "check the build"], ["agent", "The build is green."]]);
  });
  test("a permission request: collect shows it, an Allow names it, a changed one presses nothing", async () => {
    await setTerminal(run, "local/t7", JSON.parse(status("blocked", { kind: "permission", msg: "approve Bash: make clean" })));
    const ask1 = (await call("collect", "t7")).result.ask;
    expect(ask1).toMatchObject({ what: "approve Bash: make clean", can: true });
    await setTerminal(run, "local/t7", JSON.parse(status("blocked", { kind: "permission", msg: "approve Bash: make distclean" })));
    const r = (await call("answer", "t7", "allow", ask1.what)).result;
    expect(r).toMatchObject({ answered: false, changed: true });
    expect(r.ask.what).toBe("approve Bash: make distclean");
    expect((await terminal(run, "local/t7")).keys ?? []).toEqual([]);
    await setTerminal(run, "local/t7", { after_keys: { state: "working", app: "claude-code" } });
    expect((await call("answer", "t7", "allow", r.ask.what)).result).toMatchObject({ answered: true });
    expect((await terminal(run, "local/t7")).keys).toEqual([["1"]]);
  });
  test("a message while it works is steered; send now; stop", async () => {
    expect((await call("say", "t7", "also the docs", false)).result).toMatchObject({ steered: true, status: "working" });
    expect((await call("now", "t7")).result).toEqual({ sent: true });
    expect((await call("stop", "t7")).result).toMatchObject({ stopped: true });
  });
  test("a wrong address is an error with words", async () => {
    expect((await call("history", "nowhere/t1")).error).toBe("unknown session");
  });
});

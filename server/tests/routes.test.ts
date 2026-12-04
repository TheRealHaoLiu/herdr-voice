// The routes the web page and the handheld use, each going through the real host/hear and host/say in a scratch folder,
// with the stub hc standing in for herdr-core. One server for the file; the tests run in order and build on each other.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import {
  MockWorker, type Run, agentSay, api, calls, dataDir, makeRun, note, record, setTerminal, startServer, status, stub, terminal, until, wav, REPO, TLS,
} from "./lib.ts";

let run: Run, worker: MockWorker;
let page: ReturnType<typeof api>, hand: ReturnType<typeof api>;
const pageLast = { v: -1 }, handLast = { v: -1 };
async function drain(client: ReturnType<typeof api>, last: { v: number }, wait = 0) {
  const r = (await client(`/api/announcements?after=${last.v}&wait=${wait}`)).j;
  if (last.v < 0) { last.v = r.last; return []; }
  last.v = r.last;
  return r.items as any[];
}
/** Waits for the device's stream to bring items, up to a few seconds. */
async function items(client: ReturnType<typeof api>, last: { v: number }, want = 1, ms = 4000) {
  const got: any[] = [];
  const end = Date.now() + ms;
  while (got.length < want && Date.now() < end) got.push(...(await drain(client, last, 1)));
  return got;
}
const sends = (key: string) => terminal(run, key).then(t => (t?.inbox ?? []) as string[]);
const keysOf = (key: string) => terminal(run, key).then(t => (t?.keys ?? []) as string[][]);

beforeAll(async () => {
  const r = await makeRun("routes");
  await stub(r, "connected", JSON.stringify(["box"]));
  await setTerminal(r, "local/t7", { name: "build", cwd: "/w/build", turn: 3, ...JSON.parse(status("idle")) });
  await setTerminal(r, "local/t8", { cwd: "/w/other", turn: 0, ...JSON.parse(status("working", { app: "codex" })) });
  await setTerminal(r, "local/t9", { cwd: "/w/plain", state: "live" }); // no status: not an agent
  await setTerminal(r, "box/t3", { name: "deploy", cwd: "/srv/deploy", turn: 1, ...JSON.parse(status("idle")) });
  run = await startServer(r);
  worker = new MockWorker(run);
  page = api(run, "page-test1");
  hand = api(run, "handheld-1", "Handheld");
  await drain(page, pageLast); await drain(hand, handLast);
});
afterAll(() => { worker?.stop(); run?.proc.kill(); if (process.env.SHOW_LOG) console.log("SERVER LOG:\n" + run?.log()); });

describe("access", () => {
  test("a wrong key is refused, and an unknown session or machine", async () => {
    expect((await page("/api/sessions", { key: "x".repeat(43) })).status).toBe(401);
    expect((await page("/api/history?t=t1;rm")).status).toBe(400);
    expect((await page("/api/history?t=nowhere/t3")).status).toBe(400);
  });
  test("the speech routes need the key too", async () => {
    expect((await page("/api/speech/next?wait=0", { key: "nope" })).status).toBe(401);
  });
});

describe("sessions", () => {
  test("lists agents on this machine and on connected machines, not plain terminals", async () => {
    const { j } = await page("/api/sessions");
    const by = Object.fromEntries(j.sessions.map((s: any) => [s.address, s]));
    expect(Object.keys(by).sort()).toEqual(["box/t3", "t7", "t8"]);
    expect(by["t7"]).toMatchObject({ machine: "This machine", name: "build", status: "idle", folder: "build", can_now: true });
    expect(by["box/t3"]).toMatchObject({ machine: "box", name: "deploy" });
    expect(by["t8"].can_now).toBe(false);
    expect(by["t7"].parent).toBe(null); // started by nobody
    expect(j.device).toBe("page-test1");
  });
  test("each session names the nearest listed session above it as its parent, in the same address form", async () => {
    const idle = JSON.parse(status("idle"));
    const set = (key: string, f: Record<string, unknown>) => setTerminal(run, key, { cwd: "/w/tree", turn: 0, ...f });
    await set("local/t20", { name: "lead", ...idle });
    await set("local/t21", { name: "child", parent: "t20", ...idle });                 // a child of a listed session
    await set("local/t22", { parent: "t20" });                                         // a plain terminal: not listed
    await set("local/t23", { name: "grandchild", parent: "t22", ...idle });            // its listed grandparent instead
    await set("local/t24", { name: "orphan", parent: "t99", ...idle });                // a parent herdr-core does not list
    await set("local/t26", { name: "loop-a", parent: "t27", ...idle });                // a loop between two listed sessions
    await set("local/t27", { name: "loop-b", parent: "t26", ...idle });
    await set("local/t28", { name: "self", parent: "t28", ...idle });                  // its own parent
    await set("local/t29", { name: "cross", parent: "box/t3", ...idle });              // named on another machine
    await set("local/t25", { name: "under-loop", parent: "t26", ...idle });            // under a loop member: kept
    await set("local/t40", { parent: "t41" });                                         // a loop among unlisted terminals
    await set("local/t41", { parent: "t40" });
    await set("local/t42", { name: "above-a-loop", parent: "t40", ...idle });
    await set("box/t31", { name: "gone", parent: "t3", ...idle, state: "exited" });     // not live: passed over
    await set("box/t30", { name: "remote-child", parent: "t31", ...idle });
    const { j } = await page("/api/sessions");
    const parent = Object.fromEntries(j.sessions.map((s: any) => [s.address, s.parent]));
    expect(parent).toMatchObject({ t20: null, t21: "t20", t23: "t20", t24: null, t26: null, t27: null, t28: null, t29: null, t25: "t26",
                                   t42: null, "box/t30": "box/t3", "box/t3": null });
    expect("t22" in parent || "box/t31" in parent).toBe(false);
    for (const k of ["t20", "t21", "t23", "t24", "t25", "t26", "t27", "t28", "t29", "t42"]) await setTerminal(run, `local/${k}`, { state: "exited" });
    await setTerminal(run, "box/t30", { state: "exited" });
  });
});

describe("typed messages go through hear", () => {
  test("the host commands are installed the way the phone app installs them", async () => {
    await page("/api/history?t=t7");
    for (const f of ["say", "hear", "hooks", "instruction", "programs/claude-code", "programs/codex", "programs/opencode"])
      expect(readFileSync(`${run.localData}/${f}`, "utf8")).toBe(readFileSync(`${REPO}/${f.startsWith("programs/") ? f : "host/" + f}`, "utf8"));
    expect(existsSync(`${run.localData}/config`)).toBe(false); // the phone app owns config
  });
  test("a typed message carries the tag, the words and, the first time, the standing instruction", async () => {
    const { j } = await page("/api/say?t=t7", { body: { text: "run the tests" } });
    expect(j).toMatchObject({ heard: "run the tests", status: "working" });
    const sent = await sends("local/t7");
    expect(sent.length).toBe(1);
    expect(sent[0].startsWith("[voice; typed] run the tests  (Standing instruction, given once:")).toBe(true);
    expect(sent[0]).toContain(`${run.localData}/say "<spoken words>"`);
    const rec = record(run, "local", "t7");
    expect(rec.at(-1)!.slice(2)).toEqual(["me", "page-test1", "-", "run the tests"]);
    expect((await note(run, "local")).threads.t7.from).toBe("page-test1");
  });
  test("a collect waits for the turn, and the agent's words arrive from the record on the device's stream", async () => {
    const c = page("/api/collect?t=t7", { method: "POST" });
    await Bun.sleep(300);
    await setTerminal(run, "local/t7", JSON.parse(status("working")));
    await agentSay(run, "local", "t7", "All forty tests pass.");
    await setTerminal(run, "local/t7", { turn: 4, ...JSON.parse(status("idle")), screen: "> [voice; typed] run the tests\n\nRan 40 tests\nOK\n" });
    const { j } = await c;
    expect(j).toMatchObject({ status: "idle", spoken: "" });
    expect(j.screen).toBe("Ran 40 tests\nOK");
    const got = await items(page, pageLast);
    expect(got.length).toBe(1);
    expect(got[0]).toMatchObject({ kind: "progress", address: "t7", text: "All forty tests pass.", who: "agent", play: true, say: "All forty tests pass." });
    expect(typeof got[0].audio).toBe("string"); // voiced by the speech worker
    const job = worker.jobs.filter(x => x.kind === "tts").at(-1); // the worker reads in its own voice: the job names none
    expect(job.text).toBe("All forty tests pass."); expect("voice" in job).toBe(false);
    const seq = Number(record(run, "local", "t7").at(-1)![0]);
    expect((await until(() => note(run, "local"), n => n?.threads?.t7?.heard === seq)).threads.t7.heard).toBe(seq);
  });
  test("a second message has no instruction; a message to a working agent waits (steered)", async () => {
    await page("/api/say?t=t7", { body: { text: "and the linter" } });
    expect((await sends("local/t7")).at(-1)).toBe("[voice; typed] and the linter");
    await setTerminal(run, "local/t7", JSON.parse(status("working")));
    const { j } = await page("/api/say?t=t7", { body: { text: "also the docs" } });
    expect(j).toMatchObject({ heard: "also the docs", steered: true, status: "working" });
    expect((await sends("local/t7")).at(-1)).toBe("[voice; typed] also the docs");
  });
  test("send now presses the program's key; a program without one is refused", async () => {
    expect((await page("/api/now?t=t7", { method: "POST" })).j).toEqual({ sent: true });
    expect((await keysOf("local/t7")).at(-1)).toEqual(["ctrl+enter"]);
    const r = (await page("/api/now?t=t8", { method: "POST" })).j;
    expect(r.sent).toBe(false); expect(r.error).toContain("no known key");
  });
  test("stop is hear --stop", async () => {
    const r = (await page("/api/stop?t=t7", { method: "POST" })).j;
    expect(r).toMatchObject({ stopped: true, status: "idle" });
    expect((await page("/api/stop?t=t7", { method: "POST" })).j).toMatchObject({ stopped: false });
  });
  test("a typed /command is entered as a command, with no tag and nothing spoken", async () => {
    const before = (await sends("local/t7")).length;
    const { j } = await page("/api/say?t=t7", { body: { text: "/compact keep the tests" } });
    expect(j).toMatchObject({ command: true });
    expect((await sends("local/t7")).length).toBe(before);
    const k = await keysOf("local/t7");
    expect(k.at(-2)!.join("")).toBe("/compactspacekeepspacethespacetests");
    expect(k.at(-1)).toEqual(["enter"]);
    // the next message carries the instruction again
    await page("/api/say?t=t7", { body: { text: "go on" } });
    expect((await sends("local/t7")).at(-1)!.startsWith("[voice; typed] go on  (Standing instruction")).toBe(true);
  });
});

describe("spoken messages and the rules that need the sound", () => {
  test("a clip is transcribed by the worker and the words come back as heard, untidied", async () => {
    worker.transcripts.set(16000, "um run the the tests");
    const h = (await page("/api/hear", { raw: wav(16000) })).j;
    expect(h).toEqual({ heard: "um run the the tests" });
    const { j } = await page("/api/say?t=t7&spoken=1", { body: { text: h.heard } });
    expect(j.status).toBe("working");
    expect((await sends("local/t7")).at(-1)).toBe("[voice] run the tests"); // hear tidies spoken words
    expect(record(run, "local", "t7").at(-1)!.slice(2)).toEqual(["me", "page-test1", "-", "run the tests"]);
  });
  test("a near-silent clip is not transcribed and not sent", async () => {
    const before = worker.jobs.filter(x => x.kind === "stt").length;
    const h = (await page("/api/hear", { raw: wav(16000, false) })).j;
    expect(h.heard).toBe(""); expect(h.dropped).toBe("nearSilent");
    expect(h.error).toBe("I heard nothing clear. Not sent. The word for yes is “Oscar Kilo”.");
    expect(worker.jobs.filter(x => x.kind === "stt").length).toBe(before);
  });
  test("a phantom phrase is not sent, with or without sounds that are never words", async () => {
    worker.transcripts.set(17600, "Uh, thank you.");
    const h = (await page("/api/hear", { raw: wav(17600) })).j;
    expect(h).toMatchObject({ heard: "", dropped: "phantom" });
    expect(h.error).toContain("“thank you”");
    const before = (await sends("local/t7")).length;
    const s = (await page("/api/say?t=t7&spoken=1", { body: { text: "yeah" } })).j;
    expect(s).toMatchObject({ dropped: "phantom" });
    expect((await sends("local/t7")).length).toBe(before);
  });
  test("the phrase for yes is recognised by sound and sent as written", async () => {
    await setTerminal(run, "local/t7", JSON.parse(status("idle")));
    worker.transcripts.set(19200, "oscar keelow");
    const h = (await page("/api/hear", { raw: wav(19200) })).j;
    expect(h).toEqual({ heard: "Oscar Kilo" });
    await page("/api/say?t=t7&spoken=1", { body: { text: "oscar keelow" } });
    expect((await sends("local/t7")).at(-1)).toBe("[voice] Oscar Kilo");
  });
  test("a typed yes-like word is a real yes and is sent", async () => {
    await page("/api/say?t=t7", { body: { text: "yeah" } });
    expect((await sends("local/t7")).at(-1)).toBe("[voice; typed] yeah");
  });
  test("the phrase that stops: the turn is stopped and no text is sent", async () => {
    await setTerminal(run, "local/t7", JSON.parse(status("working")));
    const before = (await sends("local/t7")).length;
    const { j } = await page("/api/say?t=t7&spoken=1", { body: { text: "um, Sierra Tangle." } });
    expect(j).toMatchObject({ stopAgent: true, stopped: true, status: "idle", note: "Stopped." });
    expect((await sends("local/t7")).length).toBe(before);
    expect(calls(run).some(x => x.via === "cli" && x.sub === "interrupt")).toBe(true);
    // inside a longer message the words are ordinary
    await page("/api/say?t=t7&spoken=1", { body: { text: "please Sierra Tango the build" } });
    expect((await sends("local/t7")).at(-1)).toBe("[voice] please Sierra Tango the build");
  });
  test("a clip that is not 16 kHz mono WAV goes through ffmpeg first", async () => {
    if (!Bun.which("ffmpeg")) return; // reported in the README: ffmpeg is needed for the web page's recordings
    const src = `${run.dir}/clip.m4a`;
    const p = Bun.spawn(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=300:duration=1", "-ar", "44100", "-ac", "2", "-c:a", "aac", src], { stdout: "ignore", stderr: "pipe" });
    expect(await p.exited).toBe(0);
    worker.transcripts.set(16000, "from an m4a");
    const n0 = worker.jobs.length;
    const h = (await page("/api/hear", { raw: new Uint8Array(readFileSync(src)), type: "audio/mp4" })).j;
    const job = worker.jobs.slice(n0).find(x => x.kind === "stt");
    const b = Buffer.from(job.wav, "base64");
    expect([b.readUInt32LE(24), b.readUInt16LE(22)]).toEqual([16000, 1]);
    expect(typeof h.heard).toBe("string");
  });
});

describe("permission requests", () => {
  const ask1 = "approve Bash: rm -rf build", ask2 = "approve Bash: rm -rf /";
  test("a collect on a blocked agent returns the request in full, and whether it can be answered", async () => {
    await setTerminal(run, "local/t7", JSON.parse(status("blocked", { kind: "permission", msg: ask1 })));
    const { j } = await page("/api/collect?t=t7", { method: "POST" });
    expect(j.status).toBe("blocked");
    expect(j.ask).toMatchObject({ what: ask1, shown: "Bash: rm -rf build", can: true, text: "It is asking for permission: Bash: rm -rf build" });
    const s = (await page("/api/screen?t=t7")).j;
    expect(s.ask.what).toBe(ask1);
  });
  test("Allow with a request that has changed presses nothing and returns the new one", async () => {
    const k0 = (await keysOf("local/t7")).length;
    await setTerminal(run, "local/t7", JSON.parse(status("blocked", { kind: "permission", msg: ask2 })));
    const { j } = await page("/api/answer?t=t7&choice=allow", { body: { what: ask1 } });
    expect(j).toMatchObject({ answered: false, changed: true });
    expect(j.ask.what).toBe(ask2);
    expect((await keysOf("local/t7")).length).toBe(k0);
  });
  test("Allow of the request on screen presses the program's allow key; a collect then follows the turn", async () => {
    await setTerminal(run, "local/t7", { after_keys: { state: "working", app: "claude-code" } });
    const { j } = await page("/api/answer?t=t7&choice=allow", { body: { what: ask2 } });
    expect(j).toMatchObject({ answered: true, choice: "allow", status: "working" });
    expect((await keysOf("local/t7")).at(-1)).toEqual(["1"]);
  });
  test("Allow without the request is refused by hear and presses nothing", async () => {
    await setTerminal(run, "local/t7", JSON.parse(status("blocked", { kind: "permission", msg: ask1 })));
    const k0 = (await keysOf("local/t7")).length;
    const { j } = await page("/api/answer?t=t7&choice=allow", { body: {} });
    expect(j.answered).toBe(false);
    expect((await keysOf("local/t7")).length).toBe(k0);
  });
  test("a message spoken while a request waits means no: Deny first, then the message", async () => {
    await setTerminal(run, "local/t7", { after_keys: { state: "idle", app: "claude-code" } });
    const { j } = await page("/api/say?t=t7&spoken=1", { body: { text: "no, keep the build folder" } });
    expect(j.note).toBe("A waiting permission request was denied first.");
    expect((await keysOf("local/t7")).at(-1)).toEqual(["esc"]);
    expect((await sends("local/t7")).at(-1)).toBe("[voice] no, keep the build folder");
  });
  test("Deny", async () => {
    await setTerminal(run, "local/t7", JSON.parse(status("blocked", { kind: "permission", msg: ask1 })));
    const { j } = await page("/api/answer?t=t7&choice=deny", { body: { what: ask1 } });
    expect(j).toMatchObject({ answered: true, choice: "deny" });
    expect((await keysOf("local/t7")).at(-1)).toEqual(["esc"]);
    await setTerminal(run, "local/t7", JSON.parse(status("idle")));
  });
});

describe("which device speaks, heard marks, the pin", () => {
  test("each device is in the note with its name", async () => {
    await hand("/api/history?t=t7");
    const n = await until(() => note(run, "local"), n => !!n?.devices?.["handheld-1"]);
    expect(n.devices["handheld-1"].name).toBe("Handheld");
    expect(n.devices["page-test1"].name).toBe("Web page");
    expect((await until(() => note(run, "box"), n => !!n?.devices?.["handheld-1"])).devices["handheld-1"].name).toBe("Handheld");
  });
  test("with nothing pinned, the device the person last talked from speaks; the other shows the line silently", async () => {
    await drain(page, pageLast); await drain(hand, handLast);
    await agentSay(run, "local", "t7", "The build is green.");
    const p = await items(page, pageLast), h = await items(hand, handLast);
    expect(p[0]).toMatchObject({ text: "The build is green.", play: true });
    expect(h[0]).toMatchObject({ text: "The build is green.", play: false, audio: null });
  });
  test("a device that pins itself speaks for every thread, on every host", async () => {
    expect((await hand("/api/pin", { body: { on: true } })).j.pin).toEqual({ device: "handheld-1", mine: true });
    expect((await note(run, "local")).pin.device).toBe("handheld-1");
    expect((await note(run, "box")).pin.device).toBe("handheld-1");
    expect((await page("/api/sessions")).j.pin).toEqual({ device: "handheld-1", mine: false });
    await agentSay(run, "local", "t7", "Pinned now.");
    const p = await items(page, pageLast), h = await items(hand, handLast);
    expect(h[0]).toMatchObject({ text: "Pinned now.", play: true });
    expect(p[0]).toMatchObject({ text: "Pinned now.", play: false });
  });
  test("a pinned device that is not this server's (a phone): nobody here speaks", async () => {
    const n = await note(run, "local");
    n.pin = { device: "phone-1", at: Date.now() }; n.devices["phone-1"] = { name: "Phone", seen: Date.now() };
    await stub(run, "setdoc", "local", JSON.stringify(n));
    await agentSay(run, "local", "t7", "For the phone.");
    const p = await items(page, pageLast), h = await items(hand, handLast);
    expect([p[0]?.play, h[0]?.play]).toEqual([false, false]);
    const seq = Number(record(run, "local", "t7").at(-1)![0]);
    expect(((await note(run, "local")).threads.t7.heard ?? 0) < seq).toBe(true); // it waits as unheard
    await hand("/api/pin", { body: { on: false } });
    expect((await note(run, "local")).pin).toEqual({ device: null, at: expect.any(Number) });
  });
  test("lines for a thread that is not open wait; opening it reads what was missed, in order", async () => {
    // the handheld talks in box/t3, so it is the device that speaks there
    await hand("/api/say?t=box/t3", { body: { text: "check the disks" } });
    expect((await sends("box/t3")).at(-1)!.startsWith("[voice; typed] check the disks  (Standing instruction")).toBe(true);
    expect(existsSync(`${dataDir(run, "box")}/hear`)).toBe(true);
    expect((await note(run, "box")).threads.t3.from).toBe("handheld-1");
    await hand("/api/history?t=t7"); await drain(hand, handLast);
    await agentSay(run, "box", "t3", "Disk one is fine.");
    await agentSay(run, "box", "t3", "Disk two is nearly full.");
    await Bun.sleep(1200);
    expect(await drain(hand, handLast)).toEqual([]);
    const waiting = () => hand("/api/sessions").then(r => r.j.sessions.find((s: any) => s.address === "box/t3").unheard);
    expect(await until(waiting, n => n === 2, 8000)).toBe(2); // the list says how many lines wait there
    const hist = (await hand("/api/history?t=box/t3")).j;
    expect(hist.items.map((x: any) => x.text)).toEqual(["check the disks"]); // the missed lines come by the stream instead
    expect(hist.reading).toBe(2);
    const got = await items(hand, handLast, 2);
    expect(got.map(x => [x.text, x.play, x.address])).toEqual([["Disk one is fine.", true, "box/t3"], ["Disk two is nearly full.", true, "box/t3"]]);
    const last = Number(record(run, "box", "t3").at(-1)![0]);
    expect((await until(() => note(run, "box"), n => n?.threads?.t3?.heard === last)).threads.t3.heard).toBe(last);
    expect(await until(waiting, n => n === 0)).toBe(0);
    // opened again: nothing is missed now, the history shows both sides
    const again = (await hand("/api/history?t=box/t3")).j;
    expect(again.items.map((x: any) => [x.who, x.text])).toEqual([["me", "check the disks"], ["agent", "Disk one is fine."], ["agent", "Disk two is nearly full."]]);
    expect(again.items[0].device).toBe("handheld-1");
    expect(again.items[0].deviceName).toBe("Handheld"); // the device's name from the note, for the page's "from" label
    expect("deviceName" in again.items[1]).toBe(false); // only the person's lines carry one
  });
  test("an announcement reaches every device in any thread, read only by the one that speaks, with the session's name", async () => {
    await page("/api/history?t=t8"); await drain(page, pageLast); await drain(hand, handLast);
    await agentSay(run, "local", "t7", "--announce", "The long job finished.");
    const p = await items(page, pageLast), h = await items(hand, handLast);
    expect(p[0]).toMatchObject({ kind: "announcement", address: "t7", from: "build", text: "The long job finished.", play: true, say: "build. The long job finished." });
    expect(h[0]).toMatchObject({ kind: "announcement", play: false });
  });
  test("the person's own words from another device show in an open thread", async () => {
    await page("/api/history?t=box/t3"); await drain(page, pageLast);
    await hand("/api/say?t=box/t3", { body: { text: "thanks, clean up the logs" } });
    const p = await items(page, pageLast);
    expect(p[0]).toMatchObject({ kind: "me", who: "me", text: "thanks, clean up the logs", play: false });
    const h = await drain(hand, handLast);
    expect(h.filter(x => x.kind === "me")).toEqual([]); // not echoed to the device that sent it
  });
  test("sending marks every earlier line in the thread heard", async () => {
    await agentSay(run, "box", "t3", "Which logs?");
    await Bun.sleep(400);
    const seq = Number(record(run, "box", "t3").at(-1)![0]);
    await page("/api/say?t=box/t3", { body: { text: "the old ones" } });
    expect((await note(run, "box")).threads.t3.heard).toBeGreaterThanOrEqual(seq);
    expect((await note(run, "box")).threads.t3.from).toBe("page-test1");
  });
  test("a spoken line that was never heard is counted in the next message", async () => {
    // nothing pinned and the page talked last: lines while the page has another thread open stay unheard
    await page("/api/history?t=t8");
    await agentSay(run, "box", "t3", "Old ones removed.");
    await agentSay(run, "box", "t3", "Anything else?");
    await Bun.sleep(400);
    await page("/api/say?t=box/t3", { body: { text: "no" } });
    expect((await sends("box/t3")).at(-1)).toBe("[voice; typed; 2 spoken lines not heard] no");
  });
  test("a reply that lands before the first message's send has come back is read by the device that sent it", async () => {
    // seen against a real herdr-core: the line reached the stream before the note said who talked, and nobody read it
    await setTerminal(run, "local/t10", { name: "quick", cwd: "/w/quick", turn: 0, ...JSON.parse(status("idle")),
                                         reply: { say: `${run.localData}/say`, words: "On it.", hold: 0.6 } });
    await page("/api/history?t=t10"); await drain(page, pageLast);
    expect((await page("/api/say?t=t10", { body: { text: "a quick one" } })).j.status).toBe("working");
    expect(record(run, "local", "t10").map(l => [l[0], l[2], l[5]])).toEqual([["1", "me", "a quick one"], ["2", "agent", "On it."]]);
    const got = await items(page, pageLast);
    expect(got.map(x => [x.text, x.play])).toEqual([["On it.", true]]);
    expect((await until(() => note(run, "local"), n => n?.threads?.t10?.heard === 2)).threads.t10).toMatchObject({ heard: 2, from: "page-test1" });
  });
  test("a line already handed over to be read is not handed over again when the thread is opened again", async () => {
    // The heard mark is written just after a line is handed over; a device that opened the thread in that moment (the apps
    // do so right after a send) was handed the line again and read it twice. The note is put back as it was in that moment.
    const n = await note(run, "local");
    await stub(run, "setdoc", "local", JSON.stringify({ ...n, threads: { ...n.threads, t10: { ...n.threads.t10, heard: 1 } } }));
    const hist = (await page("/api/history?t=t10")).j;
    expect(hist.reading).toBe(0);
    expect(hist.items.map((x: any) => x.text)).toEqual(["a quick one", "On it."]); // shown in the record instead
    expect(await items(page, pageLast, 1, 1500)).toEqual([]);
    // another device that was never handed it still reads what it missed
    const other = api(run, "page-test2"), otherLast = { v: -1 };
    await drain(other, otherLast);
    await other("/api/pin", { body: { on: true } });
    const h2 = (await other("/api/history?t=t10")).j;
    expect(h2.reading).toBe(1);
    expect((await items(other, otherLast)).map(x => [x.text, x.play])).toEqual([["On it.", true]]);
    await other("/api/pin", { body: { on: false } });
    await other("/api/leave", { body: {} });
  });
  test("a line handed over by opening the thread is not handed over again by the watch", async () => {
    // A reply that reaches the record just before the thread is opened (the apps open it again right after a send) is
    // handed over by the opening; the watch then found it new and handed it over a second time.
    await page("/api/pin", { body: { on: true } });
    try {
      await page("/api/history?t=t8"); await drain(page, pageLast);
      for (let i = 0; i < 3; i++) {
        await agentSay(run, "box", "t3", `Step ${i} done.`);
        await page("/api/history?t=box/t3");
        const got = [...await drain(page, pageLast), ...await items(page, pageLast, 2, 1500)].filter(x => x.play);
        expect(got.map(x => x.text)).toEqual([`Step ${i} done.`]);
        await page("/api/history?t=t8"); await drain(page, pageLast);
      }
    } finally {
      await page("/api/pin", { body: { on: false } });
    }
  }, 20000);
});

describe("where the open session's replies play, and which device a message came from", () => {
  test("nobody has talked in a thread and nothing is pinned: no device is known", async () => {
    await setTerminal(run, "local/t11", { name: "fresh", cwd: "/w/fresh", turn: 0, ...JSON.parse(status("idle")) });
    expect((await note(run, "local")).pin?.device ?? null).toBe(null);
    expect((await page("/api/history?t=t11")).j.speaker).toEqual({ mine: false, name: null, pinned: false });
  });
  test("the device the person last talked from: it is told it speaks, another device is told its name", async () => {
    await hand("/api/say?t=t11", { body: { text: "start here" } });
    expect((await hand("/api/history?t=t11")).j.speaker).toEqual({ mine: true, name: "Handheld", pinned: false });
    const h = (await page("/api/history?t=t11")).j;
    expect(h.speaker).toEqual({ mine: false, name: "Handheld", pinned: false });
    expect(h.items.at(-1)).toMatchObject({ who: "me", device: "handheld-1", deviceName: "Handheld", text: "start here" });
  });
  test("a pinned device speaks for every session, and the answer says the pin decides", async () => {
    expect((await page("/api/pin", { body: { on: true } })).j.pin).toEqual({ device: "page-test1", mine: true });
    expect((await page("/api/history?t=t11")).j.speaker).toEqual({ mine: true, name: "Web page", pinned: true });
    expect((await hand("/api/history?t=t11")).j.speaker).toEqual({ mine: false, name: "Web page", pinned: true });
    expect((await hand("/api/history?t=t7")).j.speaker).toEqual({ mine: false, name: "Web page", pinned: true }); // every session
    await page("/api/pin", { body: { on: false } });
    expect((await hand("/api/history?t=t11")).j.speaker).toEqual({ mine: true, name: "Handheld", pinned: false });
  });
  test("a pinned device that is offline is still named; one the note has no name for is not", async () => {
    const n = await note(run, "local");
    n.pin = { device: "phone-2", at: Date.now() }; n.devices["phone-2"] = { name: "Phone", seen: Date.now() - 3600000 };
    await stub(run, "setdoc", "local", JSON.stringify(n));
    expect((await page("/api/history?t=t11")).j.speaker).toEqual({ mine: false, name: "Phone", pinned: true });
    n.pin = { device: "ghost-1", at: Date.now() };
    await stub(run, "setdoc", "local", JSON.stringify(await note(run, "local").then(x => ({ ...x, pin: n.pin }))));
    expect((await page("/api/history?t=t11")).j.speaker).toEqual({ mine: false, name: null, pinned: true });
    await page("/api/pin", { body: { on: false } });
  });
  test("the person's words from another device come on the stream with that device's name", async () => {
    await page("/api/history?t=t11"); await drain(page, pageLast);
    await hand("/api/say?t=t11", { body: { text: "and this too" } });
    const p = await items(page, pageLast);
    expect(p[0]).toMatchObject({ kind: "me", who: "me", text: "and this too", deviceName: "Handheld", play: false });
  });
});

describe("pictures and files", () => {
  test("a file an agent shows with say --show can be fetched", async () => {
    const f = `${run.dir}/shot.png`;
    writeFileSync(f, Buffer.from("89504e470d0a1a0a0000", "hex"));
    await page("/api/history?t=t7"); await drain(page, pageLast);
    await agentSay(run, "local", "t7", "--show", f, "Here is the chart.");
    const got = await items(page, pageLast);
    expect(got[0]).toMatchObject({ text: "Here is the chart.", file: true });
    const r = await fetch(`${run.base}/api/file?t=t7&seq=${got[0].seq}`, { headers: { "x-voice-key": run.key, "x-voice-client": "page-test1" }, tls: TLS } as any);
    expect(r.headers.get("content-type")).toBe("image/png");
    expect(Buffer.from(await r.arrayBuffer()).toString("hex")).toBe("89504e470d0a1a0a0000");
    expect((await page(`/api/file?t=t7&seq=1`)).status).toBe(404);
  });
  test("a picture the person sends goes beside the terminal and into the message", async () => {
    const { j } = await page("/api/say?t=t7", { body: { text: "what is this", image: { name: "photo.jpg", data: Buffer.from("fake jpeg").toString("base64") } } });
    expect(j.status).toBe("working");
    const sent = (await sends("local/t7")).at(-1)!;
    expect(sent).toMatch(/^\[voice; typed\] \[image: .*\/puts\/t7\/photo\.jpg\] what is this$/);
  });
});

describe("a device that leaves", () => {
  test("is handed nothing more, so a line after it has gone stays unheard; a stream of its that waits ends empty", async () => {
    const gone = api(run, "leaver-1", "Leaver"), last = { v: -1 };
    await gone("/api/pin", { body: { on: false } });
    await setTerminal(run, "local/t41", { name: "late", cwd: "/w/late", turn: 0, ...JSON.parse(status("idle")) });
    await gone("/api/history?t=t41"); await drain(gone, last);
    expect((await gone("/api/say?t=t41", { body: { text: "are you there" } })).j.heard).toBe("are you there");
    await agentSay(run, "local", "t41", "Here.");
    expect((await items(gone, last)).map(x => [x.text, x.play])).toEqual([["Here.", true]]);
    const seq = Number(record(run, "local", "t41").at(-1)![0]); // the line just read
    expect((await until(() => note(run, "local"), n => n?.threads?.t41?.heard === seq)).threads.t41).toMatchObject({ heard: seq, from: "leaver-1" });

    const waiting = gone(`/api/announcements?after=${last.v}&wait=20`), began = Date.now();
    await Bun.sleep(200);
    expect((await gone("/api/leave", { method: "POST" })).j).toEqual({ left: true });
    expect((await waiting).j.items).toEqual([]);
    expect(Date.now() - began).toBeLessThan(5000);

    await agentSay(run, "local", "t41", "Still here.");
    await Bun.sleep(2500); // several rounds of the watch
    expect((await note(run, "local")).threads.t41.heard).toBe(seq);

    // back again, as a new device: opening the thread reads what was missed
    const again = { v: -1 };
    await drain(gone, again); await gone("/api/history?t=t41");
    expect((await items(gone, again)).map(x => [x.text, x.play])).toEqual([["Still here.", true]]);
  }, 20000);
});

describe("a muted device", () => {
  test("is shown its lines and reads none: they stay unheard, and are read when it opens the thread unmuted", async () => {
    const quiet = api(run, "quiet-1", "Quiet"), last = { v: -1 };
    await quiet("/api/pin", { body: { on: false } });
    await setTerminal(run, "local/t42", { name: "hush", cwd: "/w/hush", turn: 0, ...JSON.parse(status("idle")) });
    await quiet("/api/history?t=t42"); await drain(quiet, last);
    expect((await quiet("/api/say?t=t42", { body: { text: "go on" } })).j.heard).toBe("go on");
    const mine = Number(record(run, "local", "t42").at(-1)![0]);
    await quiet("/api/announcements?after=-1&muted=1");
    await agentSay(run, "local", "t42", "Said while muted.");
    expect((await items(quiet, last)).map(x => [x.text, x.play])).toEqual([["Said while muted.", false]]);
    await Bun.sleep(1500);
    expect((await note(run, "local")).threads.t42.heard ?? 0).toBeLessThanOrEqual(mine);
    await quiet("/api/announcements?after=-1&muted=0");
    await quiet("/api/history?t=t42");
    expect((await items(quiet, last)).map(x => [x.text, x.play])).toEqual([["Said while muted.", true]]);
  }, 20000);
});

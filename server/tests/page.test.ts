// The web page's decision logic for talking over a reply (CONTRACT.md, "Which device speaks"). The page has no module system, so
// the functions are cut out of index.html's script and run here against stand-ins for the audio and the queue.
import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import { MockWorker, api, makeRun, setTerminal, startServer, status, wav } from "./lib.ts";

const html = readFileSync(`${import.meta.dir}/../index.html`, "utf8");
const script = html.slice(html.indexOf("<script>") + 8, html.lastIndexOf("</script>"));
const cut = (name: string) => { // one top-level function or one-line const, by name, to the end of its definition
  const m = new RegExp(`^(?:async )?(?:function ${name}\\b[^\\n]*(?:\\n(?!\\S)[^\\n]*)*|const ${name} = [^\\n]*)`, "m").exec(script);
  if (!m) throw new Error("not found in the page: " + name);
  return m[0];
};
function pageWith(playingNow: any) {
  const log: string[] = [];
  const ctx: any = vm.createContext({ log, speechSynthesis: { cancel: () => log.push("cancel"), resume: () => log.push("synth-resume") } });
  vm.runInContext(`let playing = null, playGen = 0;
    const resumeVoice = () => log.push("resume"), next = () => log.push("next");
    ${["afterTalk", "nothingSaid", "skipVoice", "endTalk", "heardFor"].map(cut).join("\n")}
    function heardSoFar() { return "tail"; }
    globalThis.setPlaying = p => { playing = p; }; globalThis.getPlaying = () => playing; globalThis.gen = () => playGen;
    globalThis.fns = { afterTalk, nothingSaid, endTalk, heardFor };`, ctx);
  ctx.setPlaying(playingNow);
  return ctx;
}

test("the rule: only a quick press with a reply paused skips; a send drops; the rest resume", () => {
  const { afterTalk } = pageWith(null).fns;
  expect(afterTalk("quick", true)).toBe("skip");
  expect(afterTalk("quick", false)).toBe("resume");
  expect(afterTalk("cancel", true)).toBe("resume");
  expect(afterTalk("failed", true)).toBe("resume");
  expect(afterTalk("dropped", true)).toBe("resume");
  expect(afterTalk("sent", true)).toBe("drop");
});
test("nothing said is no words or near silence; the guard's phantom words and a failed clip are not", () => {
  const { nothingSaid } = pageWith(null).fns;
  expect(nothingSaid({ heard: "", error: "I didn't catch anything." })).toBe(true);
  expect(nothingSaid({ heard: "", dropped: "nearSilent", error: "x" })).toBe(true);
  expect(nothingSaid({ heard: "", dropped: "phantom", error: "x" })).toBe(false);
  expect(nothingSaid({ heard: "", error: "Could not read that recording." })).toBe(false);
  expect(nothingSaid({ heard: "", error: "Could not turn that into text. Speech is done by a worker." })).toBe(false);
});
test("a skip stops the paused reply, resumes the audio and goes on to the next line", () => {
  const line = { thread: "t1", src: { stop: () => 0 } };
  const p = pageWith(line);
  p.fns.endTalk("quick", { line });
  expect(p.getPlaying()).toBe(null); expect(p.gen()).toBe(1);
  expect(p.log).toEqual(["cancel", "resume", "next"]);
});
test("a quick press with no reply paused, or one that already ended, only resumes", () => {
  const a = pageWith(null); a.fns.endTalk("quick", { line: null }); expect(a.log).toEqual(["resume"]);
  const old = { thread: "t1" }, b = pageWith({ thread: "t1" }); b.fns.endTalk("quick", { line: old });
  expect(b.log).toEqual(["resume"]); expect(b.gen()).toBe(0);
});
test("a cancel resumes the reply and does not touch it; a send leaves it to the send", () => {
  const line = { thread: "t1" }, p = pageWith(line);
  p.fns.endTalk("cancel", { line }); p.fns.endTalk("failed", { line }); p.fns.endTalk("dropped", { line });
  expect(p.log).toEqual(["resume", "resume", "resume"]); expect(p.getPlaying()).toBe(line);
  p.fns.endTalk("sent", { line }); expect(p.log.length).toBe(3);
});
test("the note about how far it was heard goes only with a message to the thread being read", () => {
  const p = pageWith({ thread: "t1" });
  expect(p.fns.heardFor("t1")).toBe("tail"); expect(p.fns.heardFor("t2")).toBe(null);
  expect(pageWith(null).fns.heardFor("t1")).toBe(null);
});

// The session list, the heading and the reply line: small pure functions cut out the same way.
function pure() {
  const ctx: any = vm.createContext({});
  vm.runInContext(`${["ago", "sessionName", "sessionPlace", "sessionState", "splitSessions", "headState", "replyLine", "fromLabel", "railView", "sessionTree", "treePlace"].map(cut).join("\n")}
    globalThis.fns = { ago, sessionName, sessionPlace, sessionState, splitSessions, headState, replyLine, fromLabel, railView, sessionTree, treePlace };`, ctx);
  return ctx.fns;
}
const now = Date.now();
const S = (address: string, minutesAgo: number, extra: any = {}) => ({ address, machine: "Build Mac", name: null, title: null, folder: address, status: "idle", active_ms: now - minutesAgo * 60000, ...extra });
test("starred sessions come first, then the rest; each group most recently active first", () => {
  const { splitSessions } = pure();
  const list = [S("t1", 30), S("box/t2", 2), S("t3", 10), S("t4", 1)];
  const { starred, recent } = splitSessions(list, ["t1", "t3", "gone/t9"]);
  expect(starred.map((s: any) => s.address)).toEqual(["t3", "t1"]);
  expect(recent.map((s: any) => s.address)).toEqual(["t4", "box/t2"]);
  expect(splitSessions(list, []).starred).toEqual([]);
  expect(list.map(s => s.address)).toEqual(["t1", "box/t2", "t3", "t4"]); // the list itself is left as it was
});
test("the Tree view: this machine first, then the others by name; each session over the ones it started; siblings most recent first", () => {
  const { sessionTree } = pure();
  const R = (address: string, minutesAgo: number, machine = "Build Mac", parent: string | null = null) => S(address, minutesAgo, { machine, parent });
  const list = [
    R("zeta-box/t1", 1, "zeta-box"),
    R("t1", 50), R("t2", 40, "Build Mac", "t1"), R("t3", 5, "Build Mac", "t1"), R("t4", 30, "Build Mac", "t2"), // two children, one grandchild
    R("t5", 3, "Build Mac", "t9"),                           // an orphan: its parent is not listed
    R("alpha-box/t2", 9, "alpha-box", "alpha-box/t1"), R("alpha-box/t1", 20, "alpha-box"),
    R("alpha-box/t3", 2, "alpha-box", "t1"),                 // a parent in another machine's group: top level
    R("t6", 60, "Build Mac", "t7"), R("t7", 70, "Build Mac", "t6"), // a loop: both still shown, once each
  ];
  const tree = sessionTree(list);
  const shape = tree.map((g: any) => [g.machine, g.entries.map((e: any) => `${"  ".repeat(e.depth)}${e.session.address}`)]);
  expect(shape).toEqual([
    ["Build Mac", ["t5", "t1", "  t3", "  t2", "    t4", "t6", "  t7"]],
    ["alpha-box", ["alpha-box/t3", "alpha-box/t1", "  alpha-box/t2"]],
    ["zeta-box", ["zeta-box/t1"]],
  ]);
  expect(sessionTree([])).toEqual([]);
  expect(list[0].address).toBe("zeta-box/t1"); // the list itself is left as it was
});
test("the list's view is Recent unless Tree was chosen; the Tree view's small line leaves the machine to the heading", () => {
  const { railView, treePlace } = pure();
  expect([railView("tree"), railView("recent"), railView(null), railView("other")]).toEqual(["tree", "recent", "recent", "recent"]);
  expect(treePlace(S("t1", 5, { title: "Fix tests", folder: "docs" }))).toBe("docs");
  expect(treePlace(S("t1", 5, { name: "build", folder: "docs" }))).toBe("5m ago");
  expect(treePlace(S("t1", 5, { active_ms: 0 }))).toBe("");
});
test("a session is named as the old drop-down named it; its state shows only when it is working or needs the person", () => {
  const { sessionName, sessionPlace, sessionState } = pure();
  expect(sessionName(S("t1", 1, { name: "build", title: "Fix tests" }))).toBe("build");
  expect(sessionName(S("t1", 1, { title: "Fix tests" }))).toBe("Fix tests");
  expect(sessionName(S("t1", 1, { folder: "docs" }))).toBe("docs");
  expect(sessionName(S("t1", 1, { folder: "" }))).toBe("t1");
  expect(sessionPlace(S("t1", 1, { title: "Fix tests", folder: "docs" }))).toBe("Build Mac · docs"); // a title names no folder
  expect(sessionPlace(S("t1", 1, { name: "build", title: "Fix tests", folder: "docs" }))).toBe("Build Mac");
  expect([sessionState(S("t1", 1, { status: "working" })), sessionState(S("t1", 1, { status: "blocked" })), sessionState(S("t1", 1))]).toEqual(["working", "needs you", ""]);
});
test("the heading says Working, Needs you, or Ready with the last-active time", () => {
  const { headState } = pure();
  expect(headState(S("t1", 5, { status: "working" }))).toBe("Working");
  expect(headState(S("t1", 5, { status: "blocked" }))).toBe("Needs you");
  expect(headState(S("t1", 5))).toBe("Ready · last active 5m ago");
  expect(headState(S("t1", 0))).toBe("Ready · last active just now");
  expect(headState(S("t1", 0, { active_ms: 0 }))).toBe("Ready");
});
test("the reply line names where replies play, says when the pin decides, and offers one action", () => {
  const { replyLine } = pure();
  expect(replyLine({ mine: true, name: "Web page", pinned: false })).toEqual({ text: "Replies play in this browser", action: "Play replies here" });
  expect(replyLine({ mine: true, name: null, pinned: true })).toEqual({ text: "Replies play in this browser, pinned for every session", action: "Release pin" });
  expect(replyLine({ mine: false, name: "Phone", pinned: false })).toEqual({ text: "Replies play on Phone", action: "Play replies here" });
  expect(replyLine({ mine: false, name: "Phone", pinned: true })).toEqual({ text: "Replies play on Phone, pinned for every session", action: "Play replies here" });
  expect(replyLine({ mine: false, name: null, pinned: false })).toEqual({ text: "Replies play on the device you last talked from", action: "Play replies here" });
  expect(replyLine({ mine: false, name: null, pinned: true })).toEqual({ text: "Replies play on another device, pinned for every session", action: "Play replies here" });
  expect(replyLine(null).action).toBe(""); // not known yet: no action
});
test("a message of the person's from another device is labelled with that device; this browser's own and unnamed ones are not", () => {
  const { fromLabel } = pure();
  expect(fromLabel({ who: "me", device: "phone-1", deviceName: "Phone" }, "page-me")).toBe("from Phone");
  expect(fromLabel({ who: "me", deviceName: "Phone" }, "page-me")).toBe("from Phone"); // a stream item: never this browser's own
  expect(fromLabel({ who: "me", device: "page-me", deviceName: "Web page" }, "page-me")).toBe("");
  expect(fromLabel({ who: "me", device: "phone-1", deviceName: null }, "page-me")).toBe("");
  expect(fromLabel({ who: "agent", deviceName: "Phone" }, "page-me")).toBe("");
});
test("both talk buttons are painted together: text, classes and disabled state", () => {
  const mk = () => { const cls = new Set<string>(); return { textContent: "", disabled: false, cls, classList: { toggle: (c: string, on: boolean) => on ? cls.add(c) : cls.delete(c) } }; };
  const big = mk(), small = mk();
  const ctx: any = vm.createContext({ $: (id: string) => ({ talk: big, "talk-small": small } as any)[id] });
  vm.runInContext(`${["talkButtons", "paintTalk"].map(cut).join("\n")}; globalThis.paintTalk = paintTalk;`, ctx);
  ctx.paintTalk("Listening… (slide up to cancel)", { rec: true }, false);
  ctx.paintTalk(undefined, { away: true });
  for (const b of [big, small]) { expect(b.textContent).toBe("Listening… (slide up to cancel)"); expect([...b.cls].sort()).toEqual(["away", "rec"]); }
  ctx.paintTalk("Hold to steer", { rec: false, away: false }, true);
  for (const b of [big, small]) { expect(b.textContent).toBe("Hold to steer"); expect(b.cls.size).toBe(0); expect(b.disabled).toBe(true); }
});
test("the recording code paints the talk buttons only through paintTalk", () => {
  for (const name of ["start", "stop", "sendSpoken", "paintBusy"]) {
    const body = cut(name);
    expect(body).not.toMatch(/\$\("talk(-small)?"\)\.(textContent|classList|disabled)/);
  }
  expect(script.match(/\$\("talk(-small)?"\)\.(textContent|classList|disabled)/g)).toBe(null);
});

// One speaking tab per browser: whether a tab plays an item is decided by shouldPlay, and enqueue and the pause go through it.
function tabPage(speaking: boolean | null) {
  const log: string[] = [];
  const ctx: any = vm.createContext({ log, speechSynthesis: { pause: () => log.push("synth-pause"), resume: () => log.push("synth-resume") } });
  vm.runInContext(`let speaking = ${speaking}, ctx = { state: "running", suspend: () => log.push("suspend"), resume: () => log.push("ctx-resume") };
    const queue = []; let playing = null;
    const next = () => { playing = queue.shift(); log.push("next"); };
    ${["tabLine", "shouldPlay", "enqueue", "pauseVoice", "resumeVoice"].map(cut).join("\n")}
    globalThis.fns = { tabLine, shouldPlay, enqueue, pauseVoice, resumeVoice }; globalThis.queue = queue;`, ctx);
  return ctx;
}
test("a tab plays an item only when it is the speaking tab", () => {
  const { shouldPlay } = tabPage(true).fns;
  expect(shouldPlay(true, { thread: "t1", say: "hello" })).toBe(true);
  expect(shouldPlay(false, { thread: "t1", say: "hello" })).toBe(false);
  expect(shouldPlay(null, { thread: "t1", say: "hello" })).toBe(false); // not known yet: nothing plays
  expect(shouldPlay(true, null)).toBe(false);
});
test("a tab that is not the speaking tab keeps no lines to read later and plays none", () => {
  const quiet = tabPage(false);
  quiet.fns.enqueue({ thread: "t1", say: "one", audio: "AAAA" }); quiet.fns.enqueue({ thread: "t2", say: "two" });
  expect(quiet.queue.length).toBe(0); expect(quiet.log).toEqual([]);
  const loud = tabPage(true);
  loud.fns.enqueue({ thread: "t1", say: "one" });
  expect(loud.log).toEqual(["next"]);
});
test("a recording in a tab that is not the speaking tab pauses and resumes no sound of the browser's", () => {
  const quiet = tabPage(false);
  quiet.fns.pauseVoice(); quiet.fns.resumeVoice();
  expect(quiet.log).toEqual(["ctx-resume"]); // only its own audio context, which it never played through
  const loud = tabPage(true);
  loud.fns.pauseVoice(); loud.fns.resumeVoice();
  expect(loud.log).toEqual(["suspend", "synth-pause", "ctx-resume", "synth-resume"]);
});
test("the line for a tab that is not the speaking tab, and nothing for the speaking tab or one not yet known", () => {
  const { tabLine } = tabPage(true).fns;
  expect(tabLine(false)).toEqual({ text: "Another tab of this browser is speaking", action: "Speak in this tab" });
  expect(tabLine(true)).toBe(null); expect(tabLine(null)).toBe(null);
});
test("without Web Locks the tab is a speaking tab", () => {
  expect(script).toMatch(/let speaking = navigator\.locks \? null : true;/);
});

// The page tells "nothing said" from a failure by the server's own words, so they are pinned to what the server answers.
let run: any, worker: MockWorker;
beforeAll(async () => {
  const r = await makeRun("page-skip");
  await setTerminal(r, "local/t7", { name: "build", turn: 1, ...JSON.parse(status("idle")) });
  run = await startServer(r, {}, {});
  worker = new MockWorker(run);
});
afterAll(() => { worker?.stop(); run?.proc.kill(); });
test("/api/hear answers an empty transcript with the words the page checks, and no dropped field", async () => {
  worker.transcripts.set(16000, "");
  const h = (await api(run, "page-skip")("/api/hear", { raw: wav(16000) })).j;
  expect(h).toEqual({ heard: "", error: "I didn't catch anything." });
  expect(script).toContain(`h.error === ${JSON.stringify(h.error)}`);
});

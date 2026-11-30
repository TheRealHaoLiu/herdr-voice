// The ported rules against the Swift tests' own cases (ios/Core/Tests/HerdrVoiceCoreTests: VoiceGuardTests, Round2Tests,
// Phase11Tests, Phase17Tests, Phase18Tests, LogicTests, CardLogicTests, Phase8Tests). Each describe names its source.
import { describe, expect, test } from "bun:test";
import * as R from "../rules.ts";

const loud = Array.from({ length: 16000 }, (_, i) => 0.1 * Math.sin(i * 2 * Math.PI * 200 / 16000));
const speech = Array.from({ length: 16000 }, (_, i) => 0.1 * Math.sin(i * 0.05));
const send = (s: string) => ({ send: s });
const drop = (heard: string, reason: R.DropReason) => ({ drop: { heard, reason } });

describe("VoiceGuardTests", () => {
  const phantoms = ["thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
    "yeah", "yes", "yep", "yup", "yeah yeah", "okay", "ok", "you", "bye", "bye bye",
    "mm", "mhm", "mm hmm", "uh", "um", "hmm", "oh", "so"];
  const cap = (s: string) => s.replace(/\b\w/g, c => c.toUpperCase());
  test("every phantom phrase is dropped in any case and with punctuation", () => {
    for (const p of phantoms) {
      expect(R.isPhantom(p)).toBe(true);
      expect(R.isPhantom(p.toUpperCase())).toBe(true);
      expect(R.isPhantom("  " + cap(p) + ".  ")).toBe(true);
      expect(R.isPhantom(`${p}!`)).toBe(true);
      expect(R.isPhantom(`"${p}"?`)).toBe(true);
      expect(R.judge(p, loud)).toEqual(drop(p, "phantom"));
    }
    expect(R.isPhantom("Thank   you,  very   much!")).toBe(true);
    expect(R.isPhantom("Mm-hmm.")).toBe(true);
  });
  test("real messages are sent", () => {
    for (const ok of ["no", "No.", "yes, download it", "thank you for checking, now run the tests", "okay run it"]) {
      expect(R.isPhantom(ok)).toBe(false);
      expect(R.judge(ok, loud)).toEqual(send(ok));
    }
  });
  test("silence and faint noise are dropped, speech is not", () => {
    expect(R.isNearSilent([])).toBe(true);
    expect(R.isNearSilent(new Array(32000).fill(0))).toBe(true);
    let seed = 12345;
    const noise = Array.from({ length: 32000 }, () => { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return ((seed >>> 8) / (1 << 24) - 0.5) * 0.004; });
    expect(R.isNearSilent(noise)).toBe(true);
    expect(R.isNearSilent(loud)).toBe(false);
    expect(R.isNearSilent(loud.map(x => x * 0.3))).toBe(false);
    const mixed = new Array(32000).fill(0); for (let i = 0; i < 6400; i++) mixed[8000 + i] = loud[i];
    expect(R.isNearSilent(mixed)).toBe(false);
    expect(R.judge("run the tests", new Array(16000).fill(0))).toEqual(drop("run the tests", "nearSilent"));
  });
  test("guard switched off sends everything", () => {
    expect(R.judge("yeah", [], false)).toEqual(send("yeah"));
    expect(R.judge("oscar kilo.", [], false)).toEqual(send("Oscar Kilo"));
  });
  test("keyword spellings normalise", () => {
    for (const v of ["oscar kilo", "Oscar Kilo", "Oscar, Kilo.", "Oskar Kilo", "OSCAR KILO!", "oscar  kilo.", "Oscar-Kilo", "oscar killo"])
      expect(R.normaliseKeyword(v)).toBe("Oscar Kilo");
    expect(R.normaliseKeyword("ok, oscar kilo, go ahead")).toBe("ok, Oscar Kilo, go ahead");
    expect(R.normaliseKeyword("kilo oscar")).toBe("kilo oscar");
    expect(R.normaliseKeyword("no")).toBe("no");
    expect(R.judge("oscar kilo.", loud)).toEqual(send("Oscar Kilo"));
  });
});

describe("YesPhraseTests", () => {
  const l = Array.from({ length: 16000 }, (_, i) => Math.sin(i * 0.0785) * 0.1);
  test("recogniser for a chosen phrase", () => {
    for (const v of ["tango yankee.", "Tango, Yankee", "TANGO  YANKEE", "Tango-Yankee!", "tango yankee"])
      expect(R.normaliseKeyword(v, "Tango Yankee")).toBe("Tango Yankee");
    expect(R.normaliseKeyword("ok tango yankee, go", "Tango Yankee")).toBe("ok Tango Yankee, go");
    expect(R.normaliseKeyword("yankee tango", "Tango Yankee")).toBe("yankee tango");
    expect(R.normaliseKeyword("tangos yankee", "Tango Yankee")).toBe("tangos yankee");
    expect(R.normaliseKeyword("oscar kilo", "Tango Yankee")).toBe("oscar kilo");
    expect(R.normaliseKeyword("Oskar Kilo", null)).toBe("Oscar Kilo");
    expect(R.normaliseKeyword("tango yankee", "TANGO yankee")).toBe("TANGO yankee");
    expect(R.normaliseKeyword("banana.", "Banana")).toBe("Banana");
    expect(R.normaliseKeyword("agent 7!", "Agent 7")).toBe("Agent 7");
    expect(R.judge("tango yankee.", l, true, "Tango Yankee")).toEqual(send("Tango Yankee"));
  });
  test("empty and blank mean the default", () => {
    for (const p of ["", "   ", "\n\t", "!!!", "oscar kilo", "OSCAR, KILO."]) expect(R.resolvePhrase(p)).toBe("Oscar Kilo");
    expect(R.resolvePhrase(null)).toBe("Oscar Kilo");
    expect(R.normaliseKeyword("oscar kilo.", "   ")).toBe("Oscar Kilo");
  });
  test("phrase is trimmed, capped and safe", () => {
    expect(R.resolvePhrase("  Tango   Yankee \n")).toBe("Tango Yankee");
    expect(R.resolvePhrase("say \"go\" now")).toBe("say 'go' now");
    const r = R.resolvePhrase("alpha ".repeat(20));
    expect(r.length).toBeLessThanOrEqual(40);
    expect(r).toBe("alpha ".repeat(6) + "alph");
  });
  test("notice names the phrase", () => {
    expect(R.droppedNotice("Yeah.", "phantom")).toBe("I heard “Yeah”. Not sent. The word for yes is “Oscar Kilo”.");
    const n = R.droppedNotice("Yeah.", "phantom", "Tango Yankee");
    expect(n).toContain("“Tango Yankee”");
    expect(n).not.toContain("Oscar");
    expect(R.droppedNotice("", "nearSilent", "Tango Yankee").startsWith("I heard nothing clear.")).toBe(true);
  });
});

describe("Round2Tests: phrase by sound, tidying", () => {
  test("misspelt phrase as a whole message is recognised", () => {
    for (const v of ["Oscar Keelow", "oskar kelow", "Oscar Kilow.", "Oscar Quilo", "Oskar Keelo", "oscar kilo", "Oscar, Kilo."])
      expect(R.normaliseKeyword(v)).toBe("Oscar Kilo");
  });
  test("other things are not taken for it", () => {
    for (const v of ["Oscar", "Kilo", "okay", "yeah", "Oscar Wilde", "Oscar is here", "Oscar Kilo Charlie", "kilo oscar", "Oscar Kyle is here"])
      expect(R.normaliseKeyword(v)).not.toBe("Oscar Kilo");
    expect(R.normaliseKeyword("Oscar")).toBe("Oscar");
    expect(R.normaliseKeyword("Oscar Wilde")).toBe("Oscar Wilde");
  });
  test("inside a longer message only the known spellings are recognised", () => {
    expect(R.normaliseKeyword("run it, Oscar Keelow")).toBe("run it, Oscar Keelow");
    expect(R.normaliseKeyword("run it, Oscar Kilo")).toBe("run it, Oscar Kilo");
    expect(R.normaliseKeyword("run it, oscar, kilo")).toBe("run it, Oscar Kilo");
  });
  test("a chosen phrase is matched by sound too", () => {
    for (const v of ["tango yankey", "Tengo Yankee", "Tango Yankee.", "tango yanky"]) expect(R.normaliseKeyword(v, "Tango Yankee")).toBe("Tango Yankee");
    expect(R.normaliseKeyword("tango", "Tango Yankee")).toBe("tango");
    expect(R.normaliseKeyword("yankee", "Tango Yankee")).toBe("yankee");
    expect(R.normaliseKeyword("tango foxtrot", "Tango Yankee")).toBe("tango foxtrot");
    expect(R.normaliseKeyword("us", "yes")).toBe("us");
    expect(R.normaliseKeyword("Yes.", "yes")).toBe("yes");
  });
  test("judge uses it", () => {
    const l = Array.from({ length: 16000 }, (_, i) => Math.sin(i * 0.0785) * 0.1);
    expect(R.judge("oscar keelow", l)).toEqual(send("Oscar Kilo"));
  });
  test("the guard leaves tidying to the machine", () => {
    expect(R.judge("um so uh run the the tests", loud)).toEqual(send("um so uh run the the tests"));
    expect(R.judge("um oscar keelow", loud)).toEqual(send("Oscar Kilo"));
    expect(R.judge("uh, thank you", loud)).toEqual(drop("thank you", "phantom"));
    expect(R.withoutSounds("Um, run it, uhm, now. Erm")).toBe("run it, now.");
    expect(R.withoutSounds("I like the umbrella")).toBe("I like the umbrella");
    expect(R.droppedNotice("", "nearSilent")).toBe("I heard nothing clear. Not sent. The word for yes is “Oscar Kilo”.");
  });
});

describe("Phase17Tests and Phase18Tests: the phrase that stops the agent", () => {
  test("the default and the cleaning", () => {
    expect(R.DEFAULT_STOP).toBe("Sierra Tango");
    expect(R.resolveStop(null)).toBe("Sierra Tango");
    expect(R.resolveStop("  ")).toBe("Sierra Tango");
    expect(R.resolveStop("sierra,  tango")).toBe("Sierra Tango");
    expect(R.resolveStop("Quebec Zulu")).toBe("Quebec Zulu");
  });
  test("the two phrases may not be the same or share a word", () => {
    expect(R.stopConflict(null, null)).toBeNull();
    expect(R.stopConflict("Sierra Tango", null)).toEqual({ same: true });
    expect(R.stopConflict("tango yankee", null)).toEqual({ sharedWord: "tango" });
    expect(R.stopConflict("Sierra Whiskey", null)).toEqual({ sharedWord: "sierra" });
    expect(R.stopConflict(null, "Kilo Papa")).toEqual({ sharedWord: "kilo" });
    expect(R.stopConflict(null, "oscar kilo")).toEqual({ same: true });
    expect(R.stopConflict("Serra Foxtrot", null)).not.toBeNull();
    expect(R.stopConflict("Victor Delta", "Quebec Zulu")).toBeNull();
  });
  test("a conflict makes the stop phrase inactive, not silently active", () => {
    expect(R.stopInUse(null, null)).toBe("Sierra Tango");
    expect(R.stopInUse(null, "Tango Yankee")).toBeNull();
  });
  test("the whole message as heard or by sound is the phrase", () => {
    for (const ok of ["Sierra Tango", "sierra tango.", "Sierra, Tango!", "SIERRA  TANGO", "Serra Tango", "Sierra Tengo", "Cierra Tango"])
      expect([ok, R.stopMatches(ok, "Sierra Tango")]).toEqual([ok, true]);
  });
  test("near misses stop nothing (Phase17)", () => {
    for (const no of ["Sierra", "Tango", "Sierra Tango Foxtrot", "stop sierra tango", "Sierra Leone", "Tierra Tango",
      "the Sierra Tango project", "Sierra and Tango", "Oscar Kilo", "stop", "", "   ", "Sierra Tango Sierra Tango"])
      expect([no, R.stopMatches(no, "Sierra Tango")]).toEqual([no, false]);
  });
  test("a phrase the owner chose is matched the same way", () => {
    expect(R.stopMatches("quebec zulu", "Quebec Zulu")).toBe(true);
    expect(R.stopMatches("Sierra Tango", "Quebec Zulu")).toBe(false);
  });
  const outcome = (t: string, samples: number[] = speech, stop: string | null = "Sierra Tango") => R.outcomeOf(t, samples, true, null, stop);
  test("a whole message that is the phrase stops the agent and sends no text", () => {
    expect(outcome("Sierra Tango.")).toEqual({ stopAgent: true });
    expect(outcome("um serra tango")).toEqual({ stopAgent: true });
  });
  test("inside a longer message the words are ordinary and the message is sent", () => {
    for (const said of ["please Sierra Tango the build", "Sierra", "Sierra Tango Foxtrot"]) expect(outcome(said)).toEqual(send(said));
  });
  test("a near-silent or phantom message is dropped before any stop", () => {
    expect(outcome("Sierra Tango", new Array(16000).fill(0))).toEqual({ dropped: { heard: "Sierra Tango", reason: "nearSilent" } });
    expect(outcome("thank you")).toEqual({ dropped: { heard: "thank you", reason: "phantom" } });
  });
  test("no stop phrase in use means no stop", () => { expect(outcome("Sierra Tango", speech, null)).toEqual(send("Sierra Tango")); });
  test("the phrase for yes still works and is not a stop", () => { expect(outcome("oscar keelow")).toEqual(send("Oscar Kilo")); });

  test("near misses now stop (Phase18)", () => {
    for (const ok of ["Sierra Tangle", "Sierra Tangos", "sierra, tangle.", "Sierra Tangoh", "Serra Tangle", "Sierra Tanga", "Sierra Tingo", "Sierra Tango"])
      expect([ok, R.stopMatches(ok, "Sierra Tango")]).toEqual([ok, true]);
  });
  test("messages that must not stop", () => {
    for (const no of ["Sierra", "Tango", "Tangle", "Sierra Tango Foxtrot", "stop sierra tango", "Sierra Leone", "Tierra Tango", "the Sierra Tango project",
      "Sierra and Tango", "stop", "", "   ", "Sierra Tango Sierra Tango", "Sierra Tangled Up", "go home", "thank you", "run it", "okay sure",
      "Oscar Kilo", "oskar keelow", "Oscar Kilo.", "yes please", "no thanks", "Sierra Tangerine"])
      expect([no, R.stopMatches(no, "Sierra Tango", null)]).toEqual([no, false]);
  });
  test("a message that is the yes phrase is a yes and never a stop", () => {
    expect(R.stopMatches("Sierra Tangle", "Sierra Tango", "Sierra Tangle")).toBe(false);
    expect(R.stopMatches("sierra tangle.", "Sierra Tango", "Sierra Tangle")).toBe(false);
    expect(R.stopMatches("Sierra Tangel", "Sierra Tango", "Sierra Tangle")).toBe(false);
    expect(R.stopMatches("Oscar Keelow", "Sierra Tango", null)).toBe(false);
    expect(R.stopMatches("Sierra Tango", "Sierra Tango", "Oscar Kilo")).toBe(true);
  });
  test("the looser rule never takes a word of the phrase for yes", () => {
    expect(R.wordMatches("tangle", "tango", ["tangle"])).toBe(false);
    expect(R.wordMatches("tangel", "tango", ["tangle"])).toBe(false);
    expect(R.wordMatches("tangle", "tango", ["kilo"])).toBe(true);
  });
  test("the word rule itself", () => {
    expect(R.wordMatches("serra", "sierra", [])).toBe(true);
    expect(R.wordMatches("tierra", "sierra", [])).toBe(false);
    expect(R.wordMatches("star", "sierra", [])).toBe(false);
    expect(R.wordMatches("tangle", "tango", [])).toBe(true);
    expect(R.wordMatches("tangos", "tango", [])).toBe(true);
    expect(R.wordMatches("tano", "tango", [])).toBe(true);
    expect(R.wordMatches("mango", "tango", [])).toBe(true);
    expect(R.wordMatches("tangled", "tango", [])).toBe(false);
    expect(R.wordMatches("tinsel", "tango", [])).toBe(false);
    expect(R.oneApart("tngl", "tng")).toBe(true);
    expect(R.oneApart("tng", "tngl")).toBe(true);
    expect(R.oneApart("tng", "ng")).toBe(true);
    expect(R.oneApart("tng", "tmg")).toBe(true);
    expect(R.oneApart("tng", "tng")).toBe(false);
    expect(R.oneApart("tng", "tlgs")).toBe(false);
    expect(R.oneApart("", "tng")).toBe(false);
    expect(R.oneApart("", "t")).toBe(true);
  });
  test("the two phrases may not meet by the looser rule either", () => {
    expect(R.stopConflict(null, null)).toBeNull();
    expect(R.stopConflict("Victor Tangle", null)).toEqual({ sharedWord: "tango" });
    expect(R.stopConflict("Victor Tangos", null)).toEqual({ sharedWord: "tango" });
    expect(R.stopConflict("Victor Delta", "Quebec Zulu")).toBeNull();
    expect(R.stopInUse(null, "Victor Tangle")).toBeNull();
    expect(R.stopConflict("tango yankee", null)).toEqual({ sharedWord: "tango" });
    expect(R.stopConflict(null, "Kilo Papa")).toEqual({ sharedWord: "kilo" });
  });
  test("the looser rule is only for the stop phrase, not the yes", () => {
    expect(R.soundsLikePhrase("Oscar Kilos", "Oscar Kilo")).toBe(false);
    expect(R.normaliseKeyword("Oscar Kilos")).toBe("Oscar Kilos");
    expect(R.normaliseKeyword("Oscar Keelow")).toBe("Oscar Kilo");
  });
  test("the whole path stops on a near miss and never on a yes", () => {
    expect(outcome("Sierra Tangle.")).toEqual({ stopAgent: true });
    expect(outcome("oscar keelow")).toEqual(send("Oscar Kilo"));
    expect(outcome("Sierra Tangle please")).not.toEqual({ stopAgent: true });
  });
});

describe("LogicTests: who speaks, the pin, hear calls, records, the note", () => {
  const now = 1_790_000_000_000;
  const devices = (online: string[] = [], offline: string[] = []) => {
    const d: Record<string, R.DeviceInfo> = {};
    for (const id of online) d[id] = { name: id, seen: now - 5000 };
    for (const id of offline) d[id] = { name: id, seen: now - 3_600_000 };
    return d;
  };
  const marks = (m: Partial<R.Marks>): R.Marks => ({ heard: null, from: null, fromAt: null, ...m });
  test("pinned device speaks for every thread", () => {
    const pin = { device: "phone", at: now };
    expect(R.speakingDevice(pin, marks({ from: "mac" }), devices(["phone", "mac"]), now)).toBe("phone");
    expect(R.speakingDevice(pin, null, devices(["phone"]), now)).toBe("phone");
  });
  test("follows the device the thread was last spoken to from", () => {
    expect(R.speakingDevice(null, marks({ from: "mac" }), devices(["phone", "mac"]), now)).toBe("mac");
    expect(R.speakingDevice({ device: null, at: now }, marks({ from: "mac" }), devices(["mac"]), now)).toBe("mac");
  });
  test("nobody speaks with neither pin nor follower, or when it is offline", () => {
    expect(R.speakingDevice(null, null, devices(["phone"]), now)).toBeNull();
    expect(R.speakingDevice(null, marks({ heard: 3 }), devices(["phone"]), now)).toBeNull();
    expect(R.speakingDevice({ device: "phone", at: now }, marks({ from: "mac" }), devices(["mac"], ["phone"]), now)).toBeNull();
    expect(R.speakingDevice(null, marks({ from: "mac" }), devices([], ["mac"]), now)).toBeNull();
    expect(R.speakingDevice(null, marks({ from: "ghost" }), {}, now)).toBeNull();
    expect(R.speakingDevice(null, marks({ from: "mac" }), devices(["mac"]), now)).toBe("mac");
    expect(R.speakingDevice(null, marks({ from: "mac" }), devices(["mac", "phone"]), now) === "phone").toBe(false);
  });
  test("newest pin wins on reconcile", () => {
    const old = { device: "mac", at: 100 }, nw = { device: "phone", at: 200 };
    const r = R.reconcilePins({ a: old, b: nw, c: null });
    expect(r.winner).toEqual(nw); expect(r.toUpdate).toEqual(["a", "c"]);
    expect(R.reconcilePins({ a: nw, b: nw }).toUpdate).toEqual([]);
    expect(R.reconcilePins({ a: null, b: null }).winner).toBeNull();
    const release = { device: null, at: 300 };
    expect(R.reconcilePins({ a: nw, b: release }).winner).toEqual(release);
    const x = { device: "a", at: 5 }, y = { device: "b", at: 5 };
    expect(R.newestPin([x, y])).toEqual(R.newestPin([y, x]));
  });
  test("a message call has only fixed tokens as arguments and the texts on standard input", () => {
    const c = R.hearMessage("t7", "phone-1", "fix the\ntest", true, { heardTail: "he said \"no\"\nthen", unheardLines: 2 }, "/tmp/x/photo.png");
    expect(c.args).toEqual(["--stdin", "--terminal", "t7", "--device", "phone-1", "--typed", "--unheard", "2"]);
    expect(c.input).toBe("words\tfix the test\ninterrupted\the said \"no\" then\nimage\t/tmp/x/photo.png\n");
    const s = R.hearMessage("t7", "d", "go", false, {});
    expect(s.args).toEqual(["--stdin", "--terminal", "t7", "--device", "d"]);
    expect(s.input).toBe("words\tgo\n");
    expect(R.hearMessage("t", "d", "x", false, { unheardLines: 123456 }).args.at(-1)).toBe("9999");
  });
  test("answer, now and stop calls", () => {
    const allow = R.hearAnswer("t7", true, "Bash: ls");
    expect(allow.args).toEqual(["--stdin", "--terminal", "t7", "--answer", "allow"]);
    expect(allow.input).toBe("shown\tBash: ls\n");
    const deny = R.hearAnswer("t7", false, null);
    expect(deny.args).toEqual(["--terminal", "t7", "--answer", "deny"]); expect(deny.input).toBeNull();
    expect(R.hearNow("t7").args).toEqual(["--terminal", "t7", "--now"]);
    expect(R.hearStop("t7").args).toEqual(["--terminal", "t7", "--stop"]);
  });
  test("hear's reply is read by its status word", () => {
    const sent = R.parseHearReply("denied-sent instruction\n")!;
    expect(sent).toEqual({ status: "denied-sent", detail: "instruction" });
    expect(R.replySent(sent)).toBe(true); expect(R.replyDeniedFirst(sent)).toBe(true); expect(R.replyCarriedInstruction(sent)).toBe(true);
    expect(R.replyRefusal(sent)).toBeNull();
    const changed = R.parseHearReply("changed Bash: rm -rf  /tmp/x\n")!;
    expect(changed.detail).toBe("Bash: rm -rf  /tmp/x"); expect(R.replyRefusal(changed)).not.toBeNull();
    expect(R.parseHearReply("command")).toEqual({ status: "command", detail: "" });
    expect(R.replyEntered({ status: "command", detail: "" })).toBe(true);
    expect(R.parseHearReply("")).toBeNull();
    expect(R.replyRefusal({ status: "not-sent", detail: "busy" })).toBe("The agent is working. A command can only be entered while it is not.");
    expect(R.replyDeniedFirst({ status: "denied-not-sent", detail: "blocked-permission" })).toBe(true);
    for (const r of ["empty", "bad-command", "busy", "blocked-question", "blocked-auth", "blocked-permission", "blocked", "blocked-other",
      "no-agent", "no-program", "no-key", "no-slash", "not-blocked", "not-working", "still-working"]) {
      const t = R.hearReason(r);
      expect(t.includes(`(${r})`)).toBe(false); expect(t.endsWith(".")).toBe(true);
    }
  });
  test("heard tail", () => {
    expect(R.heardTail("one two three four five six seven eight nine ten", 4)).toBe("seven eight nine ten");
    expect(R.heardTail("  short  one ")).toBe("short one");
    expect(R.heardTail("   ")).toBeNull();
  });
  test("permission request from a terminal", () => {
    expect(R.requestShown("approve  Bash:   ls  -la")).toBe("Bash: ls -la");
    expect(R.requestShown("approve Bash: " + "x".repeat(600)).length).toBe(400);
    expect(R.requestShown("approve Edit: café\n  über")).toBe("Edit: café über");
  });
  test("parses a record line", () => {
    expect(R.parseRecordLine("41\t1790000000\tagent\t-\t-\thello there")).toEqual({ seq: 41, at: 1_790_000_000, who: "agent", device: null, file: null, words: "hello there" });
    const m = R.parseRecordLine("42\t1790000001\tme\tphone-1\t/home/u/.local/share/herdr-voice/files/t3/42-pic.png\tlook")!;
    expect(m.who).toBe("me"); expect(m.device).toBe("phone-1"); expect(m.file).toBe("/home/u/.local/share/herdr-voice/files/t3/42-pic.png");
  });
  test("parses odd characters", () => {
    const odd = "quote ' \" back\\slash $x `y` ü 日本語 🙂 — ‘smart’ <b>&amp;</b> - ";
    expect(R.parseRecordLine("1\t5\tagent\t-\t-\t" + odd)?.words).toBe(odd);
    expect(R.parseRecordLine("1\t5\tagent\t-\t-\t-")?.words).toBe("-");
    expect(R.parseRecordLine("1\t5\tagent\t-\t-\ta\tb\tc")?.words).toBe("a b c");
    expect(R.parseRecordLine("1\t5\tagent\t-\t-\twin line\r\n")?.words).toBe("win line");
    expect(R.parseRecordLine("1\t5\tagent\t-\t-\t  padded  ")?.words).toBe("  padded  ");
    expect(R.parseRecordLine("1\t5\tme\tdev\t-\t")?.words).toBe("");
  });
  test("refuses broken record lines", () => {
    for (const bad of ["", "garbage", "x\t5\tagent\t-\t-\tw", "1\tx\tagent\t-\t-\tw", "1\t5\trobot\t-\t-\tw", "1\t5\tagent\t-\tw", "1\t5\tagent"])
      expect(R.parseRecordLine(bad)).toBeNull();
    expect(R.parseRecord("1\t5\tagent\t-\t-\ta\nbroken\n2\t6\tme\td\t-\tb\n\n").map(l => l.seq)).toEqual([1, 2]);
  });
  test("every kind parses (Round2Tests)", () => {
    const relayed = R.parseRecordLine("4\t1790000003\tagent\tt7\t-\tfrom another")!;
    expect(R.fromTerminal(relayed)).toBe("t7");
    const me = R.parseRecordLine("3\t1790000002\tme\tphone-1\t-\tmy words")!;
    expect(R.fromTerminal(me)).toBeNull(); expect(R.isAgentLine(me)).toBe(false);
    expect(R.isAgentLine(R.parseRecordLine("2\t1790000001\tannounce\t-\t-\tdone")!)).toBe(true);
    expect(R.parseRecordLine("1\t1\tshout\t-\t-\tx")).toBeNull();
  });
  test("the note keeps unknown fields and never moves heard back", () => {
    const n = R.noteFrom({ v: 1, extra: { keep: true }, threads: { t1: { heard: 9, future: "x", primed: "3" } }, devices: { d: { name: "Phone", seen: 5, os: "ios" } } });
    R.markHeard(n, "t1", 4); expect(R.noteMarks(n, "t1")?.heard).toBe(9);
    R.markHeard(n, "t1", 12); R.markFrom(n, "t1", "d", 7); R.touchDevice(n, "d", "Phone", 99);
    expect(R.noteMarks(n, "t1")).toEqual({ heard: 12, from: "d", fromAt: 7 });
    expect((n.threads as any).t1.primed).toBe("3"); expect(n.extra).toEqual({ keep: true });
    expect((n.threads as any).t1.future).toBe("x"); expect((n.devices as any).d.os).toBe("ios");
    expect(R.noteDevices(n).d).toEqual({ name: "Phone", seen: 99 });
    R.removeThread(n, "t1"); expect(R.noteMarks(n, "t1")).toBeNull();
    R.setNotePin(n, { device: "d", at: 3 }); expect(R.notePin(n)).toEqual({ device: "d", at: 3 });
    R.setNotePin(n, { device: null, at: 4 }); expect(R.notePin(n)).toEqual({ device: null, at: 4 });
    expect(R.noteFrom({ v: 2 }).v).toBe(1); expect(Object.keys(R.noteFrom({ v: 2 }))).toEqual(["v"]);
    expect(R.notePin(R.noteFrom(undefined))).toBeNull();
  });
  test("terminal ids are safe", () => {
    for (const ok of ["t7", "t1b", "a.b-c_d"]) expect(R.isSafeTerminalId(ok)).toBe(true);
    for (const bad of ["", ".", "..", "a/b", "../x", "t 7", "t;rm", "t\n7", "日本", "a".repeat(65)]) expect(R.isSafeTerminalId(bad)).toBe(false);
  });
  test("display name fallbacks", () => {
    expect(R.displayName({ address: "t1", name: "review" })).toBe("review");
    expect(R.displayName({ address: "t1", cwd: "/home/u/proj" })).toBe("proj");
    expect(R.displayName({ address: "t1", title: "Fix the build" })).toBe("Fix the build");
    expect(R.displayName({ address: "t1", title: "claude" })).toBe("t1");
  });
});

describe("CardLogicTests: the request named by Allow", () => {
  test("allow sends the request unchanged but for control characters", () => {
    const request = "approve  Bash: echo \"a\"\techo b\r\n 日本\u001B[0m\u007F  ";
    expect(R.hearAnswer("t7", true, request).input).toBe("shown\tapprove  Bash: echo \"a\" echo b   日本 [0m   \n");
    expect(R.shownLine("a\nb")).toBe("a b");
    expect(R.shownLine("x  y ")).toBe("x  y ");
  });
});

describe("Phase11Tests and Round2Tests: unheard lines", () => {
  const l = (n: number, who: R.Who = "agent"): R.RecordLine => ({ seq: n, at: 1, who, device: null, file: null, words: "x" });
  const seen = Array.from({ length: 40 }, (_, i) => 100 + i).map(n => l(n, n >= 127 && n % 2 === 1 ? "me" : "agent"));
  test("the case from the phone has nothing unheard", () => {
    expect(R.unheardLines(seen, 126).length).toBe(0);
    expect(R.unheardFloor(seen, 126)).toBe(139);
  });
  test("an answer after the latest message is the only unheard line", () => {
    expect(R.unheardLines([...seen, l(140)], 126).map(x => x.seq)).toEqual([140]);
  });
  test("agent lines after the person's latest message are unheard", () => {
    const more = [...seen, l(140), l(141), l(142, "announce")];
    expect(R.unheardLines(more, 126).map(x => x.seq)).toEqual([140, 141, 142]);
    expect(R.unheardLines(more, 141).map(x => x.seq)).toEqual([142]);
  });
  test("with no message of the person the mark alone decides", () => {
    const ls = [1, 2, 3, 4, 5, 6].map(n => l(n));
    expect(R.unheardLines(ls, 4).map(x => x.seq)).toEqual([5, 6]);
    expect(R.unheardLines(ls, null).length).toBe(6);
    expect(R.unheardFloor(ls, null)).toBe(0);
  });
  test("an announcement follows the same rule", () => {
    const ls = [l(1, "announce"), l(2, "me"), l(3, "announce")];
    expect(R.unheardLines(ls, 0).map(x => x.seq)).toEqual([3]);
    expect(R.unheardLines([l(1, "announce")], 0).map(x => x.seq)).toEqual([1]);
  });
  test("sending marks the last line before the message once and never backwards", () => {
    const ls = [l(4), l(5), l(6), l(7, "me")];
    expect(R.markOnSending(ls, 7, 4)).toBe(6);
    expect(R.markOnSending(ls, 7, 6)).toBeNull();
    expect(R.markOnSending(ls, 7, 9)).toBeNull();
    expect(R.markOnSending([l(7, "me")], 7, 0)).toBeNull();
  });
  test("unheard count is the lines above the mark still in the record", () => {
    expect(R.unheardLines([l(3), l(4), l(5)], 5).length).toBe(0);
    expect(R.unheardLines([l(3), l(4), l(5)], 3).length).toBe(2);
    expect(R.unheardLines([l(3), l(4), l(5)], null).length).toBe(3);
    expect(R.unheardLines([l(3), l(4, "me"), l(5, "announce")], 3).length).toBe(1);
    expect(R.unheardLines([l(9)], 20).length).toBe(0);
    expect(R.unheardLines([], 4).length).toBe(0);
  });
});

describe("Round2Tests: speaking rules", () => {
  test("an announcement is spoken in any thread with the name first; a relayed line says From", () => {
    const s = { speakingThread: "t1", muted: false, announcements: true };
    expect(R.decide({ thread: "t2", isAnnouncement: true }, s)).toBe("speakNext");
    expect(R.decide({ thread: "t2", isAnnouncement: false }, s)).toBe("leaveUnheard");
    expect(R.decide({ thread: "t1", isAnnouncement: false }, s)).toBe("speak");
    expect(R.decide({ thread: "t1", isAnnouncement: false }, { ...s, muted: true })).toBe("leaveUnheard");
    expect(R.decide({ thread: "t2", isAnnouncement: true }, { ...s, announcements: false })).toBe("leaveUnheard");
    expect(R.spokenText("done", { isAnnouncement: true, fromTerminal: null }, "speakNext", "build", null)).toBe("build. done");
    expect(R.spokenText("hi", { isAnnouncement: false, fromTerminal: "t9" }, "speak", "x", "review")).toBe("From review. hi");
    expect(R.spokenText("hi", { isAnnouncement: false, fromTerminal: "t9" }, "speak", "x", null)).toBe("From another session. hi");
  });
});

describe("Phase8Tests: what the agent wrote during a turn", () => {
  const box = "─".repeat(40);
  test("the turn's text is what follows the last message line", () => {
    const screen = ["old stuff", "> [voice] first question", "", "old answer", "> [voice; typed] show me the table",
      "  that wraps onto a second line", "", "Results", "", "| a | b |", "|---|---|", "| 1 | 2 |", "", "```", "code", "```"].join("\n");
    expect(R.turnText(screen)).toBe("Results\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```");
  });
  test("the input box at the bottom and the speak command are left out", () => {
    const screen = ["> [voice] go", "", "⏺ Bash(~/.local/share/herdr-voice/say \"done\")", "Built 3 targets", box, "> type here", box].join("\n");
    expect(R.turnText(screen)).toBe("Built 3 targets");
  });
  test("with no message line it is the end of the screen, and nothing gives null", () => {
    expect(R.turnText("line one\nline two\n")).toBe("line one\nline two");
    expect(R.turnText("> [voice] hi\n\n")).toBeNull();
    expect(R.turnText("")).toBeNull();
    const long = Array.from({ length: 100 }, (_, i) => `row ${i + 1}`).join("\n");
    const t = R.turnText(long)!;
    expect(t.split("\n").length).toBe(R.TURN_MAX_LINES);
    expect(t.endsWith("row 100")).toBe(true);
  });
});

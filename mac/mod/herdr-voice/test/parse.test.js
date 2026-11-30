// Run with: bun test/parse.test.js   (or: node test/parse.test.js)
import { readFileSync } from "node:fs";
import { parseRecord, parseLine, describe, baseName, splitAddress, formatTime, MAX_LINES } from "../parse.js";

let passed = 0, failed = 0;
function test(name, fn) {
  try { fn(); passed++; } catch (e) { failed++; console.log("FAIL " + name + ": " + e.message); }
}
function eq(a, b) {
  if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(JSON.stringify(a) + " != " + JSON.stringify(b));
}

const T = "\t";
const row = (seq, who, from, file, words) => [seq, 1700000000 + seq, who, from, file, words].join(T);

test("agent line", () => {
  const l = parseLine(row(1, "agent", "-", "-", "hello"));
  eq([l.seq, l.who, l.from, l.file, l.words], [1, "agent", null, null, "hello"]);
});
test("me line", () => eq(parseLine(row(2, "me", "phone", "-", "hi")).who, "me"));
test("announce line", () => eq(parseLine(row(3, "announce", "-", "-", "done")).who, "announce"));
test("--to line has a from", () => {
  const l = parseLine(row(4, "agent", "t9", "-", "psst"));
  eq(l.from, "t9");
  eq(describe(l, (id) => (id === "t9" ? "builder" : null)).from, "from builder");
  eq(describe(l, () => null).from, "from t9");
  eq(describe(l, () => { throw new Error("x"); }).from, "from t9");
});
test("plain agent line has no from label", () => eq(describe(parseLine(row(1, "agent", "-", "-", "a"))).from, null));
test("person line never shows from", () => eq(describe(parseLine(row(1, "me", "phone", "-", "a"))).from, null));
test("who labels", () => {
  eq(describe(parseLine(row(1, "agent", "-", "-", "a"))).who, "Agent");
  eq(describe(parseLine(row(1, "me", "-", "-", "a"))).who, "You");
  eq(describe(parseLine(row(1, "announce", "-", "-", "a"))).who, "Announcement");
});
test("attached file shows its name", () => {
  const l = parseLine(row(5, "agent", "-", "/data/files/t7/5-shot.png", "look"));
  eq(l.file, "/data/files/t7/5-shot.png");
  eq(describe(l).file, "5-shot.png");
});
test("odd characters survive", () => {
  const w = "ü 日本 \"q\" $x back\\slash <b>&amp;</b> 🙂 ' ` ;";
  eq(parseLine(row(6, "agent", "-", "-", w)).words, w);
});
test("blank line skipped", () => { eq(parseLine(""), null); eq(parseLine("   "), null); });
test("short line skipped", () => eq(parseLine("1" + T + "2" + T + "agent"), null));
test("malformed lines skipped", () => {
  eq(parseLine(["x", "1", "agent", "-", "-", "w"].join(T)), null);
  eq(parseLine(["1", "y", "agent", "-", "-", "w"].join(T)), null);
  eq(parseLine(["1", "2", "robot", "-", "-", "w"].join(T)), null);
  eq(parseLine(["1", "2", "heard", "-", "-", "w"].join(T)), null);
  eq(parseLine(["1", "2", "agent", "-", "-", ""].join(T)), null);
});
test("non-string input never throws", () => {
  eq(parseLine(undefined), null);
  eq(parseRecord(null), []);
  eq(parseRecord(undefined), []);
  eq(parseRecord(42), []);
});
test("extra tabs fold into the words", () => eq(parseLine("1" + T + "2" + T + "me" + T + "-" + T + "-" + T + "a" + T + "b").words, "a b"));
test("CRLF line", () => eq(parseLine(row(1, "agent", "-", "-", "hi") + "\r").words, "hi"));
test("no trailing newline", () => {
  const r = parseRecord(row(1, "agent", "-", "-", "a") + "\n" + row(2, "me", "-", "-", "b"));
  eq(r.map((l) => l.seq), [1, 2]);
});
test("trailing newline", () => eq(parseRecord(row(1, "agent", "-", "-", "a") + "\n").length, 1));
test("zero lines", () => { eq(parseRecord(""), []); eq(parseRecord("\n\n"), []); });
test("bad lines between good ones", () => {
  const t = [row(1, "agent", "-", "-", "a"), "junk", "", row(2, "me", "-", "-", "b")].join("\n");
  eq(parseRecord(t).map((l) => l.seq), [1, 2]);
});
test("more than 200 lines keeps the newest 200, oldest first", () => {
  const rows = [];
  for (let i = 1; i <= 250; i++) rows.push(row(i, "agent", "-", "-", "w" + i));
  const r = parseRecord(rows.join("\n") + "\n");
  eq(r.length, 200);
  eq(MAX_LINES, 200);
  eq([r[0].seq, r[199].seq], [51, 250]);
});
test("exactly 200 lines", () => {
  const rows = [];
  for (let i = 1; i <= 200; i++) rows.push(row(i, "agent", "-", "-", "w"));
  eq(parseRecord(rows.join("\n")).length, 200);
});
test("helpers", () => {
  eq(baseName("/a/b/c.png"), "c.png");
  eq(baseName("c.png"), "c.png");
  eq(baseName(null), "");
  eq(splitAddress("t7"), { machine: null, id: "t7" });
  eq(splitAddress("box/t7"), { machine: "box", id: "t7" });
  eq(splitAddress(null), null);
  eq(splitAddress(""), null);
  eq(/^\d\d:\d\d$/.test(formatTime(1700000000)), true);
  eq(formatTime(NaN), "");
});
test("output of the real say command", () => {
  const r = parseRecord(readFileSync(new URL("./say-output.tsv", import.meta.url), "utf8"));
  eq(r.map((l) => l.who), ["agent", "me", "announce", "agent", "agent"]);
  eq(r[3].from, "t9");
  eq(r[3].words.includes("日本"), true);
  eq(r[4].file, "/data/files/t7/5-shot.png");
  eq(describe(r[4]).file, "5-shot.png");
  eq(r.map((l) => l.seq), [1, 2, 3, 4, 5]);
});

console.log(passed + " passed, " + failed + " failed");
if (failed) process.exit(1);

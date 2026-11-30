// The server's own settings for the rules that need the sound (config.json: guard, stop), the phrase for yes taken from
// the host's config (the one hear names in the standing instruction), and the page itself.
import { afterAll, beforeAll, expect, test } from "bun:test";
import { mkdirSync, writeFileSync } from "node:fs";
import { type Run, api, makeRun, setTerminal, startServer, status, terminal } from "./lib.ts";

let run: Run;
beforeAll(async () => {
  const r = await makeRun("settings");
  mkdirSync(r.localData, { recursive: true });
  writeFileSync(`${r.localData}/config`, "KEEP=50\nDAYS=7\nYES=Tango Yankee\n");
  await setTerminal(r, "local/t7", { name: "build", turn: 1, ...JSON.parse(status("idle")) });
  run = await startServer(r, {}, { guard: false, stop: "Quebec Zulu" });
});
afterAll(() => run?.proc.kill());
const page = () => api(run, "page-settings");
const last = async () => (await terminal(run, "local/t7")).inbox?.at(-1);

test("the page is served at /", async () => {
  const r = await fetch(`${run.base}/`, { tls: { rejectUnauthorized: false } } as any);
  expect(r.headers.get("content-type")).toContain("text/html");
  const html = await r.text();
  for (const bit of ["/api/announcements", "/api/answer", "Allow this", "/api/pin", "x-voice-client"]) expect(html).toContain(bit);
});
test("with the guard off a yes-like word is sent", async () => {
  await page()("/api/say?t=t7&spoken=1", { body: { text: "yeah" } });
  expect((await last()).startsWith("[voice] yeah  (Standing instruction")).toBe(true);
  expect(await last()).toContain('The user says "Tango Yankee" to approve');
});
test("the phrase for yes is the host's, recognised by sound", async () => {
  await page()("/api/say?t=t7&spoken=1", { body: { text: "tango yankey" } });
  expect(await last()).toBe("[voice] Tango Yankee");
  await page()("/api/say?t=t7&spoken=1", { body: { text: "oscar kilo" } });
  expect(await last()).toBe("[voice] oscar kilo");
});
test("the stop phrase is the one set; the default is then ordinary words", async () => {
  await page()("/api/say?t=t7&spoken=1", { body: { text: "Sierra Tango" } });
  expect(await last()).toBe("[voice] Sierra Tango");
  await setTerminal(run, "local/t7", JSON.parse(status("working")));
  const { j } = await page()("/api/say?t=t7&spoken=1", { body: { text: "Quebec Zulu." } });
  expect(j).toMatchObject({ stopAgent: true, stopped: true });
  expect(await last()).toBe("[voice] Sierra Tango");
});

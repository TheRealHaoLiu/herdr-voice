// Pairing needs approval on this machine: a valid code only asks, and only Allow releases the key, once. Two servers in the
// network mode: A on the loopback address with the test hook that asks even for this machine's own requests (so one address
// is enough), and B on one of this computer's real network addresses, to see a request that is not from this machine. B's
// tests are skipped when the computer has no such address.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { readFileSync, statSync } from "node:fs";
import { networkInterfaces } from "node:os";
import { type Run, api, makeRun, startServer, TLS } from "./lib.ts";

const lanIp = Object.values(networkInterfaces()).flat().find(i => i && i.family === "IPv4" && !i.internal)?.address ?? "";
let A: Run, B: Run | null = null, C: Run;

beforeAll(async () => {
  A = await startServer(await makeRun("pairA"), { HERDR_VOICE_MODE: "network", HERDR_VOICE_BIND: "127.0.0.1", HERDR_VOICE_PAIR_APPROVAL: "always", HERDR_VOICE_PAIR_WAIT_MS: "1200" });
  C = await startServer(await makeRun("pairC"), { HERDR_VOICE_MODE: "network", HERDR_VOICE_BIND: "127.0.0.1", HERDR_VOICE_PAIR_APPROVAL: "always", HERDR_VOICE_PAIR_LIFE_MS: "1500", HERDR_VOICE_PAIR_WAIT_MS: "10000" });
  if (lanIp) B = await startServer(await makeRun("pairB"), { HERDR_VOICE_MODE: "network", HERDR_VOICE_BIND: lanIp, HERDR_VOICE_PAIR_WAIT_MS: "1200" });
});
afterAll(() => { A?.proc.kill(); B?.proc.kill(); C?.proc.kill(); });

const post = (base: string, path: string, body: unknown) =>
  fetch(base + path, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body), tls: TLS } as any).then(async r => ({ status: r.status, j: await r.json() as any }));
const code = async (r: Run) => ((await api(r)("/api/pair-code", { method: "POST" })).j.code as string);
const pending = async (r: Run) => (await api(r)("/api/pair-requests")).j.requests as any[];
async function ask(r: Run, name = "Handheld") {
  const p = await post(r.base, "/api/pair", { code: await code(r), name });
  return p;
}

describe("a valid code only asks", () => {
  test("202 with a request id, and no key", async () => {
    const p = await ask(A, "Android phone");
    expect(p.status).toBe(202);
    expect(typeof p.j.request).toBe("string");
    expect(p.j.expires_in).toBe(120);
    expect(p.j.key).toBeUndefined();
    expect(JSON.stringify(p.j)).not.toContain(A.key);
    const list = await pending(A);
    expect(list.find(x => x.id === p.j.request)).toMatchObject({ name: "Android phone", ip: "127.0.0.1" });
    await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: false } });
  });
  test("a wrong or used code is the same 403 as before", async () => {
    expect((await post(A.base, "/api/pair", { code: "nope-nope-nope-nope-nope", name: "x" })).status).toBe(403);
    const c = await code(A);
    expect((await post(A.base, "/api/pair", { code: c })).status).toBe(202);
    const again = await post(A.base, "/api/pair", { code: c });
    expect(again.status).toBe(403);
    expect(again.j.error).toContain("expired or was already used");
  });
  test("the name is cleaned: control characters out, 40 characters at most, a default when empty", async () => {
    const long = await ask(A, "A\u0007B\n" + "x".repeat(80));
    const none = await post(A.base, "/api/pair", { code: await code(A) });
    const list = await pending(A);
    const n = list.find(x => x.id === long.j.request).name as string;
    expect(n.length).toBe(40); expect(n.startsWith("AB")).toBe(true);
    expect(list.find(x => x.id === none.j.request).name).toBe("A device");
    for (const x of list) await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: x.id, allow: false } });
  });
});

describe("the answer", () => {
  test("allow: the wait brings the key, once", async () => {
    const p = await ask(A);
    const waiting = post(A.base, "/api/pair/wait", { request: p.j.request });
    await Bun.sleep(150);
    const a = await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: true } });
    expect(a.status).toBe(200);
    const w = await waiting;
    expect(w.status).toBe(200);
    expect(typeof w.j.key).toBe("string");
    expect(w.j.key).not.toBe(A.key);
    expect(Object.keys(w.j)).toEqual(["key"]);
    const second = await post(A.base, "/api/pair/wait", { request: p.j.request });
    expect(second.status).toBe(403);
    expect(second.j.error).toBe("That pairing request has expired. Scan a new code.");
    expect(A.log()).not.toContain(A.key);
  });
  test("allow before the wait starts: the key is still there, once", async () => {
    const p = await ask(A);
    await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: true } });
    const got = (await post(A.base, "/api/pair/wait", { request: p.j.request })).j;
    expect(typeof got.key).toBe("string"); expect(got.key).not.toBe(A.key);
    expect((await post(A.base, "/api/pair/wait", { request: p.j.request })).status).toBe(403);
  });
  test("deny: the wait is refused in words, and no key", async () => {
    const p = await ask(A);
    const waiting = post(A.base, "/api/pair/wait", { request: p.j.request });
    await Bun.sleep(100);
    await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: false } });
    const w = await waiting;
    expect(w.status).toBe(403);
    expect(w.j).toEqual({ error: "The pairing was refused on the Mac." });
    expect((await pending(A)).find(x => x.id === p.j.request)).toBeUndefined();
  });
  test("nobody answers: the wait times out as pending, and the request still waits", async () => {
    const p = await ask(A);
    const t0 = Date.now();
    const w = await post(A.base, "/api/pair/wait", { request: p.j.request });
    expect(w.j).toEqual({ pending: true });
    expect(Date.now() - t0).toBeGreaterThan(900);
    expect((await pending(A)).some(x => x.id === p.j.request)).toBe(true);
    await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: false } });
  });
  test("an unknown request, and an answer to one that is gone", async () => {
    const w = await post(A.base, "/api/pair/wait", { request: "no-such-request" });
    expect(w.status).toBe(403);
    expect(w.j.error).toBe("That pairing request has expired. Scan a new code.");
    expect((await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: "no-such-request", allow: true } })).status).toBe(404);
  });
  test("the log has one line per request and answer, with no key and no code", async () => {
    const c = await code(A);
    const p = await post(A.base, "/api/pair", { code: c, name: "Logged one" });
    await api(A)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: true } });
    await post(A.base, "/api/pair/wait", { request: p.j.request });
    const log = A.log();
    expect(log).toContain("pairing request: Logged one at 127.0.0.1");
    expect(log).toContain("pairing request allowed: Logged one at 127.0.0.1");
    expect(log).not.toContain(c);
    expect(log).not.toContain(A.key);
  });
});

describe("expiry", () => {
  test("a request unanswered past its life is gone: not listed, the wait says expired, an answer is 404, one log line", async () => {
    const p = await post(C.base, "/api/pair", { code: await code(C), name: "Slow one" });
    expect(p.status).toBe(202);
    const w = await post(C.base, "/api/pair/wait", { request: p.j.request }); // holds until the request runs out
    expect(w.status).toBe(403);
    expect(w.j.error).toBe("That pairing request has expired. Scan a new code.");
    expect((await api(C)("/api/pair-requests")).j.requests).toEqual([]);
    expect((await api(C)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: true } })).status).toBe(404);
    expect(C.log().split("pairing request expired: Slow one at 127.0.0.1").length - 1).toBe(1);
  });
});

describe("the two helper endpoints are for this machine only, and need the key", () => {
  test("no key: 401", async () => {
    expect((await api(A)("/api/pair-requests", { key: "wrong" })).status).toBe(401);
    expect((await api(A)("/api/pair-requests/answer", { method: "POST", key: "wrong", body: { request: "x", allow: true } })).status).toBe(401);
  });
  test.skipIf(!lanIp)("from a network address, even with a device key: 403", async () => {
    const b = B!;
    const mine = (await post(`https://127.0.0.1:${b.port}`, "/api/pair", { code: (await api(b)("/api/pair-code", { method: "POST" })).j.code, name: "Key for 403 test" })).j.key as string;
    const via = (path: string, method = "GET", body?: unknown) => fetch(`https://${lanIp}:${b.port}${path}`, { method, headers: { "x-voice-key": mine, "content-type": "application/json" }, body: body === undefined ? undefined : JSON.stringify(body), tls: TLS } as any);
    expect((await via("/api/pair-requests")).status).toBe(403);
    expect((await via("/api/pair-requests/answer", "POST", { request: "x", allow: true })).status).toBe(403);
    expect((await via("/api/pair-code", "POST")).status).toBe(403);
  });
});

describe("this machine's own page needs no approval", () => {
  test.skipIf(!lanIp)("from the loopback address the key comes at once; from a network address it asks", async () => {
    const b = B!;
    const c1 = (await api(b)("/api/pair-code", { method: "POST" })).j.code as string;
    const local = await post(`https://127.0.0.1:${b.port}`, "/api/pair", { code: c1, name: "Web page" });
    expect(local.status).toBe(200);
    expect(typeof local.j.key).toBe("string"); expect(local.j.key).not.toBe(b.key);
    const c2 = (await api(b)("/api/pair-code", { method: "POST" })).j.code as string;
    const remote = await post(`https://${lanIp}:${b.port}`, "/api/pair", { code: c2, name: "Phone" });
    expect(remote.status).toBe(202);
    expect(remote.j.key).toBeUndefined();
    const list = (await api(b)("/api/pair-requests")).j.requests as any[];
    expect(list.find(x => x.id === remote.j.request)).toMatchObject({ name: "Phone", ip: lanIp });
  });
});

// ---- one key per device -------------------------------------------------------------------------
async function pairDevice(r: Run, name: string): Promise<string> {
  const p = await post(r.base, "/api/pair", { code: await code(r), name });
  await api(r)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: true } });
  return (await post(r.base, "/api/pair/wait", { request: p.j.request })).j.key as string;
}
const listDevices = async (r: Run) => (await api(r)("/api/devices")).j.devices as any[];
const NOT_PAIRED = "This device is not paired with this Mac (or was removed). Pair it again.";

describe("one key per device", () => {
  test("two devices get different keys, both differ from the shared key, and both work", async () => {
    const k1 = await pairDevice(A, "Phone one"), k2 = await pairDevice(A, "Phone two");
    expect(k1).not.toBe(k2); expect(k1).not.toBe(A.key); expect(k2).not.toBe(A.key);
    expect(k1.length).toBeGreaterThanOrEqual(43);
    expect((await api(A)("/api/sessions", { key: k1 })).status).toBe(200);
    expect((await api(A)("/api/sessions", { key: k2 })).status).toBe(200);
  });
  test("removing one device cuts its key off at the next request, the other still works", async () => {
    const k1 = await pairDevice(A, "Goes away"), k2 = await pairDevice(A, "Stays");
    const list = await listDevices(A);
    const gone = list.find(d => d.name === "Goes away");
    expect(Object.keys(gone).sort()).toEqual(["created", "id", "last_seen", "name"]);
    expect((await api(A)("/api/devices/remove", { method: "POST", body: { id: gone.id } })).status).toBe(200);
    const r = await api(A)("/api/sessions", { key: k1 });
    expect(r.status).toBe(401); expect(r.j.error).toBe(NOT_PAIRED);
    expect((await api(A)("/api/sessions", { key: k2 })).status).toBe(200);
    expect((await api(A)("/api/devices/remove", { method: "POST", body: { id: gone.id } })).status).toBe(404);
    expect((await listDevices(A)).some(d => d.id === gone.id)).toBe(false);
  });
  test("devices.json is private, holds hashes, and never the key; the log names the device only", async () => {
    const k = await pairDevice(A, "File check");
    const f = `${A.state}/devices.json`;
    expect(statSync(f).mode & 0o777).toBe(0o600);
    const text = readFileSync(f, "utf8");
    expect(text).not.toContain(k); expect(text).not.toContain(A.key);
    const d = JSON.parse(text).find((x: any) => x.name === "File check");
    expect(Object.keys(d).sort()).toEqual(["created", "hash", "id", "ip_at_pairing", "last_seen", "name"]);
    expect(d.hash).toBe(createHash("sha256").update(k).digest("hex"));
    expect(A.log()).toContain("device added: File check");
    expect(A.log()).not.toContain(k);
  });
  test("a wrong key gets the words", async () => {
    const r = await api(A)("/api/sessions", { key: "wrong" });
    expect(r.status).toBe(401); expect(r.j.error).toBe(NOT_PAIRED);
  });
  test("the device list and removal need the key", async () => {
    expect((await api(A)("/api/devices", { key: "wrong" })).status).toBe(401);
    expect((await api(A)("/api/devices/remove", { method: "POST", key: "wrong", body: { id: "x" } })).status).toBe(401);
  });
  test.skipIf(!lanIp)("from a network address: a device key works, the shared key does not, the device routes are refused", async () => {
    const b = B!;
    const base = `https://${lanIp}:${b.port}`;
    const via = (path: string, key: string, method = "GET", body?: unknown) => fetch(base + path, { method, headers: { "x-voice-key": key, "content-type": "application/json" }, body: body === undefined ? undefined : JSON.stringify(body), tls: TLS } as any);
    const c = (await api(b)("/api/pair-code", { method: "POST" })).j.code as string;
    const p = await post(base, "/api/pair", { code: c, name: "Real phone" });
    await api(b)("/api/pair-requests/answer", { method: "POST", body: { request: p.j.request, allow: true } });
    const key = (await post(base, "/api/pair/wait", { request: p.j.request })).j.key as string;
    expect(key).not.toBe(b.key);
    expect((await via("/api/sessions", key)).status).toBe(200);
    const psk = await via("/api/sessions", b.key);
    expect(psk.status).toBe(401); expect(((await psk.json()) as any).error).toBe(NOT_PAIRED);
    expect((await via("/api/devices", key)).status).toBe(403);
    expect((await via("/api/devices/remove", key, "POST", { id: "x" })).status).toBe(403);
    // cut off from the Mac: the network key stops
    const id = (await listDevices(b)).find(d => d.name === "Real phone").id;
    await api(b)("/api/devices/remove", { method: "POST", body: { id } });
    expect((await via("/api/sessions", key)).status).toBe(401);
  });
  test.skipIf(!lanIp)("the loopback immediate pair mints a device key that works from the network too", async () => {
    const b = B!;
    const c = (await api(b)("/api/pair-code", { method: "POST" })).j.code as string;
    const local = await post(`https://127.0.0.1:${b.port}`, "/api/pair", { code: c, name: "Page on the Mac" });
    expect(local.status).toBe(200);
    const key = local.j.key as string;
    expect(key).not.toBe(b.key);
    expect((await listDevices(b)).some(d => d.name === "Page on the Mac")).toBe(true);
    expect((await fetch(`https://${lanIp}:${b.port}/api/sessions`, { headers: { "x-voice-key": key }, tls: TLS } as any)).status).toBe(200);
  });
});

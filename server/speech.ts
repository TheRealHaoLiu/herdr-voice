// Speech stays out of this process. A worker on the same machine asks for the next job over the loopback-only routes
// (GET /api/speech/next, long poll) and posts the result (POST /api/speech/done): text for a clip, or audio for words.
// A job waits here until then. If no worker has asked for a while there is nobody to do it, and the job fails at once.
import { readFileSync, rmSync, writeFileSync } from "node:fs";

export type Job = { id: string; kind: "stt" | "tts"; wav?: string; text?: string; voice?: string };

export class SpeechJobs {
  private jobs: Job[] = [];
  private waiters = new Set<() => void>();
  private done = new Map<string, { ok: (r: any) => void; fail: (e: Error) => void; timer: ReturnType<typeof setTimeout> }>();
  private seen = 0; // when a worker last asked for work

  workerPresent() { return Date.now() - this.seen <= 40000; }
  run(job: Omit<Job, "id">, ms: number): Promise<any> {
    if (!this.workerPresent()) return Promise.reject(new Error("no speech worker is running"));
    const id = crypto.randomUUID();
    return new Promise((ok, fail) => {
      const timer = setTimeout(() => {
        this.done.delete(id);
        const i = this.jobs.findIndex(j => j.id === id); if (i >= 0) this.jobs.splice(i, 1);
        fail(new Error("speech took too long"));
      }, ms);
      this.done.set(id, { ok, fail, timer });
      this.jobs.push({ id, ...job });
      for (const wake of this.waiters) wake(); this.waiters.clear();
    });
  }
  async next(waitSecs: number): Promise<Job | null> {
    this.seen = Date.now();
    if (!this.jobs.length && waitSecs > 0)
      await new Promise<void>(res => { const t = setTimeout(res, Math.min(waitSecs, 30) * 1000); this.waiters.add(() => { clearTimeout(t); res(); }); });
    this.seen = Date.now();
    return this.jobs.shift() ?? null;
  }
  finish(id: string, result: any): boolean {
    const w = this.done.get(id); if (!w) return false;
    clearTimeout(w.timer); this.done.delete(id); this.seen = Date.now();
    if (typeof result?.error === "string" && result.error) w.fail(new Error(result.error)); else w.ok(result ?? {});
    return true;
  }
}

// An iPhone recording made in pieces can arrive with its header (the ftyp and moov boxes) after the first piece of sound,
// which no decoder accepts. If the clip is a run of MP4 boxes that does not start with the header, move the header first.
export function headerFirst(audio: Uint8Array): Uint8Array {
  const dv = new DataView(audio.buffer, audio.byteOffset, audio.byteLength);
  const type = (i: number) => String.fromCharCode(audio[i + 4], audio[i + 5], audio[i + 6], audio[i + 7]);
  if (audio.length < 16 || type(0) === "ftyp" || !["moof", "mdat", "styp"].includes(type(0))) return audio;
  const head: Uint8Array[] = [], rest: Uint8Array[] = [];
  let i = 0;
  while (i + 8 <= audio.length) {
    const n = dv.getUint32(i);
    if (n < 8 || i + n > audio.length) break;
    (type(i) === "ftyp" || type(i) === "moov" ? head : rest).push(audio.subarray(i, i + n));
    i += n;
  }
  if (!head.length) return audio;
  return new Uint8Array(Buffer.concat([...head, ...rest, audio.subarray(i)]));
}

/** 16-bit PCM WAV: rate, channels and the samples as -1..1 (all channels interleaved); null when it is something else. */
export function readWav(b: Uint8Array): { rate: number; channels: number; samples: Float32Array } | null {
  if (b.length < 44 || String.fromCharCode(...b.subarray(0, 4)) !== "RIFF" || String.fromCharCode(...b.subarray(8, 12)) !== "WAVE") return null;
  const dv = new DataView(b.buffer, b.byteOffset, b.byteLength);
  let i = 12, rate = 0, channels = 0, bits = 0, format = 0;
  while (i + 8 <= b.length) {
    const id = String.fromCharCode(...b.subarray(i, i + 4)), n = dv.getUint32(i + 4, true);
    if (id === "fmt " && n >= 16) { format = dv.getUint16(i + 8, true); channels = dv.getUint16(i + 10, true); rate = dv.getUint32(i + 12, true); bits = dv.getUint16(i + 22, true); }
    if (id === "data") {
      if (format !== 1 || bits !== 16 || !channels || !rate) return null;
      const len = Math.min(n, b.length - i - 8) >> 1;
      const s = new Float32Array(len);
      for (let k = 0; k < len; k++) s[k] = dv.getInt16(i + 8 + k * 2, true) / 32768;
      return { rate, channels, samples: s };
    }
    i += 8 + n + (n & 1);
  }
  return null;
}

export function makeWav(samples: Float32Array, rate = 16000): Uint8Array {
  const out = new Uint8Array(44 + samples.length * 2), dv = new DataView(out.buffer);
  const w = (o: number, s: string) => { for (let k = 0; k < 4; k++) out[o + k] = s.charCodeAt(k); };
  w(0, "RIFF"); dv.setUint32(4, 36 + samples.length * 2, true); w(8, "WAVE"); w(12, "fmt ");
  dv.setUint32(16, 16, true); dv.setUint16(20, 1, true); dv.setUint16(22, 1, true); dv.setUint32(24, rate, true);
  dv.setUint32(28, rate * 2, true); dv.setUint16(32, 2, true); dv.setUint16(34, 16, true); w(36, "data"); dv.setUint32(40, samples.length * 2, true);
  for (let k = 0; k < samples.length; k++) dv.setInt16(44 + k * 2, Math.max(-32768, Math.min(32767, Math.round(samples[k] * 32767))), true);
  return out;
}

/** Any clip as 16 kHz mono WAV and its samples. A 16 kHz mono WAV (the handheld sends one) is taken as it is; anything else
 * goes through ffmpeg, in a temporary folder of the state directory. */
export async function toSpeechWav(audio: Uint8Array, tmpDir: string, ffmpeg: string): Promise<{ wav: Uint8Array; samples: Float32Array }> {
  const w = readWav(audio);
  if (w && w.rate === 16000 && w.channels === 1) return { wav: audio, samples: w.samples };
  const id = crypto.randomUUID(), src = `${tmpDir}/${id}.in`, dst = `${tmpDir}/${id}.wav`;
  writeFileSync(src, headerFirst(audio), { mode: 0o600 });
  try {
    const p = Bun.spawn([ffmpeg, "-loglevel", "error", "-y", "-i", src, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", dst], { stdout: "ignore", stderr: "pipe" });
    const err = await new Response(p.stderr).text();
    if ((await p.exited) !== 0) {
      console.log(`speech-to-text: could not read a ${audio.length}-byte clip: ${err.trim().split("\n")[0]?.slice(0, 160) ?? ""}`);
      throw new Error("could not decode the audio");
    }
    const wav = new Uint8Array(readFileSync(dst));
    const r = readWav(wav);
    if (!r) throw new Error("could not decode the audio");
    return { wav, samples: r.samples };
  } finally { rmSync(src, { force: true }); rmSync(dst, { force: true }); }
}

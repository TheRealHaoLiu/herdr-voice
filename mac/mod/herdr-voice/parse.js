// Pure functions for the herdr-voice thread panel. No Herdr calls here, so the
// tests can run under any JavaScript runtime.
//
// A record line is tab-separated:
//   <seq> <unix seconds> <agent|me|announce> <from or -> <attached file or -> <words>

export const MAX_LINES = 200;
const WHO = { agent: 1, me: 1, announce: 1 };

// The newest `max` valid lines of a record, oldest first. Never throws:
// a blank, short or malformed line is skipped.
export function parseRecord(text, max = MAX_LINES) {
  const out = [];
  if (typeof text !== "string" || text === "") return out;
  const rows = text.split("\n");
  for (let i = 0; i < rows.length; i++) {
    const line = parseLine(rows[i]);
    if (line) out.push(line);
  }
  return out.length > max ? out.slice(out.length - max) : out;
}

export function parseLine(row) {
  if (typeof row !== "string") return null;
  const s = row.endsWith("\r") ? row.slice(0, -1) : row;
  if (s.trim() === "") return null;
  const f = s.split("\t");
  if (f.length < 6) return null;
  if (!/^[0-9]+$/.test(f[0]) || !/^[0-9]+$/.test(f[1])) return null;
  if (!Object.prototype.hasOwnProperty.call(WHO, f[2])) return null;
  const words = f.slice(5).join(" ");
  if (words.trim() === "") return null;
  return {
    seq: Number(f[0]),
    time: Number(f[1]),
    who: f[2],
    from: f[3] === "-" || f[3] === "" ? null : f[3],
    file: f[4] === "-" || f[4] === "" ? null : f[4],
    words,
  };
}

export function baseName(path) {
  if (typeof path !== "string") return "";
  const parts = path.split("/");
  return parts[parts.length - 1] || path;
}

// "machine/t7" -> { machine: "machine", id: "t7" }; "t7" -> { machine: null, id: "t7" }.
export function splitAddress(address) {
  if (typeof address !== "string" || address === "") return null;
  const i = address.lastIndexOf("/");
  if (i < 0) return { machine: null, id: address };
  return { machine: address.slice(0, i), id: address.slice(i + 1) };
}

// HH:MM in the viewer's local time, or "" when the time is unusable.
export function formatTime(seconds) {
  try {
    const d = new Date(seconds * 1000);
    const h = d.getHours(), m = d.getMinutes();
    if (Number.isNaN(h) || Number.isNaN(m)) return "";
    return (h < 10 ? "0" : "") + h + ":" + (m < 10 ? "0" : "") + m;
  } catch (e) {
    return "";
  }
}

// What one line shows. `nameOf(from)` may return a terminal's name for an id.
// kind is the colour class: agent, me or announce.
export function describe(line, nameOf) {
  let who = "Agent";
  if (line.who === "me") who = "You";
  else if (line.who === "announce") who = "Announcement";
  let from = null;
  if (line.who !== "me" && line.from) {
    let name = null;
    try { name = nameOf ? nameOf(line.from) : null; } catch (e) { name = null; }
    from = "from " + (name || line.from);
  }
  return {
    kind: line.who,
    who,
    from,
    time: formatTime(line.time),
    file: line.file ? baseName(line.file) : null,
    words: line.words,
  };
}

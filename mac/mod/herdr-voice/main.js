// herdr-voice thread panel: shows the voice thread of the focused terminal.
// Read only: it never speaks, records, sends or marks anything.

import { View, div } from "gpui-kit";
import { v_flex, h_flex, ScrollHandle } from "gpui-base";
import { focused, terminals, theme, window, home, exec, readTextFile, watchFolder, checking } from "herdr";
import { parseRecord, describe, splitAddress, MAX_LINES } from "./parse.js";

// Where the host keeps its data. The records are in <DATA_DIR>/threads/<terminal id>.tsv.
// Change this line if the data directory is somewhere else.
const DATA_DIR = "~/.local/share/herdr-voice";
const POLL_MS = 4000;

function dataDir(local) {
  if (!DATA_DIR.startsWith("~/")) return DATA_DIR;
  return local ? home() + DATA_DIR.slice(1) : DATA_DIR;
}

export default class VoiceThread extends View {
  init(_props, cx) {
    this.key = null;        // address of the terminal whose thread is loaded
    this.lines = [];
    this.state = "none";    // none | empty | error | ok
    this.error = "";
    this.raw = null;
    this.ticket = 0;        // drops answers that arrive after the focus moved on
    this.watching = false;
    this.remoteExec = {};   // machine -> true when readTextFile could not find the file but exec could
    this.remoteTried = {};
    this.scrollDown = false;
    this.scroll = ScrollHandle.new();
    if (checking()) return;
    cx.timer.every(POLL_MS, (cx) => this.tick(cx));
    this.startWatch(cx);
  }

  tick(cx) {
    let visible = true;
    try { visible = window()?.visible !== false; } catch (e) { visible = true; }
    if (!visible) return;
    const t = this.target();
    if (!t) return;
    if (t.machine) this.load(cx, t.address);
    else if (!this.watching) this.startWatch(cx);
  }

  // The focused terminal as { address, machine, id }, or null.
  target() {
    let f = null;
    try { f = focused(); } catch (e) { return null; }
    const a = f && f.terminal;
    const s = splitAddress(a);
    if (!s || !/^[A-Za-z0-9._-]+$/.test(s.id)) return null;
    return { address: a, machine: s.machine, id: s.id };
  }

  startWatch(cx) {
    if (this.watching) return;
    this.watching = true;
    cx.spawn(async (cx) => {
      try {
        const dir = dataDir(true) + "/threads";
        for (;;) {
          const changed = await watchFolder(dir);
          if (!changed || changed.length === 0) break;   // cancelled or reclaimed
          const t = this.target();
          if (t && !t.machine) this.load(cx, t.address);
        }
      } catch (e) {
        // the folder may not exist yet; the timer tries again
      }
      this.watching = false;
    });
  }

  async fetchRecord(t) {
    const path = dataDir(!t.machine) + "/threads/" + t.id + ".tsv";
    if (t.machine && this.remoteExec[t.machine]) {
      const r = await exec("sh", ["-c", 'cat "$HOME"/.local/share/herdr-voice/threads/"$1".tsv', "sh", t.id], { on: t.machine, timeout: 10000 });
      return r.code === 0 ? r.stdout : null;
    }
    const text = await readTextFile(path, t.machine ? { on: t.machine } : undefined);
    if (text === null && t.machine && !this.remoteTried[t.machine]) {
      // Not sure a "~" path is expanded on a machine: try once with $HOME.
      this.remoteTried[t.machine] = true;
      const r = await exec("sh", ["-c", 'cat "$HOME"/.local/share/herdr-voice/threads/"$1".tsv', "sh", t.id], { on: t.machine, timeout: 10000 });
      if (r.code === 0) { this.remoteExec[t.machine] = true; return r.stdout; }
    }
    return text;
  }

  load(cx, address) {
    const t = this.target();
    if (!t || t.address !== address) return;
    const ticket = ++this.ticket;
    cx.spawn(async (cx) => {
      let text = null, err = "";
      try {
        text = await this.fetchRecord(t);
      } catch (e) {
        err = String((e && e.message) || e);
      }
      if (ticket !== this.ticket) return;
      this.apply(t.address, text, err);
      cx.notify();
    });
  }

  apply(address, text, err) {
    this.key = address;
    if (err) {
      this.state = "error";
      this.error = err;
      return;
    }
    if (this.state !== "loading" && this.state !== "error" && text === this.raw) return;
    this.raw = text;
    this.lines = parseRecord(text, MAX_LINES);
    this.state = this.lines.length ? "ok" : "empty";
    this.error = "";
    this.scrollDown = true;
  }

  nameOf(machine) {
    let all = [];
    try { all = terminals(); } catch (e) { all = []; }
    return (id) => {
      const addr = machine ? machine + "/" + id : id;
      for (const t of all) if (t.address === addr) return t.name || null;
      return null;
    };
  }

  note(t, text) {
    return div().p(14).text_size(13).text_color(t.muted).child(text);
  }

  row(t, d, i) {
    const color = d.kind === "me" ? t.accent : d.kind === "announce" ? t.blocked : t.working;
    const me = d.kind === "me";
    const head = h_flex().gap(6).items_center().text_size(11)
      .child(div().font_semibold().text_color(color).child(d.who))
      .when(d.from, (el) => el.child(div().text_color(t.muted).truncate().child(d.from)))
      .child(div().flex_1())
      .child(div().text_color(t.dim).child(d.time));
    return v_flex().id("vt-" + i).gap(3).px(10).py(7).rounded(6)
      .border_l(3).border_color(color)
      .bg(me ? t.raised : t.surface)
      .ml(me ? 18 : 0).mr(me ? 0 : 18)
      .child(head)
      .child(div().text_size(13).text_color(t.foreground).child(d.words))
      .when(d.file, (el) => el.child(div().text_size(11).text_color(t.muted).truncate().child("file: " + d.file)));
  }

  render(cx) {
    const t = theme();
    const root = v_flex().size_full().bg(t.surface);
    const target = this.target();
    if (!target) {
      this.key = null;
      this.ticket++;
      return root.child(this.note(t, "No terminal has the focus."));
    }
    if (target.address !== this.key && !checking()) {
      // The focus moved: show nothing stale, then read the new record.
      this.key = target.address;
      this.raw = null;
      this.lines = [];
      this.state = "loading";
      this.load(cx, target.address);
    }
    if (this.state === "loading") return root.child(this.note(t, "Reading the thread..."));
    if (this.state === "error") {
      return root.child(this.note(t, "The thread cannot be read: " + this.error));
    }
    if (this.state === "empty" || this.state === "none") {
      return root.child(this.note(t, "This terminal has no thread yet."));
    }
    const nameOf = this.nameOf(target.machine);
    const rows = this.lines.map((l, i) => this.row(t, describe(l, nameOf), i));
    const list = v_flex().id("vt-list").flex_1().min_h(0).gap(6).p(8)
      .overflow_y_scrollbar().track_scroll(this.scroll).children(rows);
    if (this.scrollDown) {
      this.scrollDown = false;
      try { this.scroll.scroll_to_item(rows.length - 1); } catch (e) { /* not fatal */ }
    }
    return root.child(list);
  }
}

import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// The host files and the voice hook, against the real host commands in a scratch folder (`TestBed`) and the `hc` stub.
final class HostUpkeepTests: XCTestCase {
    /// The repository's host files, as the bundle carries them.
    static func repoFiles() throws -> [HostFile] {
        let r = TestBed.repo
        var out: [HostFile] = []
        for (n, m) in [("say", "700"), ("hear", "700"), ("hooks", "700"), ("instruction", "600")] {
            out.append(HostFile(path: n, data: try Data(contentsOf: r.appendingPathComponent("host/\(n)")), mode: m))
        }
        for n in ["claude-code", "codex", "opencode"] {
            out.append(HostFile(path: "programs/\(n)", data: try Data(contentsOf: r.appendingPathComponent("programs/\(n)")), mode: "600"))
        }
        return out
    }

    func make(_ bed: TestBed, interval: Double = 600) throws -> HostUpkeep {
        let runner = bed.runner
        return HostUpkeep(runnerFor: { _ in runner }, files: try Self.repoFiles(), localDataDir: bed.data.path, interval: interval)
    }
    func t7() -> TerminalAddress { TerminalAddress(machine: nil, terminal: "t7")! }
    func gets(_ bed: TestBed) -> Int { bed.calls().filter { $0.sub == "get" }.count }
    func text(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "" }

    func testTheFilesArePlacedAndAMissingHookIsFound() async throws {
        let bed = try TestBed()
        try bed.status("idle")
        let claude = bed.home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let up = try make(bed)
        await up.look(t7())
        for f in ["say", "hear", "hooks", "instruction", "programs/claude-code"] {
            XCTAssertEqual(text(bed.data.appendingPathComponent(f)), text(TestBed.repo.appendingPathComponent(f.hasPrefix("programs/") ? f : "host/" + f)), f)
        }
        let mode = try FileManager.default.attributesOfItem(atPath: bed.data.appendingPathComponent("hooks").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bed.data.appendingPathComponent("config").path), "config is not the helper's")
        let f = try XCTUnwrap(up.findings.first)
        XCTAssertEqual(f.state, "missing"); XCTAssertEqual(f.program, "claude-code"); XCTAssertEqual(f.from, "default")
        XCTAssertEqual(f.file, claude.appendingPathComponent("settings.json").path)
        XCTAssertTrue(f.menuLine.hasPrefix("Voice hook missing: "), f.menuLine)
        XCTAssertTrue(f.menuLine.hasSuffix("(Claude Code)"))
    }

    func testFixShowsTheChangeFirstAndWritesOnlyWhenAsked() async throws {
        let bed = try TestBed()
        try bed.status("idle")
        let claude = bed.home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let settings = claude.appendingPathComponent("settings.json")
        try Data(#"{"model":"opus","hooks":{"PostCompact":[{"matcher":"manual|auto","hooks":[{"type":"command","command":"~/.local/share/herdr-voice/say --forgot"}]}]}}"#.utf8).write(to: settings)
        let before = text(settings)
        let up = try make(bed)
        await up.look(t7())
        let f = try XCTUnwrap(up.findings.first)
        XCTAssertEqual(f.state, "old")
        XCTAssertTrue(f.menuLine.hasPrefix("Voice hook out of date: "))
        let diff = try await up.diff(f)
        XCTAssertTrue(diff.contains("^(startup|clear|compact)$"), diff)
        XCTAssertEqual(text(settings), before, "the diff writes nothing")
        let line = try await up.fix(f)
        XCTAssertTrue(line.hasPrefix("fixed claude-code \(settings.path) "), line)
        XCTAssertTrue(up.findings.isEmpty)
        XCTAssertTrue(text(settings).contains("\(bed.data.path)/say --forgot"))
        XCTAssertTrue(text(settings).contains("\"model\": \"opus\""))
        await up.look(t7())   // looked at again after a fix
        XCTAssertTrue(up.findings.isEmpty)
    }

    func testLookingIsDueOnlyOnceInAnInterval() async throws {
        let bed = try TestBed()
        try bed.status("idle")
        let up = try make(bed)
        await up.look(t7())
        let n = gets(bed)
        XCTAssertEqual(n, 1)
        await up.look(t7())
        XCTAssertEqual(gets(bed), n, "not due again within the interval")
        await up.look(TerminalAddress(machine: nil, terminal: "t8")!)
        XCTAssertEqual(gets(bed), n + 1, "another terminal has its own")
        let often = try make(bed, interval: 0)
        await often.look(t7()); await often.look(t7())
        XCTAssertEqual(gets(bed), n + 3)
    }

    func testOnlyWhatDiffersIsWritten() async throws {
        let bed = try TestBed()
        try bed.status("idle")
        let up = try make(bed, interval: 0)
        await up.look(t7())
        let hear = bed.data.appendingPathComponent("hear"), say = bed.data.appendingPathComponent("say")
        let sayDate = try FileManager.default.attributesOfItem(atPath: say.path)[.modificationDate] as? Date
        try Data("#!/bin/sh\nexit 9\n".utf8).write(to: hear)
        try bed.config("KEEP=7\n")
        try await Task.sleep(nanoseconds: 1_100_000_000)
        await up.look(t7())
        XCTAssertEqual(text(hear), text(TestBed.repo.appendingPathComponent("host/hear")), "a changed file is put back")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: say.path)[.modificationDate] as? Date, sayDate, "an unchanged one is left")
        XCTAssertEqual(text(bed.data.appendingPathComponent("config")), "KEEP=7\n")
    }

    func testPutOffAndNothingToDo() async throws {
        let bed = try TestBed()
        try bed.status("idle")
        try FileManager.default.createDirectory(at: bed.home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let up = try make(bed, interval: 0)
        await up.look(t7())
        let f = try XCTUnwrap(up.findings.first)
        up.dismiss(f)
        XCTAssertTrue(up.findings.isEmpty)
        await up.look(t7())
        XCTAssertTrue(up.findings.isEmpty, "the same state stays put off")
        try bed.status("idle", app: "opencode")
        await up.look(t7())
        XCTAssertTrue(up.findings.isEmpty, "a program with no hook needs nothing")
    }

    func testParse() {
        let a = t7()
        XCTAssertEqual(HookFinding.parse("missing codex /Users/x/.codex-work/hooks.json env", address: a),
                       HookFinding(address: a, state: "missing", program: "codex", file: "/Users/x/.codex-work/hooks.json", from: "env"))
        XCTAssertEqual(HookFinding.parse("old claude-code /Users/x/My Settings/settings.json default", address: a)?.file,
                       "/Users/x/My Settings/settings.json")
        XCTAssertNil(HookFinding.parse("ok claude-code /x/settings.json env", address: a))
        XCTAssertNil(HookFinding.parse("no-hooks opencode", address: a))
        XCTAssertNil(HookFinding.parse("missing ../x relative env", address: a))
        XCTAssertEqual(HookFinding.short("/Users/haoli/.claude-work/settings.json"), "~/.claude-work/settings.json")
        XCTAssertEqual(HookFinding.short("/home/pi/.codex/hooks.json"), "~/.codex/hooks.json")
        let remote = HookFinding(address: TerminalAddress(machine: "gaming01", terminal: "t1")!, state: "missing",
                                 program: "codex", file: "/home/x/.codex/hooks.json", from: "default")
        XCTAssertEqual(remote.menuLine, "Voice hook missing on gaming01: ~/.codex/hooks.json (Codex)")
    }

    func testTheStatusLine() async throws {
        let bed = try TestBed()
        try bed.status("idle")
        let up = try make(bed)
        XCTAssertNil(up.statusLine(for: t7()), "nothing before a look")
        try FileManager.default.createDirectory(at: bed.home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        await up.look(t7())
        XCTAssertTrue(up.statusLine(for: t7())?.hasPrefix("Voice hook of t7: missing in ") ?? false, up.statusLine(for: t7()) ?? "nil")
        try await up.fix(try XCTUnwrap(up.findings.first))
        XCTAssertTrue(up.statusLine(for: t7())?.hasPrefix("Voice hook of t7: in place in ") ?? false)
        XCTAssertTrue(up.statusLine(for: t7())?.hasSuffix("settings.json (Claude Code)") ?? false)
        XCTAssertEqual(up.statusLine(for: TerminalAddress(machine: nil, terminal: "t9")!), up.statusLine(for: t7()),
                       "a terminal not looked at yet shows the last one looked at")
        let a = t7()
        XCTAssertEqual(HookFinding.statusWords("ok codex /Users/x/.codex-work/hooks.json env", address: a),
                       "Voice hook of t7: in place in ~/.codex-work/hooks.json (Codex)")
        XCTAssertEqual(HookFinding.statusWords("no-hooks opencode", address: a), "Voice hook of t7: none for opencode")
        XCTAssertEqual(HookFinding.statusWords("no-config claude-code /x/.claude default", address: a),
                       "Voice hook of t7: Claude Code has no settings folder")
        let items = PanelMenu.items(muted: false, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "m", serverSpeech: "s",
                                    notice: nil, hookStatus: "Voice hook of t7: in place")
        XCTAssertTrue(items.contains(.info("Voice hook of t7: in place")))
        let both = PanelMenu.items(muted: false, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "m", serverSpeech: "s",
                                   notice: nil, hook: "Voice hook missing: x", hookStatus: "Voice hook of t7: in place")
        XCTAssertFalse(both.contains(.info("Voice hook of t7: in place")), "a hook that needs the person comes first")
    }

    func testTheMenuShowsTheHookWithItsFixItem() {
        let items = PanelMenu.items(muted: false, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "m", serverSpeech: "s",
                                    notice: nil, hook: "Voice hook missing: ~/.claude/settings.json (Claude Code)")
        let i = items.firstIndex(of: .info("Voice hook missing: ~/.claude/settings.json (Claude Code)"))
        XCTAssertNotNil(i)
        XCTAssertEqual(items[i! + 1], .action(PanelMenu.fixHookTitle, .fixHook))
        let none = PanelMenu.items(muted: false, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "m", serverSpeech: "s", notice: nil)
        XCTAssertFalse(none.contains(.action(PanelMenu.fixHookTitle, .fixHook)))
    }
}

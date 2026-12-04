import Foundation

/// One file the helper keeps in a machine's herdr-voice folder: its path inside the folder, its bytes, its mode.
public struct HostFile: Equatable, Sendable {
    public var path: String
    public var data: Data
    public var mode: String
    public init(path: String, data: Data, mode: String) { self.path = path; self.data = data; self.mode = mode }

    /// The host commands and program descriptions the bundle carries (`server-kit/host`, `server-kit/programs`), with
    /// the modes `host/install` gives. Empty when the build carries no kit.
    public static func bundled(kit: ServerKit?) -> [HostFile] {
        guard let kit else { return [] }
        var out: [HostFile] = []
        for (name, mode) in [("say", "700"), ("hear", "700"), ("hooks", "700"), ("instruction", "600")] {
            if let d = try? Data(contentsOf: kit.root.appendingPathComponent("host/\(name)")) { out.append(HostFile(path: name, data: d, mode: mode)) }
        }
        let programs = kit.root.appendingPathComponent("programs", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: programs.path)) ?? []
        for n in names.sorted() where !n.hasPrefix(".") && n != "README.md" && TerminalAddress.isSafeName(n) {
            if let d = try? Data(contentsOf: programs.appendingPathComponent(n)) { out.append(HostFile(path: "programs/\(n)", data: d, mode: "600")) }
        }
        return out
    }
}

/// What `hooks --terminal` said about the program in one terminal, when it needs the person: its hook is missing or old.
public struct HookFinding: Equatable, Sendable {
    public var address: TerminalAddress
    /// `missing` or `old`.
    public var state: String
    public var program: String
    /// The settings file, on that machine.
    public var file: String
    /// How the folder was found: `env`, `default` or `given`.
    public var from: String

    public init(address: TerminalAddress, state: String, program: String, file: String, from: String) {
        self.address = address; self.state = state; self.program = program; self.file = file; self.from = from
    }

    /// The menu's line: "Voice hook missing: ~/.claude-work/settings.json (Claude Code)", with the machine when it is not
    /// this Mac.
    public var menuLine: String {
        let what = state == "old" ? "Voice hook out of date" : "Voice hook missing"
        let on = address.machine.map { " on \($0)" } ?? ""
        return "\(what)\(on): \(Self.short(file)) (\(Self.programName(program)))"
    }

    static func programName(_ p: String) -> String {
        switch p { case "claude-code": return "Claude Code"; case "codex": return "Codex"; default: return p }
    }
    /// The path with the home folder as `~` (any `/Users/<name>` or `/home/<name>` prefix).
    static func short(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 3, parts[0].isEmpty, parts[1] == "Users" || parts[1] == "home" {
            return "~/" + parts[3...].joined(separator: "/")
        }
        return path
    }

    /// The status line for what `hooks --check` printed: "Voice hook of t13x: in place in ~/.codex-work/hooks.json (Codex)".
    public static func statusWords(_ line: String, address: TerminalAddress) -> String {
        let w = line.split(separator: " ").map(String.init)
        let who = "Voice hook of \(address)"
        guard let state = w.first else { return "\(who): not known" }
        if state == "ok" || state == "missing" || state == "old", w.count >= 4 {
            let file = short(w[2..<(w.count - 1)].joined(separator: " ")), prog = programName(w[1])
            switch state {
            case "ok": return "\(who): in place in \(file) (\(prog))"
            case "old": return "\(who): out of date in \(file) (\(prog))"
            default: return "\(who): missing in \(file) (\(prog))"
            }
        }
        switch state {
        case "no-config": return "\(who): \(w.count > 1 ? programName(w[1]) : "its program") has no settings folder"
        case "no-hooks": return "\(who): none for \(w.count > 1 ? programName(w[1]) : "its program")"
        case "no-agent": return "\(who): no agent there"
        default: return "\(who): not known"
        }
    }

    /// Reads the line `hooks --check` prints; nil unless it is `missing` or `old`.
    public static func parse(_ line: String, address: TerminalAddress) -> HookFinding? {
        let w = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sp = w.firstIndex(of: " ") else { return nil }
        let state = String(w[..<sp])
        guard state == "missing" || state == "old" else { return nil }
        // <state> <program> <file> <from>: the file may hold spaces, the program and <from> do not
        let rest = w[w.index(after: sp)...]
        guard let p = rest.firstIndex(of: " "), let f = rest.lastIndex(of: " "), p < f else { return nil }
        let program = String(rest[..<p]), file = String(rest[rest.index(after: p)..<f]), from = String(rest[rest.index(after: f)...])
        guard TerminalAddress.isSafeName(program), file.hasPrefix("/") else { return nil }
        return HookFinding(address: address, state: state, program: program, file: file, from: from)
    }
}

/// Keeps the host side in order for the agents the person talks to, off the path of what they say:
/// the host commands in the machine's herdr-voice folder (only what differs is written; `config` is never touched), and
/// the hook in the settings of the program in that terminal (`hooks --terminal`). Each machine's files are looked at
/// once every `interval` seconds at most, and each terminal's hook as often. A hook that is missing or out of date
/// becomes a finding for the menu; nothing is written to a program's settings unless `fix` is called.
public final class HostUpkeep: @unchecked Sendable {
    public typealias RunnerFor = @Sendable (_ machine: String?) -> CommandRunner

    private let runnerFor: RunnerFor
    private let files: [HostFile]
    private let localDataDir: String?
    private let interval: Double
    private let now: @Sendable () -> Date
    private let state = Locked(State())
    public var log: @Sendable (String) -> Void = { _ in }
    /// Called on the main queue when `findings` changed.
    public var onChange: @Sendable () -> Void = {}

    struct State {
        var dirs: [String: String] = [:]          // machine ("" for this Mac) -> its herdr-voice folder
        var installed: [String: Date] = [:]       // machine -> last time the files were looked at
        var checked: [String: Date] = [:]         // address -> last time its hook was looked at
        var running: Set<String> = []             // addresses being looked at now
        var findings: [String: HookFinding] = [:] // address -> what needs the person
        var results: [String: String] = [:]       // address -> the last line hooks printed for it
        var last: String?                         // the address looked at last
        var dismissed: Set<String> = []           // "<address> <file> <state>" the person put off
    }

    public init(runnerFor: @escaping RunnerFor, files: [HostFile], localDataDir: String? = nil, interval: Double = 600,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.runnerFor = runnerFor; self.files = files; self.localDataDir = localDataDir; self.interval = interval; self.now = now
    }

    /// What needs the person now, by terminal; put-off ones are left out.
    public var findings: [HookFinding] {
        state.with { s in s.findings.values.filter { !s.dismissed.contains(Self.key($0)) } }
            .sorted { $0.address.description < $1.address.description }
    }

    static func key(_ f: HookFinding) -> String { "\(f.address) \(f.file) \(f.state)" }

    /// The finding for that terminal when there is one (and it is not put off), else the first one.
    public func finding(preferring address: TerminalAddress?) -> HookFinding? {
        let all = findings
        return all.first { $0.address == address } ?? all.first
    }

    /// The menu's status line for that terminal's hook, as last looked at (else for the terminal looked at last); nil
    /// before any look. A hook that needs the person is `HookFinding.menuLine` instead.
    public func statusLine(for address: TerminalAddress?) -> String? {
        let (line, key) = state.with { s -> (String?, String?) in
            if let a = address?.description, let l = s.results[a] { return (l, a) }
            if let a = s.last { return (s.results[a], a) }
            return (nil, nil)
        }
        guard let line, let key, let address = TerminalAddress(key) else { return nil }
        return HookFinding.statusWords(line, address: address)
    }

    /// The person started talking to the agent at `address`: look at its machine and its hook in the background, when due.
    public func talkedTo(_ address: TerminalAddress) {
        Task.detached { [self] in await self.look(address) }
    }

    /// Looks at the machine's files and the terminal's hook, each when due. Returns when done (the tests wait on it).
    public func look(_ address: TerminalAddress) async {
        let a = address.description, m = address.machine ?? ""
        let t = now()
        let (doInstall, doCheck) = state.with { s -> (Bool, Bool) in
            guard !s.running.contains(a) else { return (false, false) }
            let i = s.installed[m].map { t.timeIntervalSince($0) >= interval } ?? true
            let c = s.checked[a].map { t.timeIntervalSince($0) >= interval } ?? true
            if i || c { s.running.insert(a) }
            return (i, c)
        }
        guard doInstall || doCheck else { return }
        defer { _ = state.with { $0.running.remove(a) } }
        let runner = runnerFor(address.machine)
        let place = address.machine ?? "this Mac"
        guard let dir = await dataDir(m, runner) else { log("upkeep: no herdr-voice folder on \(place)"); return }
        if doInstall {
            do {
                let n = try await install(dir: dir, runner: runner)
                state.with { $0.installed[m] = t }
                log(n == 0 ? "upkeep: host files on \(place) are current" : "upkeep: placed \(n) host file\(n == 1 ? "" : "s") on \(place)")
            } catch { log("upkeep: could not place the host files on \(place): \(error)") }
        }
        if doCheck {
            do {
                let r = try await runner.run(["\(dir)/hooks", "--terminal", address.terminal, "--check"], input: nil, timeout: 30)
                let line = r.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                guard r.ok else {
                    log("upkeep: hooks for \(a) ended with status \(r.code.map(String.init) ?? "none") \(line)"); return
                }
                state.with { $0.checked[a] = t; $0.results[a] = line; $0.last = a }
                log("upkeep: hook of \(a): \(line)")
                let found = HookFinding.parse(line, address: address)
                let changed = state.with { s -> Bool in
                    let before = s.findings[a]
                    if let found { s.findings[a] = found } else { s.findings[a] = nil }
                    return before != found
                }
                _ = changed
                notify()
            } catch { log("upkeep: could not check the hook of \(a): \(error)") }
        }
    }

    /// What `fix` would change, as a unified diff of the settings file.
    public func diff(_ f: HookFinding) async throws -> String {
        try await hooks(f, "--diff").text
    }

    /// Puts the hook in place for that terminal's program; returns the line `hooks` printed. The finding goes.
    @discardableResult
    public func fix(_ f: HookFinding) async throws -> String {
        let r = try await hooks(f, "--fix")
        let line = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        log("upkeep: fix \(f.address) \(f.file): \(line)")
        _ = state.with { s in
            s.findings.removeValue(forKey: f.address.description); s.checked[f.address.description] = nil
            if line.hasPrefix("fixed ") || line.hasPrefix("unchanged ") { s.results[f.address.description] = "ok \(f.program) \(f.file) \(f.from)" }
        }
        notify()
        return line
    }

    /// The person put this one off: it is not shown again until the file's state changes.
    public func dismiss(_ f: HookFinding) {
        _ = state.with { $0.dismissed.insert(Self.key(f)) }
        log("upkeep: put off \(f.address) \(f.file) (\(f.state))")
        notify()
    }

    private func hooks(_ f: HookFinding, _ act: String) async throws -> CommandResult {
        let runner = runnerFor(f.address.machine)
        guard let dir = await dataDir(f.address.machine ?? "", runner) else { throw CommandError("no herdr-voice folder there") }
        let r = try await runner.run(["\(dir)/hooks", "--terminal", f.address.terminal, act], input: nil, timeout: 30)
        guard r.ok else {
            let why = r.errorText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            throw CommandError(why.isEmpty ? "hooks ended with status \(r.code.map(String.init) ?? "none")" : why)
        }
        return r
    }

    private func notify() { let cb = onChange; DispatchQueue.main.async { cb() } }

    private func dataDir(_ m: String, _ runner: CommandRunner) async -> String? {
        if let d = state.get().dirs[m] { return d }
        if m.isEmpty, let localDataDir { state.with { $0.dirs[m] = localDataDir }; return localDataDir }
        guard let r = try? await runner.run(["sh", "-c", #"printf %s "$HOME/.local/share/herdr-voice""#], input: nil, timeout: 20),
              r.ok else { return nil }
        let p = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.hasPrefix("/") else { return nil }
        state.with { $0.dirs[m] = p }
        return p
    }

    /// Writes the files that differ; returns how many were written.
    private func install(dir: String, runner: CommandRunner) async throws -> Int {
        guard !files.isEmpty else { return 0 }
        let mk = try await runner.run(["sh", "-c", #"mkdir -p -m 700 "$1" "$1/threads" "$1/programs""#, "sh", dir], input: nil, timeout: 20)
        guard mk.ok else { throw CommandError("could not make \(dir)") }
        var written = 0
        for f in files {
            let path = "\(dir)/\(f.path)"
            let cur = try await runner.run(["sh", "-c", #"cat "$1" 2>/dev/null; exit 0"#, "sh", path], input: nil, timeout: 20)
            if cur.ok, cur.stdout == f.data { continue }
            let w = try await runner.run(["sh", "-c", #"umask 077; cat > "$1.new.$$" && chmod "$2" "$1.new.$$" && mv "$1.new.$$" "$1""#,
                                          "sh", path, f.mode], input: f.data, timeout: 30)
            guard w.ok else { throw CommandError("could not write \(path)") }
            written += 1
        }
        return written
    }
}

/// The words of the Fix the Voice Hook window.
public enum HookWords {
    public static let apply = "Apply"
    public static let notNow = "Not Now"
    public static func detail(_ f: HookFinding) -> String {
        let place = f.address.machine.map { "on \($0)" } ?? "on this Mac"
        return "\(HookFinding.programName(f.program)) in \(f.address.terminal) \(place) reads \(f.file)"
            + (f.from == "env" ? " (named by its environment)" : "") + ". Without the hook, a new session, /clear or a "
            + "compaction leaves the agent without the voice instruction. Apply changes only the voice hook and keeps a copy "
            + "of the file beside it." + (f.program == "codex" ? " Codex asks you to trust the hook when it next starts." : "")
    }
    public static func done(_ f: HookFinding) -> String {
        "The voice hook is in place in \(HookFinding.short(f.file))." + (f.program == "codex" ? " Codex asks you to trust it when it next starts." : "")
    }
}

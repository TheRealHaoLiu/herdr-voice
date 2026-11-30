import Foundation

public enum VoiceHostError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case badTerminalId(String)
    case badPath(String)
    case remote(String)
    case missingResource
    public var errorDescription: String? { description }
    public var description: String {
        switch self {
        case .badTerminalId(let t): return "That is not a session this app can use (\(t))."
        case .badPath(let p): return "The app will not touch a path outside its own folder (\(p))."
        case .remote(let m): return PlainError.sentence("The machine reported: \(m)")
        case .missingResource: return "The speak command is missing from the app."
        }
    }
}

/// Single-quotes a string for a POSIX shell.
func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Valid terminal ids are what herdr-core hands out (`t7`); anything else never reaches a shell or a path.
func isSafeTerminalId(_ id: String) -> Bool {
    !id.isEmpty && id != "." && id != ".." && id.utf8.count <= 64
        && id.unicodeScalars.allSatisfy { ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
}

/// The files under `~/.local/share/herdr-voice/` on one machine, reached through herdr-core's own
/// calls (`machine.exec`, `file.write`, `file.read`).
public actor VoiceHost {
    public let api: HerdrAPI
    private var resolvedDir: String?

    public init(api: HerdrAPI) { self.api = api }

    /// The speak command as shipped with the app (a single copy: `host/say`).
    public static func sayScript() throws -> Data { try resource("say") }

    /// The guided tour's script, as shipped with the app (a single copy: `ios/tour.md`).
    public static func tourScript() throws -> Data { try resource("tour.md") }
    public func tourPath() async throws -> String { try await dataDir() + "/tour.md" }

    /// A file of the app's resource bundle, by its name there.
    static func resource(_ name: String) throws -> Data {
        guard let base = Bundle.module.resourceURL, let d = try? Data(contentsOf: base.appendingPathComponent(name))
        else { throw VoiceHostError.missingResource }
        return d
    }

    /// The program descriptions as shipped with the app (`programs/`), without its README.
    public static func programFiles() throws -> [(name: String, data: Data)] {
        guard let dir = Bundle.module.resourceURL?.appendingPathComponent("programs"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { throw VoiceHostError.missingResource }
        return try names.filter { !$0.hasPrefix(".") && $0 != "README.md" && isSafeTerminalId($0) }.sorted().map { n in
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(n)) else { throw VoiceHostError.missingResource }
            return (n, d)
        }
    }

    /// Everything the app installs in its folder on a machine: the path inside the folder, the bytes, the mode.
    /// The modes are those `host/install` gives.
    public static func installedFiles() throws -> [(path: String, data: Data, mode: String)] {
        var out: [(path: String, data: Data, mode: String)] = [
            ("say", try sayScript(), "700"), ("hear", try resource("hear"), "700"), ("instruction", try resource("instruction"), "600"),
        ]
        for p in try programFiles() { out.append(("programs/" + p.name, p.data, "600")) }
        out.append(("tour.md", try tourScript(), "644"))
        return out
    }

    /// What `config` holds: the retention and the phrase for yes (`YES`, which `hear` puts in the standing instruction).
    public static func configText(retention: Retention, yes: String?) -> String {
        let phrase = VoiceGuard.resolvePhrase(yes).split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        return retention.configText + "YES=\(phrase)\n"
    }

    /// The machine's home folder, absolute.
    public func home() async throws -> String {
        let r = try await api.exec(line: #"printf %s "$HOME""#)
        let p = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.ok, p.hasPrefix("/") else { throw VoiceHostError.remote("could not find the home folder") }
        return p
    }

    /// A typed folder as an absolute path, when it exists on the machine and is a folder.
    public func checkFolder(_ typed: String) async throws -> String? {
        guard let path = FolderPath.resolve(typed, home: try await home()) else { return nil }
        let r = try await api.exec(argv: ["sh", "-c", #"[ -d "$1" ] && cd "$1" && pwd -P"#, "sh", path])
        let out = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && out.hasPrefix("/") ? out : nil
    }

    /// The agent programs on the machine's search path and in the folders programs are usually put in.
    public func findPrograms() async throws -> [FoundProgram] {
        let script = #"""
        PATH="$PATH:$HOME/.local/bin:$HOME/.claude/local:$HOME/.npm-global/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin"
        for c in "$@"; do p=$(command -v "$c" 2>/dev/null); case "$p" in /*) printf '%s\t%s\n' "$c" "$p";; esac; done; exit 0
        """#
        let r = try await api.exec(argv: ["sh", "-c", script, "sh"] + AgentProgram.allCases.map(\.command))
        guard r.ok else { throw VoiceHostError.remote(r.errorText) }
        var out: [FoundProgram] = []
        for l in r.text.split(separator: "\n") {
            let f = l.split(separator: "\t", maxSplits: 1).map(String.init)
            if f.count == 2, let p = AgentProgram.allCases.first(where: { $0.command == f[0] }) { out.append(FoundProgram(program: p, path: f[1])) }
        }
        return out
    }

    /// `~/.local/share/herdr-voice` as an absolute path on that machine.
    public func dataDir() async throws -> String {
        if let d = resolvedDir { return d }
        let r = try await api.exec(line: #"printf %s "$HOME/.local/share/herdr-voice""#)
        let p = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.ok, p.hasPrefix("/") else { throw VoiceHostError.remote("could not find the home folder") }
        resolvedDir = p
        return p
    }
    public func sayPath() async throws -> String { try await dataDir() + "/say" }
    public func hearPath() async throws -> String { try await dataDir() + "/hear" }

    /// Puts the app's files (`installedFiles`) and `config` in place, creating the folders (700) when missing. Only writes
    /// what differs, and sets every file's mode. Returns true when anything was written.
    @discardableResult
    public func install(retention: Retention = Retention(), yes: String? = nil) async throws -> Bool {
        let dir = try await dataDir()
        let files = try Self.installedFiles()
        let mk = try await api.exec(argv: ["sh", "-c",
            #"mkdir -p -m 700 "$1" "$1/threads" "$1/programs" && chmod 700 "$1" "$1/threads" "$1/programs""#, "sh", dir])
        guard mk.ok else { throw VoiceHostError.remote(mk.errorText) }
        var changed = false
        for f in files {
            guard try await api.fileRead(path: dir + "/" + f.path) != String(decoding: f.data, as: UTF8.self) else { continue }
            try await api.fileWrite(path: dir + "/" + f.path, data: f.data)
            changed = true
        }
        let config = Self.configText(retention: retention, yes: yes)
        if try await api.fileRead(path: dir + "/config") != config {
            try await api.fileWrite(path: dir + "/config", data: Data(config.utf8))
            changed = true
        }
        // one call sets every mode: pairs of mode and path
        let modes = (files.map { ($0.mode, $0.path) } + [("600", "config")]).flatMap { [$0.0, dir + "/" + $0.1] }
        let chmod = try await api.exec(argv: ["sh", "-c", #"while [ $# -ge 2 ]; do chmod "$1" "$2" || exit 1; shift 2; done"#, "sh"] + modes)
        guard chmod.ok else { throw VoiceHostError.remote(chmod.errorText) }
        return changed
    }

    public func readConfig() async throws -> Retention? {
        guard let t = try await api.fileRead(path: try await dataDir() + "/config") else { return nil }
        var r = Retention()
        for l in t.split(separator: "\n") {
            if l == "KEEP=none" { r.keep = Retention.none }
            else if l.hasPrefix("KEEP="), let n = Int(l.dropFirst(5)), n >= 0 { r.keep = n }
            if l.hasPrefix("DAYS="), let n = Int(l.dropFirst(5)) { r.days = n }
        }
        return r
    }

    /// The lines of a thread's record with `seq` above `after`.
    public func readRecord(terminal: String, after: Int = 0) async throws -> [RecordLine] {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        let path = try await dataDir() + "/threads/\(terminal).tsv"
        let r = try await api.exec(argv: ["sh", "-c",
            #"[ -f "$1" ] && awk -F '\t' -v a="$2" '$1 + 0 > a + 0' "$1"; exit 0"#, "sh", path, String(after)])
        guard r.ok else { throw VoiceHostError.remote(r.errorText) }
        return RecordLine.parseAll(r.text)
    }

    /// Tells the machine lines up to `seq` were heard; with `KEEP=none` it removes them and their files,
    /// otherwise it does nothing.
    public func markHeardOnMachine(terminal: String, seq: Int) async throws {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        let r = try await api.exec(argv: [try await sayPath(), "--heard", String(max(0, seq)), "--terminal", terminal])
        guard r.ok else { throw VoiceHostError.remote(r.errorText) }
    }

    /// The terminal ids that have a record.
    public func recordThreads() async throws -> [String] {
        let dir = try await dataDir() + "/threads"
        let r = try await api.exec(argv: ["sh", "-c", #"cd "$1" 2>/dev/null && ls -1 | sed -n 's/\.tsv$//p'; exit 0"#, "sh", dir])
        guard r.ok else { throw VoiceHostError.remote(r.errorText) }
        return r.text.split(separator: "\n").map(String.init).filter(isSafeTerminalId)
    }

    /// Removes a thread's record, its counter, its attached files and the machine's mark of the standing instruction
    /// (`.primed`). (Its marks in the note go with `VoiceMachine.deleteThread`.)
    public func deleteRecord(terminal: String) async throws {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        let dir = try await dataDir()
        let r = try await api.exec(argv: ["sh", "-c",
            #"rm -f -- "$1/threads/$2.tsv" "$1/threads/$2.seq" "$1/threads/$2.primed" "$1/threads/$2.lock/pid"; rmdir "$1/threads/$2.lock" 2>/dev/null; rm -rf -- "$1/files/$2"; exit 0"#,
            "sh", dir, terminal])
        guard r.ok else { throw VoiceHostError.remote(r.errorText) }
    }

    /// Removes the records of terminals herdr-core no longer knows. Returns their ids.
    public func sweep(knownTerminals: Set<String>) async throws -> [String] {
        var removed: [String] = []
        for id in try await recordThreads() where !knownTerminals.contains(id) {
            try await deleteRecord(terminal: id)
            removed.append(id)
        }
        return removed
    }

    /// The bytes of a file attached with `--show`, read in pieces (herdr-core returns at most 8 MB per call).
    public func fetchFile(path: String) async throws -> Data {
        let dir = try await dataDir()
        guard path.hasPrefix(dir + "/files/"), !path.contains("/../") else { throw VoiceHostError.badPath(path) }
        let sizeOut = try await api.exec(argv: ["sh", "-c", #"wc -c < "$1""#, "sh", path])
        guard sizeOut.ok, let size = Int(sizeOut.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw VoiceHostError.remote("cannot read \(path)")
        }
        var out = Data()
        let mb = 4
        var skip = 0
        while out.count < size {
            let r = try await api.exec(argv: ["dd", "if=\(path)", "bs=1048576", "skip=\(skip)", "count=\(mb)"], timeout: 120)
            guard r.code == 0, !r.stdout.isEmpty else { throw VoiceHostError.remote("short read of \(path)") }
            out.append(r.stdout)
            skip += mb
        }
        return out
    }
}

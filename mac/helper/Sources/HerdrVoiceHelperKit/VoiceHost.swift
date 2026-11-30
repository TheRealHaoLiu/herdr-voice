import Foundation
import HerdrVoiceCore

/// The host commands of one machine, as the helper uses them: `hear` for the person's words and actions, `say` for the
/// heard marks, and the thread records. Every rule about text is in those commands, not here.
public protocol VoiceHostAccess: Sendable {
    /// Runs `hear` with the call's arguments and standard input. A printed status line comes back, refusals included;
    /// wrong use (exit 2) and failure (exit 3) throw, except the line `hear --stop` prints when the agent did not stop.
    func hear(_ call: HearCall) async throws -> HearReply
    /// The lines of a thread's record with `seq` above `after`.
    func record(terminal: String, after: Int) async throws -> [RecordLine]
    /// `say --heard <seq>`: removes heard lines when the host keeps none (`KEEP=none`), otherwise does nothing.
    func markHeardOnHost(terminal: String, seq: Int) async throws
    /// The terminal ids that have a record on that machine.
    func threadIds() async throws -> [String]
}

/// `VoiceHostAccess` through a command runner: this Mac's own commands (`LocalRunner`), or another machine's through
/// herdr-core (`HerdrCoreRunner`). The data directory is `~/.local/share/herdr-voice` on that machine unless one is given.
public actor CommandVoiceHost: VoiceHostAccess {
    public nonisolated let runner: CommandRunner
    private var dir: String?

    public init(runner: CommandRunner, dataDir: String? = nil) { self.runner = runner; self.dir = dataDir }

    /// The data directory, absolute, on that machine.
    public func dataDir() async throws -> String {
        if let dir { return dir }
        let r = try await runner.run(["sh", "-c", #"printf %s "$HOME/.local/share/herdr-voice""#], input: nil, timeout: 20)
        let p = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.ok, p.hasPrefix("/") else { throw CommandError("could not find the herdr-voice folder on that machine") }
        dir = p
        return p
    }

    public func hear(_ call: HearCall) async throws -> HearReply {
        let path = try await dataDir() + "/hear"
        let r = try await runner.run([path] + call.arguments, input: call.input, timeout: 90)
        // the same reading of hear's output and exit status as the phone's (VoiceMachine.hear)
        if r.ok, let reply = HearReply(output: r.text) { return reply }
        if r.code == 3, let reply = HearReply(output: r.text), reply.status == "not-stopped" { return reply }
        if r.timedOut { throw CommandError("the machine took too long to deliver it") }
        let why = r.errorText.split(whereSeparator: { $0.isNewline }).first.map(String.init)?
            .replacingOccurrences(of: "hear: ", with: "") ?? ""
        throw CommandError(why.isEmpty ? "hear ended with status \(r.code.map(String.init) ?? "none")" : why)
    }

    public func record(terminal: String, after: Int) async throws -> [RecordLine] {
        guard TerminalAddress.isSafeName(terminal) else { throw CommandError("bad terminal id") }
        let path = try await dataDir() + "/threads/\(terminal).tsv"
        let r = try await runner.run(["sh", "-c", #"[ -f "$1" ] && awk -F '\t' -v a="$2" '$1 + 0 > a + 0' "$1"; exit 0"#,
                                      "sh", path, String(max(0, after))], input: nil, timeout: 20)
        guard r.ok else { throw CommandError(r.errorText.isEmpty ? "could not read the record" : r.errorText) }
        return RecordLine.parseAll(r.text)
    }

    public func markHeardOnHost(terminal: String, seq: Int) async throws {
        guard TerminalAddress.isSafeName(terminal) else { throw CommandError("bad terminal id") }
        let r = try await runner.run([try await dataDir() + "/say", "--heard", String(max(0, seq)), "--terminal", terminal],
                                     input: nil, timeout: 20)
        guard r.ok else { throw CommandError(r.errorText.isEmpty ? "say --heard failed" : r.errorText) }
    }

    public func threadIds() async throws -> [String] {
        let dir = try await dataDir() + "/threads"
        let r = try await runner.run(["sh", "-c", #"cd "$1" 2>/dev/null && ls -1 | sed -n 's/\.tsv$//p'; exit 0"#, "sh", dir],
                                     input: nil, timeout: 20)
        guard r.ok else { throw CommandError(r.errorText) }
        return r.text.split(separator: "\n").map(String.init).filter(TerminalAddress.isSafeName)
    }
}

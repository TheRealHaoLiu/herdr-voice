import Foundation

// MARK: - Models (what herdr-core returns; only the fields the app uses)

public struct TerminalStatus: Codable, Sendable, Equatable {
    /// `idle`, `working`, `done`, `blocked` or `error`.
    public var state: String
    /// The agent program, as it reports itself: `claude-code`, `codex`, `opencode`, ...
    public var app: String?
    /// `permission`, `question` or `auth` (blocked only).
    public var kind: String?
    public var msg: String?
    public var title: String?
    public var progress: Int?
    public init(state: String, app: String? = nil, kind: String? = nil, msg: String? = nil, title: String? = nil, progress: Int? = nil) {
        self.state = state; self.app = app; self.kind = kind; self.msg = msg; self.title = title; self.progress = progress
    }
}

public struct Terminal: Codable, Sendable, Equatable {
    /// `t7`: unique on this machine only.
    public var address: String
    public var name: String?
    /// `live` or `finished`.
    public var state: String
    public var cwd: String?
    public var title: String?
    public var status: TerminalStatus?
    public var statusMs: Int64?
    public var turn: Int?
    public var createdMs: Int64?
    public var labels: [String: String]?
    public var reason: String?
    public var exitCode: Int?
    /// The program and its arguments as started.
    public var argv: [String]?
    /// Whether the program ever sent a status report (OSC 7501).
    public var reported: Bool?
    /// herdr-core replaces a lost program with a shell.
    public var keep: Bool?
    /// What runs in it right now.
    public var foreground: Foreground?

    public struct Foreground: Codable, Sendable, Equatable {
        public var name: String?
        public var argv: [String]?
        public var cwd: String?
    }

    public var isLive: Bool { state == "live" }
    /// Whether the terminal runs on the machine that lists it. A machine's herdr-core also lists the terminals of
    /// other machines it is connected to, under addresses of the form `machine/terminal`: those are not this
    /// machine's sessions.
    public var isOnThisMachine: Bool { !address.contains("/") }
    /// The agent program this terminal runs, judged from what it was started as and what runs in it now.
    public var program: AgentProgram? { AgentProgram.detect(argv: argv ?? [], foreground: foreground?.argv ?? [], name: foreground?.name) }
    /// A live terminal whose program is an agent program but which has reported no status yet.
    public var isStarting: Bool { isLive && isOnThisMachine && status == nil && reported != true && program != nil }
    /// A terminal whose program has reported a status is an agent.
    public var isAgent: Bool { isLive && isOnThisMachine && status != nil }
    public var app: String? { status?.app }
    public var folder: String { (cwd ?? "").split(separator: "/").last.map(String.init) ?? "" }
    /// The name shown in lists: its name, else a useful title, else its folder, else its id.
    public var displayName: String {
        if let n = name, !n.isEmpty { return n }
        if let t = (title ?? status?.title)?.trimmingCharacters(in: .whitespaces), !t.isEmpty,
           !["claude code", "claude", "zsh", "bash", "sh"].contains(t.lowercased()) { return t }
        return folder.isEmpty ? address : folder
    }
}

public struct HelloInfo: Codable, Sendable, Equatable {
    public struct Core: Codable, Sendable, Equatable { public var id: String; public var name: String }
    public var generation: Int
    public var version: String
    public var core: Core
    public var methods: [String]
    public var features: [String]
}

public struct SendResult: Codable, Sendable, Equatable {
    public var turn: Int
    public var started: Bool?
    public var status: String?
}

public struct ReadResult: Codable, Sendable, Equatable {
    public var text: String
    public var complete: Bool
    public var how: String
    public var why: String?
}

public struct PutResult: Codable, Sendable, Equatable { public var path: String; public var bytes: Int }

public struct DocValue: Sendable, Equatable {
    public var value: JSONValue
    public var version: UInt64
}

public struct MachineView: Codable, Sendable, Equatable {
    public var name: String
    public var target: String
    public var id: String
    public var host: String
    public var version: String
    public var state: String?
    public var via: Bool?
    public var session: String?
}

public struct ExecOutput: Sendable, Equatable {
    public var code: Int?
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool
    public var truncated: Bool
    public var text: String { String(decoding: stdout, as: UTF8.self) }
    public var errorText: String { String(decoding: stderr, as: UTF8.self) }
    public var ok: Bool { code == 0 && !timedOut }
}

/// A change herdr-core reports on a subscription.
public enum HerdrEvent: Sendable, Equatable {
    /// A terminal's status word changed.
    case status(terminal: String, status: TerminalStatus?)
    /// A turn ended: the terminal went from working to something else.
    case turn(terminal: String, state: String, turn: Int)
    /// Another event about a terminal (created, finished, removed, title, ...).
    case terminal(terminal: String, type: String, data: JSONValue)
    /// A note changed.
    case doc(name: String, version: UInt64)
    /// The subscriber fell behind: re-read what it follows.
    case missed
    case heartbeat

    init?(_ n: RPCNotification) {
        guard n.method == "event", let type = n.params["type"]?.string else { return nil }
        let data = n.params["data"] ?? .null
        let terminal = n.params["terminal"]?.string
        switch type {
        case "doc":
            guard let name = data["name"]?.string else { return nil }
            self = .doc(name: name, version: UInt64(data["version"]?.int ?? 0))
        case "status":
            guard let t = terminal else { return nil }
            self = .status(terminal: t, status: try? data["status"]?.decode(TerminalStatus.self))
        case "turn":
            guard let t = terminal else { return nil }
            self = .turn(terminal: t, state: data["state"]?.string ?? "", turn: Int(data["turn"]?.int ?? 0))
        case "missed": self = .missed
        case "heartbeat": self = .heartbeat
        default:
            guard let t = terminal else { return nil }
            self = .terminal(terminal: t, type: type, data: data)
        }
    }
}

// MARK: - Typed calls

/// The calls the app makes, typed. Works on any `hc connect` channel.
public struct HerdrAPI: Sendable {
    public let rpc: JSONRPCClient
    public init(_ rpc: JSONRPCClient) { self.rpc = rpc }

    public func hello() async throws -> HelloInfo {
        try await rpc.call("hello", ["generation": 1]).decode()
    }
    public func terminals(all: Bool = false) async throws -> [Terminal] {
        let r = try await rpc.call("terminal.list", all ? ["all": true] : [:])
        return try (r["terminals"] ?? .array([])).decode([Terminal].self)
    }
    public func terminal(_ id: String) async throws -> Terminal {
        try await rpc.call("terminal.get", ["terminal": .string(id)]).decode()
    }
    public func send(_ id: String, text: String, wait: Bool = false, force: Bool = false) async throws -> SendResult {
        var p: [String: JSONValue] = ["terminal": .string(id), "text": .string(text)]
        if wait { p["wait"] = true }
        if force { p["force"] = true }
        return try await rpc.call("terminal.send", p, timeout: 90).decode()
    }
    @discardableResult
    public func keys(_ id: String, _ keys: [String]) async throws -> JSONValue {
        try await rpc.call("terminal.keys", ["terminal": .string(id), "keys": .array(keys.map { .string($0) })])
    }
    public func read(_ id: String, lines: Int = 300) async throws -> ReadResult {
        try await rpc.call("terminal.read", ["terminal": .string(id), "lines": .int(Int64(lines))]).decode()
    }
    /// Puts a file beside a terminal (at most 8 MB); returns where it landed on that machine.
    public func put(_ id: String, name: String, data: Data) async throws -> PutResult {
        try await rpc.call("terminal.put", ["terminal": .string(id), "name": .string(name), "data": .string(data.base64EncodedString())],
                           timeout: 120).decode()
    }
    public func kill(_ id: String) async throws { _ = try await rpc.call("terminal.kill", ["terminal": .string(id)], timeout: 30) }
    /// Removes a finished terminal from herdr-core's list.
    public func remove(_ id: String) async throws { _ = try await rpc.call("terminal.rm", ["terminal": .string(id)]) }
    /// Starts a program in a new terminal that is nobody's child and so outlives this connection and this app.
    public func run(argv: [String], cwd: String?, name: String?, labels: [String: String] = [:], keep: Bool = false) async throws -> Terminal {
        var p: [String: JSONValue] = ["argv": .array(argv.map { .string($0) }), "no_parent": true, "outlive_parent": true, "no_notify": true]
        if let cwd { p["cwd"] = .string(cwd) }
        if let name { p["name"] = .string(name) }
        if !labels.isEmpty { p["labels"] = .object(labels.mapValues { .string($0) }) }
        if keep { p["keep"] = true }
        return try await rpc.call("terminal.run", p, timeout: 60).decode()
    }

    /// Runs a program (argv, no shell) or a shell line on the machine, optionally on another machine through this one.
    public func exec(argv: [String]? = nil, line: String? = nil, input: Data? = nil, on machine: String? = nil,
                     timeout: Double = 60) async throws -> ExecOutput {
        var p: [String: JSONValue] = ["timeout": .double(timeout)]
        if let argv { p["argv"] = .array(argv.map { .string($0) }) }
        if let line { p["line"] = .string(line) }
        if let input { p["input"] = .string(input.base64EncodedString()) }
        if let machine { p["on"] = .string(machine) }
        let r = try await rpc.call("machine.exec", p, timeout: timeout + 15)
        func b64(_ k: String) -> Data { Data(base64Encoded: r[k]?.string ?? "") ?? Data() }
        return ExecOutput(code: r["code"]?.int.map(Int.init), stdout: b64("stdout"), stderr: b64("stderr"),
                          timedOut: r["timed_out"]?.bool ?? false, truncated: r["truncated"]?.bool ?? false)
    }
    /// Writes a file in whole (parents made, swapped in atomically). Returns its absolute path.
    @discardableResult
    public func fileWrite(path: String, data: Data, on machine: String? = nil) async throws -> String {
        var p: [String: JSONValue] = ["path": .string(path), "data": .string(data.base64EncodedString())]
        if let machine { p["on"] = .string(machine) }
        return try await rpc.call("file.write", p, timeout: 120)["path"]?.string ?? path
    }
    /// Reads a text file; nil when it does not exist.
    public func fileRead(path: String, on machine: String? = nil) async throws -> String? {
        var p: [String: JSONValue] = ["path": .string(path)]
        if let machine { p["on"] = .string(machine) }
        do { return try await rpc.call("file.read", p)["text"]?.string }
        catch let e as RPCError where e.kind == "not_found" { return nil }
    }

    public func docGet(_ name: String, on machine: String? = nil) async throws -> DocValue {
        var p: [String: JSONValue] = ["name": .string(name)]
        if let machine { p["on"] = .string(machine) }
        let r = try await rpc.call("doc.get", p)
        return DocValue(value: r["value"] ?? .null, version: UInt64(r["version"]?.int ?? 0))
    }
    /// Writes a note if `version` is still the current one; otherwise throws `RPCError` with kind `conflict`.
    @discardableResult
    public func docSet(_ name: String, value: JSONValue, version: UInt64, on machine: String? = nil) async throws -> UInt64 {
        var p: [String: JSONValue] = ["name": .string(name), "value": value, "version": .int(Int64(version))]
        if let machine { p["on"] = .string(machine) }
        return UInt64(try await rpc.call("doc.set", p)["version"]?.int ?? 0)
    }

    public func machines() async throws -> [MachineView] {
        let r = try await rpc.call("machine.list")
        return try (r["machines"] ?? .array([])).decode([MachineView].self)
    }

    /// Follows every terminal's changes and every note's changes. The channel is taken over by the
    /// subscription: call this only on the channel kept for events. Returns the terminals as they are now.
    public func subscribe() async throws -> [Terminal] {
        let r = try await rpc.call("events.subscribe", [:])
        return try (r["terminals"] ?? .array([])).decode([Terminal].self)
    }
    /// The events that arrive on a subscribed channel.
    public var events: AsyncStream<HerdrEvent> {
        let (s, c) = AsyncStream<HerdrEvent>.makeStream(bufferingPolicy: .unbounded)
        let src = rpc.notifications
        let task = Task { for await n in src { if let e = HerdrEvent(n) { c.yield(e) } }; c.finish() }
        c.onTermination = { _ in task.cancel() }
        return s
    }
}

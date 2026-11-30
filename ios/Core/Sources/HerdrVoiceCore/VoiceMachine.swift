import Foundation

/// A thread as the app lists it: one agent terminal on one machine.
public struct AgentThread: Sendable, Equatable, Identifiable {
    /// The machine's core id and the terminal id: terminal ids alone are only unique per machine.
    public var coreId: String
    public var terminal: String
    public var name: String
    public var app: String?
    public var state: String
    public var cwd: String?
    public var statusMs: Int64?
    /// herdr-core's turn counter for the terminal.
    public var turn: Int?
    public var permission: PermissionRequest?
    /// The program is an agent program but has reported no status yet: the state is `starting`.
    public var starting = false
    public var labels: [String: String] = [:]
    public var id: String { coreId + "/" + terminal }

    init(coreId: String, terminal t: Terminal) {
        self.coreId = coreId
        self.terminal = t.address
        self.name = t.displayName
        self.app = t.app ?? t.program?.rawValue
        self.starting = t.isStarting
        self.labels = t.labels ?? [:]
        self.state = t.isStarting ? "starting" : (t.status?.state ?? "idle")
        self.cwd = t.cwd
        self.statusMs = t.statusMs ?? (t.isStarting ? t.createdMs : nil)
        self.turn = t.turn
        self.permission = PermissionRequest(terminal: t)
    }
}

/// Everything one device does with one machine: list threads, send, read records, keep the shared note.
public actor VoiceMachine {
    public let link: MachineLink
    public nonisolated let deviceId: String
    public nonisolated let deviceName: String
    public nonisolated let host: VoiceHost
    public nonisolated let notes: NoteStore
    private nonisolated var api: HerdrAPI { link.api }

    public init(link: MachineLink, deviceId: String, deviceName: String) {
        self.link = link; self.deviceId = deviceId; self.deviceName = deviceName
        self.host = VoiceHost(api: link.api); self.notes = NoteStore(api: link.api)
    }

    public nonisolated var coreId: String { link.coreId }

    // MARK: connecting

    /// What a device does when it connects: installs or updates the files, announces itself in the
    /// note, and removes the records of terminals herdr-core no longer knows.
    /// Returns the ids swept.
    @discardableResult
    public func prepare(retention: Retention = Retention(), yes: String? = nil, now: Int64 = nowMs()) async throws -> [String] {
        try await host.install(retention: retention, yes: yes)
        let (id, name) = (deviceId, deviceName)
        try await notes.update { $0.touchDevice(id, name: name, now: now) }
        return try await sweep()
    }

    /// Keeps this device's `seen` time fresh so other devices know it is online.
    public func heartbeat(now: Int64 = nowMs()) async throws {
        let (id, name) = (deviceId, deviceName)
        try await notes.update { $0.touchDevice(id, name: name, now: now) }
    }

    // MARK: threads

    public func threads() async throws -> [AgentThread] {
        Self.sessions(coreId: coreId, from: try await api.terminals())
    }

    /// The sessions of one machine in a terminal list: agents and starting sessions that run on it, never the
    /// terminals of other machines that its herdr-core lists under `machine/terminal` addresses.
    static func sessions(coreId: String, from terminals: [Terminal]) -> [AgentThread] {
        terminals.filter { $0.isAgent || $0.isStarting }.map { AgentThread(coreId: coreId, terminal: $0) }
    }

    /// Removes records of terminals herdr-core no longer knows (finished ones it still lists are kept),
    /// and their marks in the note.
    @discardableResult
    public func sweep() async throws -> [String] {
        let known = Set(try await api.terminals(all: true).map(\.address))
        let removed = try await host.sweep(knownTerminals: known)
        if !removed.isEmpty {
            try await notes.update { n in for id in removed { n.removeThread(id) } }
        }
        return removed
    }

    /// Deletes a thread's record, attached files and marks, so it is gone for every device.
    public func deleteThread(_ terminal: String) async throws {
        try await host.deleteRecord(terminal: terminal)
        try await notes.update { $0.removeThread(terminal) }
    }

    public func readRecord(_ terminal: String, after: Int = 0) async throws -> [RecordLine] {
        try await host.readRecord(terminal: terminal, after: after)
    }

    /// Marks lines up to `seq` as heard in the shared note and tells the machine, which removes them
    /// when the retention is None (`say --heard`) and otherwise does nothing.
    public func markHeard(_ terminal: String, seq: Int) async throws {
        try await notes.update { $0.markHeard(terminal, seq: seq) }
        try await host.markHeardOnMachine(terminal: terminal, seq: seq)
    }

    // MARK: talking

    /// Runs `hear` on the machine (argv and standard input, no shell). Exit 2 (wrong use) and 3 (could not do it) are
    /// errors; the line it printed comes back otherwise. `hear --stop` prints a line and exits 3 when the agent did not stop:
    /// that line comes back too.
    public func hear(_ call: HearCall, timeout: Double = 90) async throws -> HearReply {
        let r = try await api.exec(argv: [try await host.hearPath()] + call.arguments, input: call.input, timeout: timeout)
        if r.ok, let reply = HearReply(output: r.text) { return reply }
        if r.code == 3, let reply = HearReply(output: r.text), reply.status == "not-stopped" { return reply }
        let why = r.errorText.split(whereSeparator: { $0.isNewline }).first.map(String.init)?
            .replacingOccurrences(of: "hear: ", with: "") ?? ""
        if r.timedOut { throw VoiceHostError.remote("the machine took too long to deliver it") }
        throw VoiceHostError.remote(why.isEmpty ? "hear ended with status \(r.code.map(String.init) ?? "none")" : why)
    }

    /// Hands the person's words to the machine's `hear`, which tidies spoken words, adds the tag and its notes and, when
    /// due, the standing instruction, answers a waiting permission request with Deny, records the words and types the
    /// message in (a typed `/command` is entered as a command). `typed`: typed in the app. Returns what `hear` said, with the
    /// agent's state and turn just before (a message to a working agent waits for it).
    /// Once the message has gone, a failure to write the note does not make the send fail: trying again would send it twice.
    public func deliver(_ terminal: String, words: String, typed: Bool, interruption: Interruption? = nil, image: String? = nil,
                        now: Int64 = nowMs()) async throws -> SentMessage {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        // A message of the app left sitting in the input box is submitted first, so two are never joined into one.
        _ = try? await submitOwnText(terminal)
        let marks = try await notes.read().note.marks(terminal)
        let before = try? await api.terminal(terminal)
        let reply = try await hear(.message(terminal: terminal, device: deviceId, words: words, typed: typed,
                                            interruption: interruption, image: image))
        if reply.sent || reply.entered { await markDelivered(terminal, heard: marks?.heard, now: now) }
        return SentMessage(reply: reply, status: before?.status?.state, turn: before?.turn)
    }

    /// What follows a message that went: every line before it counts as heard, on every device (the mark goes to the last
    /// line before the message, once), and this device is the one the thread last heard from. Also for a send whose call
    /// failed although the record shows the message arrived. `heard`: the heard mark before the message; nil reads it now.
    public func markDelivered(_ terminal: String, heard: Int?? = nil, now: Int64 = nowMs()) async {
        let mark: Int?
        if let heard { mark = heard } else { let m = try? await notes.read().note.marks(terminal); mark = m?.heard }
        await markHeardBeforeMessage(terminal, heard: mark)
        let dev = deviceId
        _ = try? await notes.update { n in n.markFrom(terminal, device: dev, at: now) }
    }

    /// Finds the line the machine just wrote for the person's message and marks the line before it heard.
    /// A failure here never fails the send: the rule in `UnheardCount` hides those lines anyway.
    private func markHeardBeforeMessage(_ terminal: String, heard: Int?) async {
        guard let lines = try? await host.readRecord(terminal: terminal, after: heard ?? 0),
              let mine = lines.last(where: { $0.who == .me && $0.device == deviceId }),
              let seq = UnheardCount.markOnSending(lines: lines, messageSeq: mine.seq, heard: heard) else { return }
        try? await markHeard(terminal, seq: seq)
    }

    /// Send now: the program takes a waiting message at once (`hear --now`). Never the stop key.
    public func sendNow(_ terminal: String) async throws -> HearReply {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        return try await hear(.now(terminal: terminal))
    }

    /// What the session's input box holds right now (the screen only, no history).
    public func inputBox(_ terminal: String) async throws -> InputBox {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        return InputBox.read(screen: try await api.read(terminal, lines: 0).text)
    }

    /// Presses Enter once when the input box holds a message of the app (and only then), waits for the box to
    /// change and looks again. Returns whether it pressed. Text that is not the app's is never submitted.
    @discardableResult
    public func submitOwnText(_ terminal: String) async throws -> Bool {
        guard try await inputBox(terminal).ownText != nil else { return false }
        try await api.keys(terminal, ["enter"])
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 150_000_000)
            if try await inputBox(terminal).ownText == nil { break }
        }
        return true
    }

    /// Stops the agent's current turn (`hear --stop`). Not the same as silencing the voice.
    @discardableResult
    public func stop(_ terminal: String) async throws -> HearReply {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        return try await hear(.stop(terminal: terminal))
    }

    /// Hands a photo to herdr-core, which puts it beside the terminal. Returns the path for `[image: <path>]`.
    public func attachImage(_ terminal: String, name: String, data: Data) async throws -> String {
        try await api.put(terminal, name: name, data: data).path
    }

    /// The terminal's screen as read-only text ("what the agent wrote").
    public func screen(_ terminal: String, lines: Int = 300) async throws -> String {
        try await api.read(terminal, lines: lines).text
    }

    // MARK: permissions

    /// Answers a permission prompt (`hear --answer`). An Allow names the request the person was shown, in full; when the
    /// request on screen is another one by now, nothing is pressed and the reply is `changed` with the current request.
    public func answerPermission(_ terminal: String, allow: Bool, shown: String? = nil) async throws -> HearReply {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        return try await hear(.answer(terminal: terminal, allow: allow, shown: allow ? (shown ?? "") : shown))
    }

    // MARK: sessions

    /// What was started.
    public struct StartedSession: Sendable, Equatable {
        public var terminal: String
        public var name: String?
        public var folder: String
        public var program: AgentProgram
    }

    public enum SessionError: Error, Equatable, LocalizedError, CustomStringConvertible {
        case noSuchFolder(String)
        case programNotFound(String)
        public var errorDescription: String? { description }
        public var description: String {
            switch self {
            case .noSuchFolder(let f): return "There is no folder \(f) on that machine."
            case .programNotFound(let p): return "The program \(p) was not found on that machine."
            }
        }
    }

    /// The agent programs this machine has, found on the usual search path and in the folders programs are put in.
    public func programs() async throws -> [FoundProgram] { try await host.findPrograms() }

    /// Folders of this machine's sessions, newest first, without repeats: where the person has worked.
    public func recentFolders(limit: Int = 12) async throws -> [String] {
        var seen = Set<String>(), out: [String] = []
        for t in try await api.terminals(all: true).sorted(by: { ($0.createdMs ?? 0) > ($1.createdMs ?? 0) }) {
            guard t.isOnThisMachine, let c = t.foreground?.cwd ?? t.cwd, c.hasPrefix("/"), t.program != nil || t.status != nil else { continue }
            if seen.insert(c).inserted { out.append(c) }
            if out.count >= limit { break }
        }
        return out
    }

    /// The folder as an absolute path on the machine, checked to exist; nil when it does not.
    public func checkFolder(_ typed: String) async throws -> String? { try await host.checkFolder(typed) }

    /// Starts an agent program in a new terminal that is nobody's child, so it goes on running when the app's connection
    /// ends. It is started with no arguments of its own: its ordinary permission mode. A name that herdr-core already
    /// has gets `-2`, `-3`... Returns once the terminal exists; it reports a status a moment later (or asks a question
    /// first, which the app shows as a card).
    public func startSession(program: FoundProgram, folder: String, name: String?, placement: Placement = .none) async throws -> StartedSession {
        guard let dir = try await host.checkFolder(folder) else { throw SessionError.noSuchFolder(folder) }
        let labels = placement.labels()
        var candidate = name.flatMap(SessionName.make)
        var attempt = 1
        while true {
            do {
                let t = try await api.run(argv: [program.path], cwd: dir, name: candidate, labels: labels, keep: placement != .none)
                return StartedSession(terminal: t.address, name: candidate, folder: dir, program: program.program)
            } catch let e as RPCError where candidate != nil && attempt < 6 && "\(e.message)".lowercased().contains("name") {
                attempt += 1
                candidate = String((SessionName.make(name ?? "") ?? "session").prefix(28)) + "-\(attempt)"
            }
        }
    }

    /// The screen of a session that has not reported yet, read as a question with choices or as it is. Nil while it is blank.
    public func startScreen(_ terminal: String) async throws -> StartScreen? {
        StartScreen.read(screen: try await api.read(terminal, lines: 0).text)
    }

    /// Answers a question on a starting session's screen: moves the selection to `index` with the arrow keys, reads the
    /// screen again to check, and only then presses Enter. When the check fails nothing is confirmed.
    public func answerQuestion(_ terminal: String, choose index: Int, of shown: ScreenQuestion) async -> QuestionAnswer.Outcome {
        await QuestionAnswer.run(choose: index, of: shown,
                                 keys: { [api] k in try await api.keys(terminal, k) },
                                 read: { [api] in try await api.read(terminal, lines: 0).text })
    }

    /// Ends a session: the terminal is stopped and removed from herdr-core, and its record, files and marks go too.
    public func endSession(_ terminal: String) async throws {
        guard isSafeTerminalId(terminal) else { throw VoiceHostError.badTerminalId(terminal) }
        let t = try await api.terminal(terminal)
        if t.isLive { try await api.kill(terminal) }
        try await api.remove(terminal)
        try await deleteThread(terminal)
    }

    // MARK: pin

    public func pin() async throws -> Pin? { try await notes.read().note.pin }
    public func setPin(_ pin: Pin?) async throws { try await notes.update { $0.pin = pin } }
}

public func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// Keeps the pin the same on every machine a device is connected to.
public enum PinSync {
    /// On connecting: the newest pin over all machines is copied over the older ones. Returns the winner.
    @discardableResult
    public static func reconcile(_ machines: [VoiceMachine]) async throws -> Pin? {
        var pins: [String: Pin?] = [:]
        for m in machines { pins[m.coreId] = try await m.pin() }
        let (winner, stale) = PinRule.reconcile(pins)
        for m in machines where stale.contains(m.coreId) { try await m.setPin(winner) }
        return winner
    }
    /// This device sets or releases the pin: written to every connected machine.
    public static func set(_ pin: Pin?, on machines: [VoiceMachine]) async throws {
        for m in machines { try await m.setPin(pin) }
    }
}

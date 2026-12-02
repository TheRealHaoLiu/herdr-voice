import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// A scratch folder with the real host commands installed in it (`host/install`), the `hc` stub of the host tests first on
/// `PATH`, and its own `HOME`, so nothing outside the folder is read or written and the real `hc` is never reached.
/// Every folder is under `~/Library/Caches/herdr-voice-monorepo-build/mac-helper/tests/`.
final class TestBed {
    static let repo: URL = URL(fileURLWithPath: #filePath)   // mac/helper/Tests/HerdrVoiceHelperKitTests/TestBed.swift
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let cacheRoot = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Caches/herdr-voice-monorepo-build/mac-helper/tests", isDirectory: true)

    let root: URL
    let home: URL, bin: URL, stub: URL, data: URL, state: URL
    let runner: LocalRunner

    init() throws {
        root = Self.cacheRoot.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        guard root.path.contains("/Library/Caches/herdr-voice-monorepo-build/mac-helper/tests/"),
              !root.path.contains("/.local/share/herdr-voice") else { throw CommandError("unsafe scratch folder") }
        home = root.appendingPathComponent("home"); bin = root.appendingPathComponent("bin")
        stub = root.appendingPathComponent("stub"); data = root.appendingPathComponent("data"); state = root.appendingPathComponent("state")
        let fm = FileManager.default
        for d in [home, bin, stub, state] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try fm.copyItem(at: Self.repo.appendingPathComponent("host/tests/hc-stub"), to: bin.appendingPathComponent("hc"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("hc").path)
        try Data().write(to: stub.appendingPathComponent("calls"))
        runner = LocalRunner(searchPath: bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin",
                             overrides: ["HOME": home.path, "HERDR_VOICE_DIR": data.path, "HERDR_VOICE_STATE": state.path,
                                         "HC_STUB_DIR": stub.path, "HERDR_VOICE_PAUSE": "0"])
    }

    /// Installs `host/` into the data folder, as `host/tests/lib.sh` does for `hear`.
    func install() async throws {
        let r = try await runner.run(["/bin/sh", Self.repo.appendingPathComponent("host/install").path, data.path])
        guard r.ok else { throw CommandError("install failed: \(r.errorText)") }
    }

    func config(_ text: String) throws { try Data(text.utf8).write(to: data.appendingPathComponent("config")) }

    /// An agent speaks in its own thread with the real `say` (`HC_TERMINAL_ID` is set for that one call).
    @discardableResult
    func say(_ terminal: String, _ args: String...) async throws -> CommandResult {
        let r = try await runner.run(["/usr/bin/env", "HC_TERMINAL_ID=\(terminal)", "/bin/sh", data.appendingPathComponent("say").path] + args)
        guard r.ok else { throw CommandError("say failed: \(r.errorText)") }
        return r
    }

    func record(_ terminal: String) -> [RecordLine] {
        let t = (try? String(contentsOf: data.appendingPathComponent("threads/\(terminal).tsv"), encoding: .utf8)) ?? ""
        return RecordLine.parseAll(t)
    }

    // MARK: the stub

    /// A canned `hc get` answer, in the shape of `put_status` in host/tests/lib.sh.
    func status(_ state: String, kind: String? = nil, msg: String = "", app: String = "claude-code", call n: Int? = nil) throws {
        let k = kind.map { ",\"kind\":\"\($0)\"" } ?? ""
        let json = "{\"id\":\"t7\",\"argv\":[\"claude\"],\"status\":{\"state\":\"\(state)\"\(k),\"msg\":\"\(msg)\",\"app\":\"\(app)\"},\"state\":\"live\",\"cwd\":\"/work/demo\"}"
        let name = n.map { "get.\($0).json" } ?? "get.json"
        try Data(json.utf8).write(to: stub.appendingPathComponent(name))
    }

    func stubFile(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: stub.appendingPathComponent(name)) }

    /// Every call the stub saw: the subcommand and its arguments.
    func calls() -> [(sub: String, args: [String])] {
        let t = (try? String(contentsOf: stub.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        var out: [(String, [String])] = []
        for line in t.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("@@ ") { out.append((String(line.dropFirst(3)), [])) }
            else if line.hasPrefix("> "), !out.isEmpty { out[out.count - 1].1.append(String(line.dropFirst(2))) }
        }
        return out
    }
    func callSeq() -> String { calls().map(\.sub).joined(separator: " ") }
    func sends() -> [[String]] { calls().filter { $0.sub == "send" }.map(\.args) }

    /// A fake program in `bin` (a POSIX sh script).
    func fakeProgram(_ name: String, _ script: String) throws {
        let f = bin.appendingPathComponent(name)
        try Data(("#!/bin/sh\n" + script).utf8).write(to: f)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
    }
}

// MARK: - fakes

/// The focused agent, as a test sets it. `delay` holds the answer back (a lookup slower than the key).
final class FakeFocus: FocusSource, @unchecked Sendable {
    var result: FocusResult
    var names: [String: String] = [:]
    /// What `describe` answers for an address, before `names`.
    var described: [String: FocusedAgent] = [:]
    var delay: Double = 0
    /// How many cheap glances and full looks the follower made.
    private(set) var glances = 0, looks = 0
    init(_ r: FocusResult) { result = r }
    func focusedAgent() async -> FocusResult {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
        return result
    }
    /// The glance follows `result`: the focused terminal, as `herdr-app status` names it.
    func glance() async -> FocusGlance {
        glances += 1
        switch result {
        case .herdrNotRunning: return .herdrNotRunning
        case .noFocus: return .focus(pane: nil, terminal: nil)
        case .notAgent(let t): return .focus(pane: "p-\(t)", terminal: t.description)
        case .agent(let a): return .focus(pane: "p-\(a.address)", terminal: a.address.description)
        }
    }
    func look(_ glance: FocusGlance) async -> FocusResult { looks += 1; return await focusedAgent() }
    func describe(_ address: TerminalAddress) async -> FocusedAgent? {
        if let a = described[address.description] { return a }
        return names[address.description].map { FocusedAgent(address: address, name: $0) }
    }
    static func agent(_ a: String, name: String? = "demo", blocked: Bool = false, working: Bool = false,
                      turn: Int? = nil) -> FakeFocus {
        FakeFocus(.agent(FocusedAgent(address: TerminalAddress(a)!, name: name, blockedOnPermission: blocked,
                                      working: working, turn: turn)))
    }
}

/// A wait that ends only when the test opens it (the double-tap window), and stays open after.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen { lock.unlock(); c.resume() } else { waiters.append(c); lock.unlock() }
        }
    }
    func open() {
        lock.lock(); isOpen = true; let w = waiters; waiters = []; lock.unlock()
        for c in w { c.resume() }
    }
}

@MainActor
final class FakeMic: Microphone {
    var samples: [Float] = FakeMic.speech(seconds: 1.5)
    var allowed = true
    /// What has been heard so far while recording (nil: `samples`).
    var soFar: [Float]?
    private(set) var open = false
    private(set) var starts = 0
    /// How often the samples so far were read.
    private(set) var soFarReads = 0
    /// When set, the microphone's permission answers only once the test opens it (a key let go before the microphone is up).
    var accessGate: Gate?
    func requestAccess() async -> Bool {
        if let g = accessGate { await g.wait() }
        return allowed
    }
    func start() throws { open = true; starts += 1 }
    func stop() -> [Float] { open = false; return samples }
    func samplesSoFar() -> [Float] { soFarReads += 1; return open ? (soFar ?? samples) : [] }
    func cancel() { open = false }

    /// A tone at speech level: never near silent.
    static func speech(seconds: Double) -> [Float] {
        (0..<Int(seconds * 16000)).map { 0.1 * sinf(Float($0) * 2 * .pi * 200 / 16000) }
    }
    static func silence(seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 16000)) }
}

final class FakeTranscriber: Transcriber, @unchecked Sendable {
    var text: String
    init(_ t: String = "") { text = t }
    func transcribe(_ samples: [Float]) async throws -> String { text }
}

/// A voice that only remembers what it was given. A line ends when the test says so.
@MainActor
final class FakeVoice: VoiceOutput {
    var onFinish: (() -> Void)?
    private(set) var isBusy = false
    private(set) var isPaused = false
    private(set) var spoken: [String] = []
    private(set) var pauses = 0, resumes = 0, stops = 0
    var heardText = ""
    var progress: VoiceProgress? { isBusy ? VoiceProgress(text: spoken.last ?? "", heardText: heardText) : nil }
    func speak(_ text: String) { spoken.append(text); isBusy = true; isPaused = false; heardText = "" }
    func pause() { if isBusy && !isPaused { isPaused = true; pauses += 1 } }
    func resume() { if isPaused { isPaused = false; resumes += 1 } }
    func stop() { let was = isBusy; isBusy = false; isPaused = false; if was { stops += 1; onFinish?() } }
    /// The line being read comes to its end.
    func finish() { guard isBusy else { return }; isBusy = false; isPaused = false; onFinish?() }
    func finishAll() { var n = 0; while isBusy && n < 50 { finish(); n += 1 } }
}

/// The note of one machine, in memory.
final class MemoryNotes: NoteAccess, @unchecked Sendable {
    private let note = Locked(VoiceNote())
    func read() async throws -> VoiceNote { note.get() }
    func update(_ mutate: @escaping @Sendable (inout VoiceNote) -> Void) async throws -> VoiceNote {
        note.with { n in mutate(&n); return n }
    }
    var current: VoiceNote { note.get() }
}

/// This Mac only: the real host commands in the test bed, and a note in memory.
final class BedHosts: HostDirectory, @unchecked Sendable {
    let local: CommandVoiceHost
    let notes = MemoryNotes()
    init(_ bed: TestBed) { local = CommandVoiceHost(runner: bed.runner, dataDir: bed.data.path) }
    /// A test may put a host in front of the real one (`HoldingHost`).
    var front: VoiceHostAccess?
    func host(_ machine: String?) -> VoiceHostAccess { front ?? local }
    func notes(_ machine: String?) -> NoteAccess { notes }
}

/// A client wired to the test bed and the fakes.
@MainActor
struct Rig {
    let bed: TestBed
    let hosts: BedHosts
    let focus: FakeFocus
    let mic = FakeMic()
    let ears: FakeTranscriber
    let voice = FakeVoice()
    let client: VoiceClient

    /// `transcriber`: another transcriber in place of `ears`; `liveSleep`: the pause between passes of the words while talking;
    /// `tapSleep`: the double-tap window.
    init(focus: FakeFocus = .agent("t7"), heard: String = "", settings: VoiceClient.Settings = .init(),
         transcriber: Transcriber? = nil, liveSleep: (@Sendable (Double) async -> Void)? = nil,
         tapSleep: (@Sendable (Double) async -> Void)? = nil) async throws {
        bed = try TestBed()
        try await bed.install()
        hosts = BedHosts(bed)
        self.focus = focus
        ears = FakeTranscriber(heard)
        client = VoiceClient(deviceId: "mac-test1", settings: settings, hosts: hosts, focus: focus, microphone: mic,
                             transcriber: transcriber ?? ears, voice: voice, liveSleep: liveSleep ?? VoiceClient.sleep,
                             tapSleep: tapSleep ?? VoiceClient.sleep)
        await client.start()
    }

    /// One press of the talk key: down, the words heard, up.
    @discardableResult
    func talk(_ words: String, samples: [Float]? = nil) async -> VoiceClient.TalkResult {
        ears.text = words
        mic.samples = samples ?? FakeMic.speech(seconds: 1.5)
        await client.talkBegan()
        let r = await client.talkEnded()
        await client.settle()
        return r
    }

    var note: VoiceNote { hosts.notes.current }
}

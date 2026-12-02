import Foundation
import HerdrVoiceCore

/// The `herdr-voice` note of one machine: the heard marks, the pin and the devices (`VoiceNote` in the Core holds what is in
/// it and how it changes).
public protocol NoteAccess: Sendable {
    func read() async throws -> VoiceNote
    /// Applies `mutate` to the current note and writes it, trying again when another device wrote in between.
    @discardableResult
    func update(_ mutate: @escaping @Sendable (inout VoiceNote) -> Void) async throws -> VoiceNote
}

/// The note through herdr-core's own calls (`doc.get`, `doc.set`) on a `hc connect` channel started on this Mac. For
/// another machine the calls carry `on`, so herdr-core forwards them. The same retry as the Core's `NoteStore`.
public struct HerdrCoreNotes: NoteAccess {
    public var machine: String?
    public var connect: HCConnect

    public init(machine: String?, connect: HCConnect) { self.machine = machine; self.connect = connect }

    private func params(_ p: [String: JSONValue]) -> [String: JSONValue] {
        var q = p
        if let machine { q["on"] = .string(machine) }
        return q
    }

    public func read() async throws -> VoiceNote { try await readVersioned().note }

    func readVersioned() async throws -> (note: VoiceNote, version: UInt64) {
        let r = try await connect.call("doc.get", params(["name": .string(VoiceNote.noteName)]))
        let v = r["value"] ?? .null
        return (VoiceNote(value: v.isNull ? nil : v), UInt64(r["version"]?.int ?? 0))
    }

    @discardableResult
    public func update(_ mutate: @escaping @Sendable (inout VoiceNote) -> Void) async throws -> VoiceNote {
        var attempt = 0
        while true {
            attempt += 1
            let (note, version) = try await readVersioned()
            var next = note
            mutate(&next)
            if next == note { return note }
            do {
                _ = try await connect.call("doc.set", params(["name": .string(VoiceNote.noteName), "value": next.jsonValue,
                                                              "version": .int(Int64(version))]))
                return next
            } catch let e as HCConnect.RPCFailure where e.kind == "conflict" {
                if attempt >= 30 { throw e }
                try await Task.sleep(nanoseconds: UInt64.random(in: 5_000_000...UInt64(20_000_000 + 5_000_000 * min(attempt, 12))))
            }
        }
    }
}

/// One JSON-RPC call to herdr-core over `hc connect` (one message per line): the channel is opened, greeted with `hello`,
/// given the call, and closed. Small and slow on purpose: it is used for the note only, a few times a minute.
public struct HCConnect: Sendable {
    public struct RPCFailure: Error, Equatable, LocalizedError {
        public var kind: String
        public var message: String
        public var errorDescription: String? { "herdr-core said: \(message)" }
    }

    /// herdr-core could not be asked at all: `hc` is not installed, or `hc connect` ended or stayed silent before answering
    /// (what it does when herdr-core is not running). `HerdrReach` reads these as "Herdr is not running".
    public enum Unreachable: Error, Equatable, LocalizedError {
        case notFound
        case noAnswer(String)
        public var errorDescription: String? {
            switch self {
            case .notFound: return "hc (herdr-core) was not found"
            case .noAnswer(let method): return "herdr-core did not answer \(method)"
            }
        }
    }

    /// The program and arguments that open a channel (`hc connect`).
    public var argv: [String]
    public var searchPath: String
    public var overrides: [String: String]
    public var timeout: Double

    public init(argv: [String] = ["hc", "connect"], searchPath: String = LocalRunner.defaultSearchPath,
                overrides: [String: String] = [:], timeout: Double = 15) {
        self.argv = argv; self.searchPath = searchPath; self.overrides = overrides; self.timeout = timeout
    }

    public func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        let runner = LocalRunner(searchPath: searchPath, overrides: overrides)
        guard let first = argv.first, let path = runner.locate(first) else { throw Unreachable.notFound }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        for (k, v) in overrides { env[k] = v }
        env.removeValue(forKey: "HC_TERMINAL_ID")
        let args = Array(argv.dropFirst()), environment = env, timeout = self.timeout
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<JSONValue, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try Self.session(path: path, args: args, env: environment, timeout: timeout,
                                                           calls: [("hello", ["generation": 1]), (method, params)]).last ?? .null })
            }
        }
    }

    /// Runs the calls in order on one channel and returns each result. Blocking; called off the main thread.
    static func session(path: String, args: [String], env: [String: String], timeout: Double,
                        calls: [(String, [String: JSONValue])]) throws -> [JSONValue] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.environment = env
        let inp = Pipe(), out = Pipe()
        p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        let lines = LineReader(out.fileHandleForReading)
        // a channel that has already ended makes the write fail with an error, not a SIGPIPE that would end the helper
        _ = fcntl(inp.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try p.run() } catch { throw Unreachable.noAnswer(calls.first?.0 ?? "hello") }
        defer {
            try? inp.fileHandleForWriting.close()
            if p.isRunning { p.terminate() }
            out.fileHandleForReading.readabilityHandler = nil
        }
        var results: [JSONValue] = []
        let deadline = Date().addingTimeInterval(timeout)
        for (n, call) in calls.enumerated() {
            let id = n + 1
            let req = JSONValue.object(["jsonrpc": "2.0", "id": .int(Int64(id)), "method": .string(call.0), "params": .object(call.1)])
            let bytes = try JSONEncoder().encode(req) + Data("\n".utf8)
            do { try inp.fileHandleForWriting.write(contentsOf: bytes) } catch { throw Unreachable.noAnswer(call.0) }
            while true {
                guard let line = lines.next(until: deadline) else { throw Unreachable.noAnswer(call.0) }
                guard let msg = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), msg["id"]?.int == Int64(id) else { continue }
                if let e = msg["error"], e.object != nil {
                    throw RPCFailure(kind: e["data"]?["kind"]?.string ?? "error", message: e["message"]?.string ?? "error")
                }
                results.append(msg["result"] ?? .null)
                break
            }
        }
        return results
    }
}

/// Lines from a pipe as they arrive, read with a deadline.
final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []
    private var ended = false
    private let signal = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self else { return }
            self.lock.lock()
            if d.isEmpty {
                self.ended = true; h.readabilityHandler = nil
            } else {
                self.buffer.append(d)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    self.lines.append(String(decoding: self.buffer[self.buffer.startIndex..<nl], as: UTF8.self))
                    self.buffer.removeSubrange(self.buffer.startIndex...nl)
                }
            }
            self.lock.unlock()
            self.signal.signal()
        }
    }

    /// The next line, or nil at the end of the output or when the deadline passes.
    func next(until deadline: Date) -> String? {
        while true {
            lock.lock()
            if !lines.isEmpty { let l = lines.removeFirst(); lock.unlock(); return l }
            if ended { lock.unlock(); return nil }
            lock.unlock()
            if signal.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut { return nil }
        }
    }
}

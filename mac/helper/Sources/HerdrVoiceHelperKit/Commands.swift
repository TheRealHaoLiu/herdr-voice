import Foundation

/// What a command printed and how it ended.
public struct CommandResult: Sendable, Equatable {
    /// The exit status; nil when the command could not be started.
    public var code: Int32?
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public init(code: Int32?, stdout: Data = Data(), stderr: Data = Data(), timedOut: Bool = false) {
        self.code = code; self.stdout = stdout; self.stderr = stderr; self.timedOut = timedOut
    }
    public var text: String { String(decoding: stdout, as: UTF8.self) }
    public var errorText: String { String(decoding: stderr, as: UTF8.self) }
    public var ok: Bool { code == 0 && !timedOut }
}

public struct CommandError: Error, Equatable, LocalizedError, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    public var description: String { message }
}

/// Runs one program with arguments (no shell) and optional standard input.
public protocol CommandRunner: Sendable {
    func run(_ argv: [String], input: Data?, timeout: Double) async throws -> CommandResult
}

extension CommandRunner {
    public func run(_ argv: [String], input: Data? = nil) async throws -> CommandResult {
        try await run(argv, input: input, timeout: 60)
    }
}

/// Runs programs on this Mac. A bare program name is looked up on `searchPath`; a name with a slash is used as it is.
/// The environment is the helper's own with `overrides` applied, without `HC_TERMINAL_ID` (the sender of a message is the
/// person, never a terminal the helper happens to be started from).
public struct LocalRunner: CommandRunner {
    /// Where programs are looked for. A GUI app gets a short `PATH`, so the usual places for `hc` and `herdr-app` are added.
    public var searchPath: String
    public var overrides: [String: String]

    public static let defaultSearchPath: String = {
        let home = NSHomeDirectory()
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    }()

    public init(searchPath: String = LocalRunner.defaultSearchPath, overrides: [String: String] = [:]) {
        self.searchPath = searchPath; self.overrides = overrides
    }

    /// The absolute path of a program, or nil when it is not found.
    public func locate(_ name: String) -> String? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        for dir in searchPath.split(separator: ":") where !dir.isEmpty {
            let p = String(dir) + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public func run(_ argv: [String], input: Data?, timeout: Double) async throws -> CommandResult {
        guard let first = argv.first else { throw CommandError("nothing to run") }
        guard let path = locate(first) else { throw CommandError("\(first) was not found") }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        for (k, v) in overrides { env[k] = v }
        env.removeValue(forKey: "HC_TERMINAL_ID")
        let environment = env
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<CommandResult, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = Array(argv.dropFirst())
                p.environment = environment
                let out = Pipe(), err = Pipe(), inp = Pipe()
                p.standardOutput = out; p.standardError = err
                p.standardInput = input == nil ? FileHandle.nullDevice : inp
                do { try p.run() } catch {
                    done.resume(throwing: CommandError("\(first) could not be started: \(error.localizedDescription)")); return
                }
                // Output is read on two threads while the input is written on a third, so no pipe can fill up and stall.
                let group = DispatchGroup()
                var outData = Data(), errData = Data()
                group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                if let input {
                    DispatchQueue.global().async {
                        try? inp.fileHandleForWriting.write(contentsOf: input)
                        try? inp.fileHandleForWriting.close()
                    }
                }
                let timedOut = Locked(false)
                let timer = DispatchWorkItem { if p.isRunning { timedOut.set(true); p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + max(0.1, timeout), execute: timer)
                p.waitUntilExit()
                timer.cancel()
                group.wait()
                done.resume(returning: CommandResult(code: p.terminationStatus, stdout: outData, stderr: errData, timedOut: timedOut.get()))
            }
        }
    }
}

/// Runs programs on another machine through herdr-core itself: `hc exec --on <machine> -- <argv>`, with the standard input
/// passed on. Never SSH from the helper.
public struct HerdrCoreRunner: CommandRunner {
    public var machine: String
    /// Where `hc` runs: this Mac.
    public var local: CommandRunner

    public init(machine: String, local: CommandRunner) { self.machine = machine; self.local = local }

    public func run(_ argv: [String], input: Data?, timeout: Double) async throws -> CommandResult {
        guard TerminalAddress.isSafeName(machine) else { throw CommandError("bad machine name") }
        return try await local.run(["hc", "exec", "--on", machine, "--"] + argv, input: input, timeout: timeout + 15)
    }
}

/// A value shared between threads behind a lock.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    func with<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

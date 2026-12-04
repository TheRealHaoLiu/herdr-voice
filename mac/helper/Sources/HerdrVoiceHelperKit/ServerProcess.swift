import Darwin
import Foundation

// Running the server as the helper's child (`ServerLaunch` says how): its own process group, a pipe that ends when the helper
// ends, the last lines it printed, whether its port answers, the retries, and the pairing call. The rules are in
// `LocalServer.swift`.

/// The last lines a process printed. Thread-safe. A line holding the secret it is given has it replaced.
public final class OutputTail: @unchecked Sendable {
    public let keep: Int
    private let lock = NSLock()
    private var lines: [String] = []
    private var partial = Data()

    public init(keep: Int = 40) { self.keep = keep }

    public func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        partial.append(data)
        while let nl = partial.firstIndex(of: 0x0A) {
            let line = String(decoding: partial[partial.startIndex..<nl], as: UTF8.self)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }   // blank lines push nothing out
            partial.removeSubrange(partial.startIndex...nl)
        }
        if partial.count > 4096 {   // a very long line without an end is kept in pieces
            lines.append(String(decoding: partial, as: UTF8.self)); partial.removeAll()
        }
        if lines.count > keep { lines.removeFirst(lines.count - keep) }
    }

    /// The last `n` lines that are not blank (with what has come of an unfinished line), the secret replaced.
    public func last(_ n: Int, hiding secret: String?) -> [String] {
        lock.lock()
        var all = lines
        if !partial.isEmpty { all.append(String(decoding: partial, as: UTF8.self)) }
        lock.unlock()
        let shown = all.map { Self.hide(secret, in: $0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return Array(shown.suffix(n))
    }

    public func contains(_ text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lines.contains { $0.contains(text) } || String(decoding: partial, as: UTF8.self).contains(text)
    }

    static func hide(_ secret: String?, in line: String) -> String {
        guard let s = secret, s.count >= 8 else { return line }
        return line.replacingOccurrences(of: s, with: "[access key]")
    }
}

/// Whether something accepts a connection on a loopback port.
public enum PortProbe {
    public static func answers(_ port: Int, timeout: Double = 0.5) -> Bool {
        guard (1...65535).contains(port) else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeout * 1000)) == 1 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }
}

/// One run of the server: the guard (`ServerLaunch.guardScript`) as the leader of a new process group, its standard input
/// the read end of a pipe whose write end only this object holds, its output going to `tail`.
public final class ServerChild: @unchecked Sendable {
    public let pid: pid_t
    public let started = Date()
    public let tail: OutputTail
    private let deathPipe = Locked<Int32>(-1)
    private let output: FileHandle

    /// The exit status of a wait: the code, or 128 + the signal.
    public static func code(of status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// Starts it. `onExit` is called once, off the main thread, with its process id and exit code, after what was left of
    /// its process group has been sent a TERM.
    public static func spawn(_ launch: ServerLaunch, tail: OutputTail,
                             onExit: @escaping @Sendable (pid_t, Int32) -> Void) throws -> ServerChild {
        var death: [Int32] = [-1, -1], out: [Int32] = [-1, -1]
        guard pipe(&death) == 0 else { throw CommandError("no pipe: \(String(cString: strerror(errno)))") }
        guard pipe(&out) == 0 else { close(death[0]); close(death[1]); throw CommandError("no pipe: \(String(cString: strerror(errno)))") }
        for fd in death + out { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }   // no other child of the helper gets either end
        _ = fcntl(death[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, death[0], 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, out[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, launch.directory)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // a new process group led by the guard; only the three descriptors above are passed; signals as new
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
                                             | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)
        var defaults = sigset_t(); sigemptyset(&defaults)
        for s in [SIGPIPE, SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGCHLD, SIGALRM, SIGUSR1, SIGUSR2] { sigaddset(&defaults, s) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var mask = sigset_t(); sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attr, &mask)

        let argv = [launch.executable] + launch.arguments
        let envp = launch.environment.map { "\($0.key)=\($0.value)" }
        var cArgs = argv.map { strdup($0) } + [nil]
        var cEnv = envp.map { strdup($0) } + [nil]
        defer { for p in cArgs { free(p) }; for p in cEnv { free(p) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, launch.executable, &actions, &attr, &cArgs, &cEnv)
        close(death[0]); close(out[1])
        guard rc == 0 else {
            close(death[1]); close(out[0])
            throw CommandError(String(cString: strerror(rc)))
        }
        let child = ServerChild(pid: pid, deathWrite: death[1], outRead: out[0], tail: tail)
        let thread = Thread {
            // seen without reaping, so the group's id cannot be taken by another process while what is left is signalled
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 && errno == EINTR {}
            kill(-pid, SIGTERM)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            child.releaseDeathPipe()
            onExit(pid, ServerChild.code(of: status))
        }
        thread.name = "herdr-voice server watch"
        thread.start()
        return child
    }

    private init(pid: pid_t, deathWrite: Int32, outRead: Int32, tail: OutputTail) {
        self.pid = pid; self.tail = tail
        deathPipe.set(deathWrite)
        output = FileHandle(fileDescriptor: outRead, closeOnDealloc: true)
        output.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { tail.append(d) }
        }
    }

    /// Sends a signal to the whole process group (the guard, the server and what they started).
    public func signalGroup(_ signal: Int32) { kill(-pid, signal) }

    /// Closes the helper's end of the pipe: the guard then stops the group by itself.
    public func releaseDeathPipe() {
        let fd = deathPipe.with { v -> Int32 in let f = v; v = -1; return f }
        if fd >= 0 { close(fd) }
    }

    /// The helper's end of the pipe, for the tests that hand it to another process to stand in for the helper.
    public var deathPipeDescriptor: Int32 { deathPipe.get() }

    deinit { releaseDeathPipe() }
}

/// Keeps the server running while it is wanted: starts it unless the port already answers, notices when it ends by itself,
/// tries again by `ServerRetryRule`, stops it (and waits until the port is free), and restarts it for a new port or mode.
public actor ServerSupervisor {
    public struct Setup: Sendable {
        /// Made at each start (the port and mode may have changed): the launch, or the phase that keeps it from starting.
        public var launch: @Sendable () -> Result<ServerLaunch, ServerPhaseBlock>
        /// The access key, to keep it out of the lines shown.
        public var secret: @Sendable () -> String?
        public var probe: @Sendable (Int) async -> Bool
        public var sleep: @Sendable (Double) async -> Void
        public var retry: ServerRetryRule
        /// How long the server may take to answer after it was started, and to end after a stop.
        public var startTimeout: Double
        public var stopTimeout: Double
        /// How often a port in use is looked at again.
        public var portRecheck: Double
        /// One line per event, for the event log (no secrets).
        public var log: @Sendable (String) -> Void
        public var onPhase: @Sendable (ServerPhase) -> Void

        public init(launch: @escaping @Sendable () -> Result<ServerLaunch, ServerPhaseBlock>,
                    secret: @escaping @Sendable () -> String? = { nil },
                    probe: @escaping @Sendable (Int) async -> Bool = { p in PortProbe.answers(p) },
                    sleep: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) },
                    retry: ServerRetryRule = ServerRetryRule(), startTimeout: Double = 30, stopTimeout: Double = 5,
                    portRecheck: Double = 10, log: @escaping @Sendable (String) -> Void = { _ in },
                    onPhase: @escaping @Sendable (ServerPhase) -> Void = { _ in }) {
            self.launch = launch; self.secret = secret; self.probe = probe; self.sleep = sleep; self.retry = retry
            self.startTimeout = startTimeout; self.stopTimeout = stopTimeout; self.portRecheck = portRecheck
            self.log = log; self.onPhase = onPhase
        }
    }

    public private(set) var phase: ServerPhase = .off
    public private(set) var wanted = false
    /// The child running now (tests).
    public var childPid: pid_t? { child?.pid }

    private let setup: Setup
    private var herdrDown = false
    private var child: ServerChild? { didSet { running.set(child) } }
    private nonisolated let running = Locked<ServerChild?>(nil)
    private var childPort = 0
    private var stopping = false
    private var tries = 0
    private var pending: Task<Void, Never>?
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    public init(_ setup: Setup) { self.setup = setup }

    /// The switch.
    public func setWanted(_ on: Bool) async {
        guard on != wanted else { return }
        wanted = on
        if on { tries = 0; await start() } else { pending?.cancel(); pending = nil; await stop(); set(.off) }
    }

    /// "Herdr is not running" stands or not. While it stands no server is started (one already running is left alone); when
    /// it clears, a server that waited for it starts.
    public func setHerdrDown(_ down: Bool) async {
        guard down != herdrDown else { return }
        herdrDown = down
        if !down, wanted, child == nil, phase == .needsHerdr { await start() }
    }

    /// A new port or mode: a running server is stopped and started again; one that waits (port in use, given up, a
    /// problem) is tried again at once.
    public func restart() async {
        guard wanted else { return }
        pending?.cancel(); pending = nil
        if child != nil { await stop() }
        tries = 0
        await start()
    }

    /// Stops the server: TERM to its whole process group, KILL after `stopTimeout`, then waits until its port is free.
    public func stop() async {
        guard let c = child else { return }
        stopping = true
        set(.stopping)
        c.signalGroup(SIGTERM)
        c.releaseDeathPipe()
        if !(await waitForExit(of: c, seconds: setup.stopTimeout)) {
            c.signalGroup(SIGKILL)
            _ = await waitForExit(of: c, seconds: 3)
        }
        setup.log("server: stopped")
        let port = childPort, until = Date().addingTimeInterval(setup.stopTimeout)
        while Date() < until, await setup.probe(port) { await setup.sleep(0.1) }
        stopping = false
        if !wanted { set(.off) }
    }

    /// For quitting: TERM to the group and the pipe closed, at once, from any thread, without waiting (the guard finishes
    /// the job, and the pipe would end with the helper anyway).
    public nonisolated func stopAtQuit() {
        let c = running.get()
        c?.signalGroup(SIGTERM); c?.releaseDeathPipe()
    }

    // MARK: inside

    private func set(_ p: ServerPhase) {
        guard p != phase else { return }
        phase = p
        setup.onPhase(p)
    }

    private func start() async {
        guard wanted, child == nil else { return }
        pending?.cancel(); pending = nil
        if herdrDown { set(.needsHerdr); return }
        let launch: ServerLaunch
        switch setup.launch() {
        case .failure(let block): set(block.phase); return
        case .success(let l): launch = l
        }
        if await setup.probe(launch.port) {
            if phase != .portInUse(launch.port) { setup.log("server: port \(launch.port) in use by another server; not started") }
            set(.portInUse(launch.port))
            pending = Task { [weak self, recheck = setup.portRecheck, sleep = setup.sleep] in
                await sleep(recheck)
                guard !Task.isCancelled else { return }
                await self?.startAgain()
            }
            return
        }
        let tail = OutputTail()
        let c: ServerChild
        do {
            c = try ServerChild.spawn(launch, tail: tail) { [weak self] pid, code in Task { await self?.ended(pid: pid, code: code) } }
        } catch {
            setup.log("server: could not be started: \(error.localizedDescription)")
            set(.cannotStart(error.localizedDescription)); return
        }
        child = c; childPort = launch.port
        setup.log("server: started on port \(launch.port)")
        set(.starting)
        let port = launch.port, timeout = setup.startTimeout
        pending = Task { [weak self, probe = setup.probe, sleep = setup.sleep] in
            let end = Date().addingTimeInterval(timeout)
            while !Task.isCancelled, Date() < end {
                guard let self, await self.isCurrent(c) else { return }
                if c.tail.contains("herdr-voice ready"), await probe(port) { await self.ready(c); return }
                await sleep(0.2)
            }
        }
    }

    private func startAgain() async { await start() }

    private func isCurrent(_ c: ServerChild) -> Bool { child === c }

    private func ready(_ c: ServerChild) {
        guard child === c, !stopping else { return }
        set(.running)
    }

    private func waitForExit(of c: ServerChild, seconds: Double) async -> Bool {
        if child !== c { return true }
        let timer = Task { [weak self, sleep = setup.sleep] in
            await sleep(seconds)
            guard !Task.isCancelled else { return }   // a cancelled timer must not wake a later wait
            await self?.wakeExitWaiters()
        }
        await withCheckedContinuation { exitWaiters.append($0) }
        timer.cancel()
        return child !== c
    }

    private func wakeExitWaiters() {
        let w = exitWaiters; exitWaiters = []
        for c in w { c.resume() }
    }

    private func ended(pid: pid_t, code: Int32) async {
        guard let c = child, c.pid == pid else { return }
        child = nil
        pending?.cancel(); pending = nil
        wakeExitWaiters()
        if stopping { return }   // `stop` goes on from here
        let lines = c.tail.last(ServerWords.shownLines, hiding: setup.secret())
        setup.log("server: exited with code \(code)")
        guard wanted else { set(.off); return }
        let (decision, now) = setup.retry.afterExit(triesSoFar: tries, ranFor: Date().timeIntervalSince(c.started))
        tries = now
        switch decision {
        case .giveUp:
            setup.log("server: stopped by itself \(setup.retry.maxRetries + 1) times; stays off")
            set(.gaveUp(code: code, lines: lines))
        case .retry(let attempt, let after):
            setup.log("server: retry \(attempt) of \(setup.retry.maxRetries) in \(Int(after.rounded())) s")
            set(.retrying(attempt: attempt, of: setup.retry.maxRetries, code: code, lines: lines))
            pending = Task { [weak self, sleep = setup.sleep] in
                await sleep(after)
                guard !Task.isCancelled else { return }
                await self?.startAgain()
            }
        }
    }
}

/// What keeps the server from being started at all.
public enum ServerPhaseBlock: Error, Equatable, Sendable {
    case noKit, noRuntime

    public var phase: ServerPhase {
        switch self { case .noKit: return .noKit; case .noRuntime: return .noRuntime }
    }
}

/// The calls to the running server that this Mac makes about pairing: `POST /api/pair-code` for a one-time code, and (for
/// the approval a device needs) `GET /api/pair-requests` and `POST /api/pair-requests/answer`, and the list of paired devices
/// with the removal of one. All of them come from this Mac,
/// with the key, trusting the state folder's certificate authority, the way the speech link calls the server.
public enum ServerPairing {
    public static func link(state: ServerStateFolder, port: Int) async throws -> PairingLink {
        let (code, data) = try await call(state: state, port: port, path: "/api/pair-code", method: "POST", body: nil)
        guard code == 200 else { throw failure(code, data) }
        guard let link = PairingLink.parse(data) else { throw SpeechServerError.unreadable }
        return link
    }

    /// The devices that scanned a code and wait for an answer (only the pending ones).
    public static func requests(state: ServerStateFolder, port: Int) async throws -> [PairRequest] {
        let (code, data) = try await call(state: state, port: port, path: "/api/pair-requests", method: "GET", body: nil)
        guard code == 200 else { throw failure(code, data) }
        guard let list = PairRequest.parseList(data) else { throw SpeechServerError.unreadable }
        return list
    }

    /// Allow or deny one request. A request that is gone (it ran out, or was answered) is an error with the server's words.
    public static func answer(state: ServerStateFolder, port: Int, request: String, allow: Bool) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["request": request, "allow": allow] as [String: Any])
        let (code, data) = try await call(state: state, port: port, path: "/api/pair-requests/answer", method: "POST", body: body)
        guard code == 200 else { throw failure(code, data) }
    }

    /// The paired devices (`GET /api/devices`): name and when each was last seen, never a key.
    public static func devices(state: ServerStateFolder, port: Int) async throws -> [PairedDevice] {
        let (code, data) = try await call(state: state, port: port, path: "/api/devices", method: "GET", body: nil)
        guard code == 200 else { throw failure(code, data) }
        guard let list = PairedDevice.parseList(data) else { throw SpeechServerError.unreadable }
        return list
    }

    /// Cuts one device off (`POST /api/devices/remove`); it takes effect at that device's next request. A device that is gone is an error with the server's words.
    public static func remove(state: ServerStateFolder, port: Int, device: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["id": device] as [String: Any])
        let (code, data) = try await call(state: state, port: port, path: "/api/devices/remove", method: "POST", body: body)
        guard code == 200 else { throw failure(code, data) }
    }

    private static func failure(_ code: Int, _ data: Data) -> Error {
        if code == 401 { return SpeechServerError.keyRefused }
        let said = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        return CommandError(said ?? "The server answered \(code).")
    }

    private static func call(state: ServerStateFolder, port: Int, path: String, method: String, body: Data?) async throws -> (Int, Data) {
        let key = try state.key()
        _ = try state.authority()
        guard let url = URL(string: "https://127.0.0.1:\(port)\(path)") else { throw SpeechServerError.unreadable }
        let pin = PinnedAuthority(state: state)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: pin, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = method
        req.setValue(key, forHTTPHeaderField: "x-voice-key")
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "content-type") }
        do {
            let (data, response) = try await session.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw HTTPSpeechServer.reason(error, pinRefused: pin.refusedLately())
        }
    }
}

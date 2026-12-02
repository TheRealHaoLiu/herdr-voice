import Foundation

// The voice server (`server/`) run by the helper as its own child: what the bundle carries, which `bun` runs it, its
// arguments and environment, its port and mode, what the settings window and the menu say about it, the retry rule, and the
// pairing link. All of it is decided here, without AppKit; `ServerProcess.swift` runs the process.

/// Where the server listens: "local" (this Mac only) or "network" (also this Mac's address on the local network, for phones
/// and handhelds). The state folder's `mode` file, as `herdr-voice-server mode` writes it.
public enum ServerMode: String, Equatable, Sendable, CaseIterable {
    case local, network

    public var title: String {
        switch self {
        case .local: return "This Mac only"
        case .network: return "This Mac and the local network"
        }
    }
}

/// The server's port, mode and network address, read by the server's own rules (environment first, then the state folder),
/// and saved the way `herdr-voice-server port|mode` saves them.
public struct ServerSettings: Equatable, Sendable {
    public static let defaultPort = 8443
    /// What `herdr-voice-server port` accepts.
    public static let ports = 1024...65534

    public var port: Int
    public var mode: ServerMode
    /// The network address the server's `setup` found and recorded (`address`); nil in the local mode or before it ran.
    public var address: String?

    public init(port: Int = ServerSettings.defaultPort, mode: ServerMode = .local, address: String? = nil) {
        self.port = port; self.mode = mode; self.address = address
    }

    /// As `server.ts` and `bin/herdr-voice-server` read them: `HERDR_VOICE_PORT` / `HERDR_VOICE_MODE` / `HERDR_VOICE_BIND`
    /// when set (tests and trials), else the state folder's `port` (absent or out of range: 8443), `mode` and `address`.
    public static func read(state: ServerStateFolder, environment env: [String: String]) -> ServerSettings {
        func file(_ name: String) -> String? {
            (try? String(contentsOf: state.folder.appendingPathComponent(name), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func set(_ k: String) -> String? { env[k].flatMap { $0.isEmpty ? nil : $0 } }
        var port = defaultPort
        if let e = set("HERDR_VOICE_PORT"), let n = Int(e), (1...65535).contains(n) { port = n }
        else if let f = file("port"), let n = Int(f), ports.contains(n) { port = n }
        let mode: ServerMode = (set("HERDR_VOICE_MODE") ?? file("mode")) == "network" ? .network : .local
        let address = mode == .network ? (set("HERDR_VOICE_BIND") ?? file("address")).flatMap { $0.isEmpty ? nil : $0 } : nil
        return ServerSettings(port: port, mode: mode, address: address)
    }

    /// A port typed in the settings window, by `herdr-voice-server port`'s rule (four or five digits, 1024 to 65534).
    public static func port(from text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard (4...5).contains(t.count), t.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(t), ports.contains(n) else { return nil }
        return n
    }

    public static func save(port: Int, in state: ServerStateFolder) throws {
        guard ports.contains(port) else { throw CommandError("The port must be a number from 1024 to 65534.") }
        try write("\(port)\n", "port", state)
    }

    public static func save(mode: ServerMode, in state: ServerStateFolder) throws {
        try write("\(mode.rawValue)\n", "mode", state)
    }

    private static func write(_ text: String, _ name: String, _ state: ServerStateFolder) throws {
        try FileManager.default.createDirectory(at: state.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: state.folder.appendingPathComponent(name), options: .atomic)
    }

    /// The web page on this Mac.
    public var pageAddress: String { "https://127.0.0.1:\(port)/" }

    /// Where it listens, in the words of the server's own `status`.
    public var whereWords: String {
        if mode == .network {
            if let a = address, a != "127.0.0.1" { return "\(pageAddress) and https://\(a):\(port)/" }
            if address == nil { return "\(pageAddress) and on the local network" }
        }
        return "\(pageAddress) (this Mac only)"
    }

    public static let portNote = "After a change, each device needs the new address."
    public static let modeNote = "The local network is for phones and handhelds. Switching to it may make a new certificate, "
        + "which paired devices then have to install again."
    public static let portRefused = "The port must be a number from 1024 to 65534."
}

/// The server's files inside the app bundle (`Contents/Resources/server-kit`), in the layout the server expects: `server/`
/// (with `bin/`), `host/`, `programs/`, and `bin/bun` when the build machine had one.
public struct ServerKit: Equatable, Sendable {
    public var root: URL
    public init(root: URL) { self.root = root }

    public static let folderName = "server-kit"

    /// The kit in a bundle's resources; nil when this build carries none.
    public static func inBundle(resources: URL?) -> ServerKit? {
        guard let r = resources else { return nil }
        let kit = ServerKit(root: r.appendingPathComponent(folderName, isDirectory: true))
        return kit.isComplete ? kit : nil
    }

    public var serverFolder: URL { root.appendingPathComponent("server", isDirectory: true) }
    public var runScript: URL { serverFolder.appendingPathComponent("bin/herdr-voice-server") }
    public var bundledBun: URL { root.appendingPathComponent("bin/bun") }

    /// Everything the server reads at its start is there.
    public var isComplete: Bool {
        let fm = FileManager.default
        return ["server/bin/herdr-voice-server", "server/bin/setup", "server/server.ts", "server/core.ts", "server/rules.ts",
                "server/speech.ts", "server/index.html", "host/hear", "host/say", "host/instruction"]
            .allSatisfy { fm.fileExists(atPath: root.appendingPathComponent($0).path) }
            && fm.fileExists(atPath: root.appendingPathComponent("programs").path)
    }
}

/// The `bun` that runs the server: the one the bundle carries, else one installed on this Mac.
public enum ServerRuntime: Equatable, Sendable {
    case bundled(String)
    case machine(String)

    public var path: String {
        switch self { case .bundled(let p), .machine(let p): return p }
    }

    /// The places a `bun` on this Mac is looked for: where the helper looks for `hc`, and bun's own installer's folder.
    public static func machineFolders(home: String) -> [String] {
        [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", home + "/.bun/bin"]
    }

    public static func find(kit: ServerKit, home: String,
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> ServerRuntime? {
        if isExecutable(kit.bundledBun.path) { return .bundled(kit.bundledBun.path) }
        for dir in machineFolders(home: home) where isExecutable(dir + "/bun") { return .machine(dir + "/bun") }
        return nil
    }
}

/// How the helper starts the server: `bin/herdr-voice-server run` (the foreground form; it makes the key and the certificate
/// with `bin/setup` and keeps the home check of the network mode), inside a small guard (`guardScript`) that stops it, with
/// everything it started, when the helper is gone.
public struct ServerLaunch: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var directory: String
    public var port: Int

    /// The guard, run by `/bin/bash -c`. Its standard input is a pipe whose other end only the helper holds and never writes
    /// to, so the pipe ends when the helper ends, however it ends (a quit, a crash, a kill). Then the guard signals its whole
    /// process group (the helper makes one for it), which is the server and everything it started. Otherwise it waits for
    /// the server and ends with its status. A TERM (the helper's own stop goes to the whole group) is passed on.
    public static let guardScript = #"""
    exec 3<&0 </dev/null
    "$@" 3<&- &
    child=$!
    ( while read -r _ <&3; do :; done; kill -TERM -- -$$ 2>/dev/null ) &
    watcher=$!
    exec 3<&-
    trap 'kill -TERM "$child" 2>/dev/null' TERM INT HUP
    code=0
    while :; do
      wait "$child"; code=$?
      kill -0 "$child" 2>/dev/null || break
    done
    kill "$watcher" 2>/dev/null
    exit "$code"
    """#

    /// The `PATH` of the server: the folder of the `bun` in use first, then the folder of `HERDR_VOICE_HC` when that names a
    /// program (so the run script finds the same `hc` the server is told to use), then the places the helper looks for
    /// `hc` (`openssl` is in /usr/bin, `ffmpeg` usually in Homebrew's folder), then bun's installer's folder.
    public static func searchPath(bun: String, hc: String?, home: String) -> String {
        var dirs = [(bun as NSString).deletingLastPathComponent]
        if let hc, hc.hasPrefix("/") { dirs.append((hc as NSString).deletingLastPathComponent) }
        dirs += ServerRuntime.machineFolders(home: home)
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }

    /// The helper's own environment, with `PATH` set as above, `HERDR_VOICE_STATE` set to the server state folder the speech
    /// worker uses (so the two always agree; the helper's own `HERDR_VOICE_STATE`, its device-id folder, is not passed on),
    /// every other `HERDR_VOICE_*` the helper was started with passed through unchanged, and `HC_TERMINAL_ID` removed (the
    /// server speaks for the person, never for a terminal the helper was started from).
    public static func make(kit: ServerKit, bun: String, state: ServerStateFolder, helperEnvironment: [String: String],
                            home: String, port: Int) -> ServerLaunch {
        var env = helperEnvironment
        env.removeValue(forKey: "HC_TERMINAL_ID")
        env["HERDR_VOICE_STATE"] = state.folder.path
        env["PATH"] = searchPath(bun: bun, hc: helperEnvironment["HERDR_VOICE_HC"], home: home)
        if env["HOME"] == nil { env["HOME"] = home }
        return ServerLaunch(executable: "/bin/bash",
                            arguments: ["-c", guardScript, "herdr-voice-guard", "/bin/bash", kit.runScript.path, "run"],
                            environment: env, directory: kit.serverFolder.path, port: port)
    }
}

/// Where the server process is.
public enum ServerPhase: Equatable, Sendable {
    case off
    case starting
    case running
    case stopping
    /// Something the helper did not start already answers on the port; the helper's speech worker works with that one.
    case portInUse(Int)
    /// It ended by itself; another try comes after a pause. The lines are the last it printed (never the access key).
    case retrying(attempt: Int, of: Int, code: Int32, lines: [String])
    /// It ended by itself after every try; it stays off.
    case gaveUp(code: Int32, lines: [String])
    /// "Herdr is not running" stands: the server is not started until Herdr is back.
    case needsHerdr
    /// No `bun` in the bundle and none on this Mac.
    case noRuntime
    /// This build carries no server.
    case noKit
    case cannotStart(String)

    public var isRunning: Bool { self == .running }
}

/// What the settings window and the menu say about the server.
public enum ServerWords {
    public static let needsHerdr = "The server needs Herdr, which is not running. It starts when Herdr is back."
    public static let noRuntime = "No bun was found: this build carries none and none is installed on this Mac. "
        + "The server runs on bun; install it (bun.sh) or use a build that carries it."
    public static let noKit = "This build of the helper does not carry the server."

    /// The status line under the switch.
    public static func line(_ p: ServerPhase, _ s: ServerSettings) -> String {
        switch p {
        case .off: return "Stopped"
        case .starting: return "Starting…"
        case .stopping: return "Stopping…"
        case .running: return "Running at \(s.whereWords)"
        case .portInUse(let port):
            return "Port \(port) is in use by another server, so this one was not started. Speech for the server works with that one."
        case .retrying(let n, let of, let code, let lines):
            return withLines("The server stopped by itself (exit \(code)). Trying again (\(n) of \(of))…", lines)
        case .gaveUp(let code, let lines):
            return withLines("The server stopped by itself (exit \(code)), also after three more tries, and stays off. "
                             + "Switch it off and on to try again.", lines)
        case .needsHerdr: return needsHerdr
        case .noRuntime: return noRuntime
        case .noKit: return noKit
        case .cannotStart(let why): return "The server could not be started: \(why)"
        }
    }

    /// The short status line in the menu.
    public static func short(_ p: ServerPhase, _ s: ServerSettings) -> String {
        switch p {
        case .off: return "Server: stopped"
        case .starting: return "Server: starting…"
        case .stopping: return "Server: stopping…"
        case .running: return "Server: running on port \(s.port) (\(s.mode == .local ? "this Mac only" : "also the local network"))"
        case .portInUse(let port): return "Server: port \(port) in use by another server"
        case .retrying(let n, let of, _, _): return "Server: stopped by itself, trying again (\(n) of \(of))"
        case .gaveUp: return "Server: stopped by itself, stays off"
        case .needsHerdr: return "Server: needs Herdr, which is not running"
        case .noRuntime: return "Server: no bun found"
        case .noKit: return "Server: not in this build"
        case .cannotStart: return "Server: could not be started"
        }
    }

    public static func isProblem(_ p: ServerPhase) -> Bool {
        switch p {
        case .off, .starting, .stopping, .running: return false
        default: return true
        }
    }

    /// The most lines of the server's output a status shows, and how long each may be.
    public static let shownLines = 3, lineLength = 160

    static func withLines(_ head: String, _ lines: [String]) -> String {
        let tail = lines.suffix(shownLines).map { $0.count > lineLength ? String($0.prefix(lineLength - 1)) + "…" : $0 }
        return tail.isEmpty ? head : head + "\n" + tail.joined(separator: "\n")
    }
}

/// Another try after the server ended by itself: at most `maxRetries`, `delay` seconds apart. A run that lasted
/// `steadyAfter` seconds or more counts as a good one, so the tries start again from none.
public struct ServerRetryRule: Equatable, Sendable {
    public var maxRetries: Int
    public var delay: Double
    public var steadyAfter: Double

    public init(maxRetries: Int = 3, delay: Double = 3, steadyAfter: Double = 60) {
        self.maxRetries = maxRetries; self.delay = delay; self.steadyAfter = steadyAfter
    }

    public enum Decision: Equatable, Sendable {
        case retry(attempt: Int, after: Double)
        case giveUp
    }

    /// What to do after an end by itself, given the tries made since the last good run and how long this run lasted; and
    /// the tries made after it.
    public func afterExit(triesSoFar: Int, ranFor: Double) -> (decision: Decision, tries: Int) {
        let before = ranFor >= steadyAfter ? 0 : triesSoFar
        guard before < maxRetries else { return (.giveUp, before) }
        return (.retry(attempt: before + 1, after: delay), before + 1)
    }
}

/// The remembered on/off of the server (`defaults` key `serverOn`; a fresh install: off).
public enum ServerSwitchSetting {
    public static let key = "serverOn"
    public static func isOn(_ store: SettingsStore) -> Bool { (store.object(forKey: key) as? Bool) ?? false }
    public static func set(_ on: Bool, _ store: SettingsStore) { store.set(on, forKey: key) }
}

/// A one-time pairing link from the server's `/api/pair-code` (`server/README.md`, "Pairing"): `url` is what the page and
/// the handheld open (`https://<address>:<port>/#pair=<code>`), `cert_url` the certificate authority for a first install.
public struct PairingLink: Equatable, Sendable {
    public var url: String
    public var certURL: String?
    public var expiresIn: Int

    public init(url: String, certURL: String? = nil, expiresIn: Int = 120) {
        self.url = url; self.certURL = certURL; self.expiresIn = expiresIn
    }

    /// The server's answer; nil when it is not a pairing link.
    public static func parse(_ data: Data) -> PairingLink? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let url = o["url"] as? String,
              url.hasPrefix("https://"), let hash = url.range(of: "#pair="), !url[hash.upperBound...].isEmpty else { return nil }
        let cert = (o["cert_url"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil }
        return PairingLink(url: url, certURL: cert, expiresIn: (o["expires_in"] as? Int) ?? 120)
    }

    /// The link's address without the code: what is written under the QR code.
    public var address: String {
        guard let hash = url.range(of: "#") else { return url }
        return String(url[..<hash.lowerBound])
    }

    /// How long the code lasts, in words.
    public var lasts: String {
        if expiresIn % 60 == 0 {
            let m = expiresIn / 60
            return m == 1 ? "one minute" : m == 2 ? "two minutes" : "\(m) minutes"
        }
        return "\(expiresIn) seconds"
    }

    /// The lines under the QR code.
    public var words: [String] {
        var out = [address, "Scan it with the phone or handheld. The code works once, within \(lasts)."]
        if let c = certURL { out.append("First time on that device? Install the certificate from \(c) first.") }
        return out
    }
}

/// What the "Connect a Device" window shows.
public enum ConnectDeviceContent: Equatable, Sendable {
    /// The local mode: no phone or handheld can reach the server.
    case localMode
    /// The network mode, but the server is not running.
    case serverOff
    case asking
    case link(PairingLink)
    case failed(String)

    public static func make(mode: ServerMode, running: Bool, link: PairingLink?, failure: String?) -> ConnectDeviceContent {
        guard mode == .network else { return .localMode }
        guard running else { return .serverOff }
        if let failure { return .failed(failure) }
        return link.map(ConnectDeviceContent.link) ?? .asking
    }

    public static let title = "Connect a Device"

    public var heading: String {
        switch self {
        case .localMode: return "The server listens on this Mac only"
        case .serverOff: return "The server is not running"
        case .asking: return "Asking the server for a code…"
        case .link: return "Open this link on the device"
        case .failed: return "No pairing code"
        }
    }

    public var text: String {
        switch self {
        case .localMode:
            return "To connect a phone or a handheld, the server has to listen on the local network too: choose "
                + "“\(ServerMode.network.title)” under Server in the settings. A browser on this Mac can use the web page "
                + "now, with the access key."
        case .serverOff: return "Switch the server on in the settings, then come back here for a pairing code."
        case .asking: return ""
        case .link(let l): return l.words.dropFirst().joined(separator: " ")
        case .failed(let why): return why
        }
    }
}

/// The Server section of the settings window.
public struct ServerSection: Equatable, Sendable {
    public var on: Bool
    public var status: String
    public var problem: Bool
    public var port: Int
    public var mode: ServerMode
    /// "Open the Web Page" can do something.
    public var running: Bool
    /// The state folder has an access key to copy.
    public var hasKey: Bool

    public init(on: Bool, status: String, problem: Bool, port: Int, mode: ServerMode, running: Bool, hasKey: Bool) {
        self.on = on; self.status = status; self.problem = problem; self.port = port; self.mode = mode
        self.running = running; self.hasKey = hasKey
    }

    public static let off = ServerSection(on: false, status: "Stopped", problem: false, port: ServerSettings.defaultPort,
                                          mode: .local, running: false, hasKey: false)

    public static func make(on: Bool, phase: ServerPhase, settings: ServerSettings, hasKey: Bool) -> ServerSection {
        ServerSection(on: on, status: ServerWords.line(phase, settings), problem: ServerWords.isProblem(phase), port: settings.port,
                      mode: settings.mode, running: phase.isRunning, hasKey: hasKey)
    }
}

extension ServerStateFolder {
    /// The folder holds an access key (looked at without reading it).
    public var hasKey: Bool {
        let a = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("psk").path)
        return ((a?[.size] as? NSNumber)?.intValue ?? 0) > 0
    }
}

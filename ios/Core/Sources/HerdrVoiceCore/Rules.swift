import Foundation

/// Which pin wins when machines disagree, and who speaks.
public enum PinRule {
    /// The newest pin. Equal times are settled by device id so every device picks the same one.
    public static func newest(_ pins: [Pin?]) -> Pin? {
        var best: Pin?
        for case let p? in pins {
            guard let b = best else { best = p; continue }
            if p.at > b.at || (p.at == b.at && (p.device ?? "") > (b.device ?? "")) { best = p }
        }
        return best
    }

    /// On connecting: the newest pin over all the machines' notes, and the machines whose note differs
    /// and should be given it.
    public static func reconcile(_ pinsByMachine: [String: Pin?]) -> (winner: Pin?, toUpdate: [String]) {
        let winner = newest(Array(pinsByMachine.values))
        guard let w = winner else { return (nil, []) }
        let stale = pinsByMachine.filter { $0.value != w }.map(\.key).sorted()
        return (w, stale)
    }
}

public enum SpeakerRule {
    /// A device counts as online while it refreshed its `seen` time within this window.
    public static let presenceWindowMs: Int64 = 120_000

    /// For a new agent line in a thread:
    /// 1. a pinned device speaks, for every thread;
    /// 2. otherwise the device the person last spoke to that thread from;
    /// 3. with neither, or when that device is offline, nobody speaks.
    public static func speakingDevice(pin: Pin?, marks: ThreadMarks?, devices: [String: DeviceInfo],
                                      now: Int64, window: Int64 = presenceWindowMs) -> String? {
        let candidate = pin?.device ?? marks?.from
        guard let id = candidate, let d = devices[id], now - d.seen <= window else { return nil }
        return id
    }

    /// Whether `me` should read the thread's new lines aloud, before the phone's own
    /// "only the open thread speaks" rule.
    public static func shouldSpeak(me: String, pin: Pin?, marks: ThreadMarks?, devices: [String: DeviceInfo], now: Int64) -> Bool {
        speakingDevice(pin: pin, marks: marks, devices: devices, now: now) == me
    }
}

/// The program descriptions shipped with the app (`programs/`, the same files installed on every machine). The app reads
/// only which actions a program has; the keys themselves are pressed by `hear` on the machine.
public enum ProgramDescriptions {
    /// The `key=value` lines of each description: the last line for a key wins, `#` lines are comments.
    static let all: [String: [String: String]] = {
        var out: [String: [String: String]] = [:]
        for f in (try? VoiceHost.programFiles()) ?? [] {
            var kv: [String: String] = [:]
            for l in String(decoding: f.data, as: UTF8.self).split(whereSeparator: { $0.isNewline }) {
                let t = l.trimmingCharacters(in: .whitespaces)
                guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { continue }
                kv[String(t[..<eq]).trimmingCharacters(in: .whitespaces)] = String(t[t.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
            out[f.name] = kv
        }
        return out
    }()
    /// Whether the description of `app` gives a non-empty value for `key` (`allow`, `deny`, `now`, `slash`).
    public static func has(_ key: String, app: String?) -> Bool {
        guard let app, let v = all[app]?[key] else { return false }
        return !v.isEmpty
    }
    /// A permission prompt of this program can be answered from the app.
    public static func canAnswer(app: String?) -> Bool { has("allow", app: app) && has("deny", app: app) }
    /// Send now is offered for this program.
    public static func canSendNow(app: String?) -> Bool { has("now", app: app) }
}

/// What a blocked terminal is asking.
public struct PermissionRequest: Sendable, Equatable {
    public var terminal: String
    public var app: String?
    /// What is being asked, e.g. `Bash: ls`, with herdr-core's leading "approve" removed and white space tidied, cut for
    /// showing. Only for reading: it is never what an Allow names.
    public var what: String
    /// The request exactly as herdr-core gave it: what an Allow names as the request the person was shown. `hear` does its
    /// own comparing, so the app changes nothing here (`HearCall.answer` only makes it one line).
    public var request: String
    public var canAnswer: Bool

    public init?(terminal: Terminal) {
        guard let s = terminal.status, s.state == "blocked", s.kind == "permission" else { return nil }
        self.terminal = terminal.address
        self.app = s.app
        self.request = s.msg ?? ""
        var w = request.replacingOccurrences(of: #"^\s*approve\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        w = w.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        self.what = String(w.prefix(400))
        self.canAnswer = ProgramDescriptions.canAnswer(app: s.app)
    }
}

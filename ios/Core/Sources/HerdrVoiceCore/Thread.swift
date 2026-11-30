import Foundation

// The thread and the list. Pure rules with no interface, so they can be tested.

// MARK: - Local network (B1) and the reasons a machine cannot be reached (C11)

public enum LocalNetwork {
    /// An address on the person's own network: a private or link-local IPv4 address, a unique-local or
    /// link-local IPv6 address, a `.local`, `.lan`, `.home` or `.internal` name, or a bare name with no dot.
    /// Only for such an address does a failed connection suggest that iOS has not allowed local network access.
    public static func isLocalAddress(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        if h.isEmpty { return false }
        if h.contains(":") {   // IPv6
            return h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb")
                || h.hasPrefix("fc") || h.hasPrefix("fd") || h == "::1"
        }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ Int($0) != nil }) {
            let n = parts.compactMap { Int($0) }
            if n[0] == 10 || n[0] == 127 { return true }
            if n[0] == 192 && n[1] == 168 { return true }
            if n[0] == 172 && (16...31).contains(n[1]) { return true }
            if n[0] == 169 && n[1] == 254 { return true }
            return false
        }
        if !h.contains(".") { return true }
        return [".local", ".lan", ".home", ".internal", ".home.arpa"].contains { h.hasSuffix($0) }
    }

    /// The failure iOS gives when the app may not reach devices on the local network: the socket cannot
    /// connect ("No route to host", errno 65, sometimes "network is unreachable", errno 51) or never answers.
    public static func looksBlocked(_ error: Error, host: String) -> Bool {
        guard isLocalAddress(host) else { return false }
        switch error as? SSHError {
        case .connectFailed(let m)?: return isUnreachableText(m)
        case .timedOut?: return true
        default: return false
        }
    }

    static func isUnreachableText(_ m: String) -> Bool {
        let t = m.lowercased()
        return t.contains("no route to host") || t.contains("errno: 65") || t.contains("errno 65") || t.contains("ehostunreach")
            || t.contains("network is unreachable") || t.contains("errno: 51") || t.contains("errno 51") || t.contains("enetunreach")
            || t.contains("connecttimeout") || t.contains("connect timeout") || t.contains("timed out")
    }

    /// What the screen says when this is the likely cause.
    public static let explanation =
        "iOS asks once whether Herdr Voice may reach devices on your local network, and until you allow it a machine at home cannot be reached. " +
        "If you did not see the question or answered Don't Allow, turn it on in Settings, Privacy & Security, Local Network, Herdr Voice. " +
        "The app tries again by itself when you come back to it."
}

/// A machine that cannot be reached, in plain words (C11).
public enum Unreachable {
    public static func reason(_ error: Error, host: String) -> String {
        if let e = error as? SSHError {
            switch e {
            case .connectFailed(let m):
                let t = m.lowercased()
                if t.contains("connection refused") || t.contains("errno: 61") || t.contains("econnrefused") {
                    return "Nothing is listening for SSH at that address (the connection was refused). Check that Remote Login is on."
                }
                if isNoRoute(t) {
                    return LocalNetwork.isLocalAddress(host)
                        ? "There is no route to that address. The machine may be off or on another network, or this phone may not be allowed on the local network."
                        : "There is no route to that address. The machine may be off or on another network."
                }
                if t.contains("timed out") || t.contains("connecttimeout") { return "The machine did not answer in time. It may be off or asleep, or on another network." }
                return e.description
            case .timedOut: return "The machine did not answer in time. It may be off or asleep, or on another network."
            case .closed: return "The connection to the machine was lost."
            case .herdrNotFound: return "The machine answers, but herdr-core is not installed there or not on its path."
            case .authenticationFailed: return "The machine does not accept this phone's key."
            default: return e.description
            }
        }
        if let e = error as? RPCError { return Delivery.reason(e) }
        return PlainError.message(error)
    }
    private static func isNoRoute(_ t: String) -> Bool {
        t.contains("no route to host") || t.contains("errno: 65") || t.contains("network is unreachable") || t.contains("errno: 51")
    }
}

// MARK: - What the agent wrote during a turn (C2)

public enum TurnText {
    public static let maxLines = 45

    /// What the session wrote since the person's last message: the text after the last `[voice` line on its
    /// screen. With no such line (a slash command, or it scrolled too far back) it is the end of the screen. The
    /// input box drawn at the bottom is not something the agent wrote and is cut off. Lines that run the speak
    /// command are left out: their words are already in the thread. At most the last 45 lines; nil when nothing is left.
    public static func extract(fromScreen text: String) -> String? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).replacingTrailingSpaces() }
        var at = -1
        for i in stride(from: lines.count - 1, through: 0, by: -1) where isMessageLine(lines[i]) { at = i; break }
        // The program's own furniture at the bottom: an input box (two rules with the prompt between them, or a drawn
        // box) and the status lines under it, or a single rule with status lines under it. None of it is the agent's writing.
        let rules = lines.enumerated().filter { $0.offset > at && isRule($0.element) }.map(\.offset)
        if rules.count >= 2, lines.count - rules[rules.count - 2] <= 14, rules[rules.count - 1] - rules[rules.count - 2] <= 8 {
            lines.removeSubrange(rules[rules.count - 2]...)
        } else if let last = rules.last, lines[(last + 1)...].filter({ !$0.isEmpty }).count <= 3 {
            lines.removeSubrange(last...)
        }
        lines.removeAll { isRule($0) }   // any rule line left inside the text is furniture too
        // opencode's input box: bare bars down to a heavy rule
        var i = max(at + 1, lines.count - 12)
        while i < lines.count {
            let tail = lines[i...]
            if isBareBar(lines[i]) && tail.contains(where: isHeavyRule) && tail.allSatisfy({ $0.isEmpty || isBoxEdge($0) }) { lines.removeSubrange(i...); break }
            i += 1
        }
        var rest = lines
        if at >= 0 {   // the message can wrap over several lines; it ends at the first empty one
            var j = at + 1
            while j < lines.count && !lines[j].isEmpty { j += 1 }
            rest = Array(lines[min(j, lines.count)...])
        }
        let own = rest.filter { !$0.contains("herdr-voice/say") }
        var out: [String] = []
        for l in own {   // runs of empty lines become one, and the ends are trimmed
            if l.isEmpty { if !out.isEmpty && !out.last!.isEmpty { out.append("") } } else { out.append(l) }
        }
        while out.last?.isEmpty == true { out.removeLast() }
        let kept = Array(out.suffix(maxLines))
        let joined = kept.drop(while: { $0.isEmpty }).joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    private static func isMessageLine(_ l: String) -> Bool {
        l.range(of: #"^\s*\S{0,2}\s*\[voice[;\]]"#, options: .regularExpression) != nil
    }
    /// A line that is only a rule or the top or bottom edge of a drawn box (box-drawing characters, at least ten).
    private static func isRule(_ l: String) -> Bool { l.range(of: #"^\s*[╭╰┌└]?[─━═]{10,}[╮╯┐┘]?\s*$"#, options: .regularExpression) != nil }
    private static func isBareBar(_ l: String) -> Bool { l.range(of: #"^\s*┃\s*$"#, options: .regularExpression) != nil }
    private static func isHeavyRule(_ l: String) -> Bool { l.range(of: #"^\s*╹?▀{20,}"#, options: .regularExpression) != nil }
    private static func isBoxEdge(_ l: String) -> Bool { l.range(of: #"^\s*[┃╹/]"#, options: .regularExpression) != nil }
}

private extension String {
    func replacingTrailingSpaces() -> String {
        var s = self
        while let c = s.last, c == " " || c == "\t" || c == "\r" { s.removeLast() }
        return s
    }
}

// MARK: - What became of a message

/// What became of a message handed to the machine's `hear`.
public struct SentMessage: Sendable, Equatable {
    /// What `hear` printed.
    public var reply: HearReply
    /// The program's status word just before the message went in (`idle`, `working`, ...), nil when it never said.
    public var status: String?
    /// The turn just before the message went in.
    public var turn: Int?
    public init(reply: HearReply, status: String?, turn: Int?) { self.reply = reply; self.status = status; self.turn = turn }
    public var delivery: Delivery { Delivery.of(status: status) }
}

public enum Delivery: Sendable, Equatable {
    /// The text was typed and submitted while the agent was not working.
    case delivered
    /// The same, while the agent was busy: the text waits for the agent. herdr-core does not report when the
    /// program takes it, so this is all that is known.
    case waiting

    public static func of(status: String?) -> Delivery { status == "working" ? .waiting : .delivered }

    /// A refusal or failure in plain words, with what to do about it.
    public static func reason(_ e: RPCError) -> String {
        switch e.kind {
        case "blocked": return "The agent is waiting for an answer to a question, so the message could not be typed. Answer it first."
        case "not_found": return "That session no longer exists."
        case "finished": return "That session has ended."
        case "unavailable": return "The session is not taking input right now."
        case "cancelled": return "The send was cancelled."
        case "status_mismatch": return "The agent changed state before the message could be typed."
        case "machine_unknown": return "herdr-core does not know that machine any more."
        default: return "herdr-core refused it (\(e.kind))."
        }
    }

    /// Any error from sending, in plain words.
    public static func failure(_ error: Error) -> String {
        if let e = error as? RPCError { return reason(e) }
        if let e = error as? SSHError {
            switch e {
            case .closed: return "The connection to the machine was lost."
            case .timedOut: return "The machine did not answer in time."
            default: return e.description
            }
        }
        if let e = error as? VoiceHostError { return e.description }
        return PlainError.message(error)
    }
}

/// Any error in plain words: the sentence an error carries through the system's own `LocalizedError`, never a type
/// name and a number (`The operation couldn't be completed. (Type error 3.)`).
public enum PlainError {
    /// The text with a full stop at its end when it has no closing punctuation.
    public static func sentence(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return t }
        return ".!?".contains(last) ? t : t + "."
    }
    /// `The operation couldn't be completed. (Module.Type error 3.)`, a dump like `NIOCore.IOError(errnoCode: 61, ...)`
    /// or any text that names a type with a number.
    public static func looksLikeTypeAndNumber(_ m: String) -> Bool {
        m.contains("The operation couldn") || m.contains("errnoCode")
            || m.range(of: #"\b[A-Za-z]+\.[A-Za-z]*(Error|Exception)\b"#, options: .regularExpression) != nil
            || m.range(of: #"\b[A-Za-z]*(Error|Exception)\b\W{0,3}(error )?\d+"#, options: .regularExpression) != nil
    }
    public static func message(_ error: Error) -> String {
        let m = error.localizedDescription
        if looksLikeTypeAndNumber(m) {
            return "Something went wrong that this app has no better words for."
        }
        return m
    }
}

import Foundation

/// One call of the machine's `hear` command (`host/hear`): the arguments, which are only fixed tokens (flags, the terminal
/// id, the device id, a number), and the standard input, which carries the free texts (`--stdin`). No shell is involved.
public struct HearCall: Sendable, Equatable {
    public var arguments: [String]
    public var input: Data?

    /// A value of `--stdin` runs to the end of its line, so line breaks inside it become spaces.
    static func field(_ name: String, _ value: String) -> String {
        name + "\t" + value.split(whereSeparator: { $0.isNewline }).joined(separator: " ") + "\n"
    }

    /// The person's words. `typed`: typed in the app (a typed `/command` is entered as a command). `interruption`: how far
    /// the person heard the reply they talked over. `image`: a picture on the machine that goes with the words.
    public static func message(terminal: String, device: String, words: String, typed: Bool,
                               interruption: Interruption? = nil, image: String? = nil) -> HearCall {
        var args = ["--stdin", "--terminal", terminal, "--device", device]
        if typed { args.append("--typed") }
        var text = field("words", words)
        if let tail = interruption?.heardTail?.trimmingCharacters(in: .whitespacesAndNewlines), !tail.isEmpty {
            text += field("interrupted", tail)
        }
        if let n = interruption?.unheardLines, n > 0 { args += ["--unheard", String(min(n, 9999))] }
        if let image, !image.isEmpty { text += field("image", image) }
        return HearCall(arguments: args, input: Data(text.utf8))
    }

    /// Allow names the request the person was shown, in full; Deny does not need it.
    public static func answer(terminal: String, allow: Bool, shown: String?) -> HearCall {
        if allow || shown != nil {
            return HearCall(arguments: ["--stdin", "--terminal", terminal, "--answer", allow ? "allow" : "deny"],
                            input: Data(("shown\t" + shownLine(shown ?? "") + "\n").utf8))
        }
        return HearCall(arguments: ["--terminal", terminal, "--answer", "deny"], input: nil)
    }

    /// The request as `--stdin` can carry it: one line, so every ASCII control character (line breaks and tabs among them)
    /// is a space. Nothing else is changed. `hear` makes every control character a space too before it compares, so this
    /// loses nothing; any other tidying here would make the two texts differ.
    public static func shownLine(_ request: String) -> String {
        var out = String.UnicodeScalarView()
        for s in request.unicodeScalars { out.append(s.value < 0x20 || s.value == 0x7F ? " " : s) }
        return String(out)
    }

    public static func now(terminal: String) -> HearCall { HearCall(arguments: ["--terminal", terminal, "--now"], input: nil) }
    public static func stop(terminal: String) -> HearCall { HearCall(arguments: ["--terminal", terminal, "--stop"], input: nil) }
}

/// The one line `hear` prints: a status word, then detail (host/README.md, "Output").
public struct HearReply: Sendable, Equatable {
    public var status: String
    public var detail: String

    public init(status: String, detail: String = "") { self.status = status; self.detail = detail }
    /// The first line of what `hear` printed; nil when it printed nothing.
    public init?(output: String) {
        guard let line = output.split(whereSeparator: { $0.isNewline }).first.map(String.init)?.trimmingCharacters(in: .whitespaces),
              !line.isEmpty else { return nil }
        if let sp = line.firstIndex(of: " ") {
            status = String(line[..<sp]); detail = String(line[line.index(after: sp)...]).trimmingCharacters(in: .whitespaces)
        } else { status = line; detail = "" }
    }

    /// The message went to the agent (`sent`, or `denied-sent` after a waiting request was denied).
    public var sent: Bool { status == "sent" || status == "denied-sent" }
    /// A waiting permission request was denied first.
    public var deniedFirst: Bool { status == "denied-sent" || status == "denied-not-sent" }
    /// A typed slash command was entered.
    public var entered: Bool { status == "command" }
    /// The standing instruction went with the message.
    public var carriedInstruction: Bool { sent && detail == "instruction" }
    /// A request the person allowed is no longer the one on screen; `detail` is the current one.
    public var changed: Bool { status == "changed" }

    /// Why nothing was sent, answered or pressed, in plain words; nil when something was.
    public var refusal: String? {
        switch status {
        case "not-sent", "not-answered", "not-now", "not-stopped": return Self.reason(detail)
        case "denied-not-sent":
            return "Deny was answered, but the agent asked something new at once, so the message was not sent. Read the new request first."
        case "changed": return "The request changed before it was answered, so nothing was pressed. Read the new one."
        default: return nil
        }
    }

    /// A reason word of `hear` in plain words.
    public static func reason(_ r: String) -> String {
        switch r {
        case "empty": return "Nothing was left to send once the words were tidied."
        case "bad-command": return "That is not a command the agent can take. A command is a slash, a name and plain words after it."
        case "busy": return "The agent is working. A command can only be entered while it is not."
        case "blocked-question": return "The agent is waiting for an answer to a question. Answer it in Herdr first."
        case "blocked-auth": return "The agent is waiting for a sign-in. Do that in Herdr first."
        case "blocked-permission": return "The agent is waiting for permission. Answer the card first."
        case "no-agent": return "herdr-core reports no agent program in that session."
        case "no-program": return "This program is not one the machine has a description for, so nothing was pressed. Answer it in Herdr."
        case "no-key": return "This program has no known key for that, so nothing was pressed."
        case "no-slash": return "Commands cannot be entered for this program from here."
        case "not-blocked": return "That session is not waiting for permission any more."
        case "not-working": return "The agent is not working, so there was nothing to do."
        case "still-working": return "The agent has not stopped yet."
        default:
            if r.hasPrefix("blocked") { return "The agent is waiting for something. Answer it in Herdr first." }
            return "The machine did not do it (\(r))."
        }
    }
}

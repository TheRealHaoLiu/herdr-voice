import Foundation

/// What the person did not hear when they talked over a reply.
public struct Interruption: Sendable, Equatable {
    /// The last few words that were read out, when a line was cut off while playing.
    public var heardTail: String?
    /// Agent lines that were never played.
    public var unheardLines: Int

    public init(heardTail: String? = nil, unheardLines: Int = 0) { self.heardTail = heardTail; self.unheardLines = unheardLines }
    public var isEmpty: Bool { (heardTail ?? "").isEmpty && unheardLines <= 0 }

    /// The last `words` words of what was read out, for the note.
    public static func tail(ofHeard text: String, words: Int = 8) -> String? {
        let ws = text.split(whereSeparator: { $0.isWhitespace })
        guard !ws.isEmpty else { return nil }
        return ws.suffix(words).joined(separator: " ")
    }

    /// The note for what the person was doing when they talked over a reply.
    /// It describes only a line being read for the first time: `playing` is the line being read, with its
    /// words so far (`heardText`) and whether this is its first reading. A replay of a line already heard
    /// adds no cut-off note, whatever was queued. Lines queued behind it were never played.
    public static func forTalkingOver(playing: PlayingLine?, queuedLines: Int) -> Interruption? {
        var cut: String?
        var unheard = max(0, queuedLines)
        if let p = playing, p.firstReading {
            let heardWords = p.heardText.split(whereSeparator: \.isWhitespace).count
            let allWords = p.text.split(whereSeparator: \.isWhitespace).count
            if heardWords >= allWords && allWords > 0 { /* it had finished: nothing was missed */ }
            else if let t = tail(ofHeard: p.heardText) { cut = t }
            else { unheard += 1 }      // it began, but nothing of it was heard
        }
        let i = Interruption(heardTail: cut, unheardLines: unheard)
        return i.isEmpty ? nil : i
    }
}

/// The line being read aloud at the moment the person starts talking.
public struct PlayingLine: Sendable, Equatable {
    public var text: String
    /// The words read out so far (exact for the phone's voice, estimated for a clip).
    public var heardText: String
    /// False when the person asked for the line again (a replay of something already heard).
    public var firstReading: Bool
    public init(text: String, heardText: String, firstReading: Bool) {
        self.text = text; self.heardText = heardText; self.firstReading = firstReading
    }
}

/// One line of a thread's record.
public struct RecordLine: Sendable, Equatable {
    public enum Who: String, Sendable { case agent, me, announce }
    public var seq: Int
    /// Unix seconds.
    public var at: Int64
    public var who: Who
    /// The `from` field. For the person's own line, the device id. For an agent line (`agent` or `announce`),
    /// the terminal id of the session that wrote it into this thread with `say --to`, or nil for the
    /// thread's own agent (`-`, and every line the first version wrote).
    public var device: String?
    /// Absolute path on the machine of the file attached with `--show`.
    public var file: String?
    public var words: String

    public init(seq: Int, at: Int64, who: Who, device: String? = nil, file: String? = nil, words: String) {
        self.seq = seq; self.at = at; self.who = who; self.device = device; self.file = file; self.words = words
    }

    /// The terminal that wrote this line into the thread with `say --to`, for an agent or announcement line.
    public var fromTerminal: String? { who == .me ? nil : device }
    /// Whether the line is something an agent said (a plain line or an announcement).
    public var isAgent: Bool { who != .me }

    /// Parses `<seq> TAB <time> TAB <who: agent|me|announce> TAB <from or -> TAB <file or -> TAB <words>`.
    /// Anything unreadable gives nil. Extra tabs inside the words (a hand-edited file) are kept as spaces.
    public static func parse(_ line: String) -> RecordLine? {
        let s = Substring(line.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")))
        let f = s.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false)
        guard f.count == 6, let seq = Int(f[0]), let at = Int64(f[1]), let who = Who(rawValue: String(f[2])) else { return nil }
        return RecordLine(seq: seq, at: at, who: who,
                          device: f[3] == "-" || f[3].isEmpty ? nil : String(f[3]),
                          file: f[4] == "-" || f[4].isEmpty ? nil : String(f[4]),
                          words: f[5].replacingOccurrences(of: "\t", with: " "))
    }
    public static func parseAll(_ text: String) -> [RecordLine] {
        text.split(whereSeparator: { $0 == "\n" }).compactMap { parse(String($0)) }
    }
}

/// Retention settings, written to `config` on every machine.
public struct Retention: Sendable, Equatable {
    /// Messages kept per thread; 0 is no limit; `Retention.none` (-1) keeps a line only until it is heard.
    public var keep: Int
    /// Days kept; 0 is no limit.
    public var days: Int
    public static let none = -1
    public init(keep: Int = 50, days: Int = 7) { self.keep = keep < 0 ? Retention.none : keep; self.days = max(0, days) }
    public var keepsNone: Bool { keep == Retention.none }
    public var configText: String { "KEEP=\(keepsNone ? "none" : String(keep))\nDAYS=\(days)\n" }
}

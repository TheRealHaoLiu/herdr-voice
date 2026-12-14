import Foundation

// The phone's speaking rules as pure functions: no audio, no interface. They are wired to the speaker elsewhere.

/// Which thread the voice follows, and the switches that silence it.
public struct SpeakingState: Sendable, Equatable {
    /// The thread the person opened last; it stays the speaking thread after they go back to the list.
    public private(set) var speakingThread: String?
    /// Mute for the whole app: nothing is read aloud, lines stay unheard.
    public var muted: Bool
    /// The setting that lets announcements be read in any thread.
    public var announcements: Bool

    public init(speakingThread: String? = nil, muted: Bool = false, announcements: Bool = true) {
        self.speakingThread = speakingThread; self.muted = muted; self.announcements = announcements
    }

    /// The person opens a thread. It becomes the speaking thread. Returns the thread whose voice must stop
    /// at once (the old speaking thread), when it is a different one.
    @discardableResult
    public mutating func open(_ thread: String) -> String? {
        let old = speakingThread
        speakingThread = thread
        return old != nil && old != thread ? old : nil
    }

    /// The person goes back to the thread list: nothing changes, the speaking thread keeps speaking.
    public mutating func showList() {}

    /// The thread is gone (deleted or ended): nobody speaks.
    public mutating func close(_ thread: String) { if speakingThread == thread { speakingThread = nil } }

    /// Turns mute on or off. Returns the thread whose unheard lines are to be read now: the speaking thread
    /// when mute has just been turned off.
    @discardableResult
    public mutating func setMuted(_ on: Bool) -> String? {
        let was = muted
        muted = on
        return was && !on ? speakingThread : nil
    }
}

/// A new agent line, as the speaking rules see it.
public struct ArrivingLine: Sendable, Equatable {
    public var thread: String
    public var isAnnouncement: Bool
    /// The terminal that wrote it into this thread with `say --to`, if any.
    public var fromTerminal: String?
    public init(thread: String, isAnnouncement: Bool = false, fromTerminal: String? = nil) {
        self.thread = thread; self.isAnnouncement = isAnnouncement; self.fromTerminal = fromTerminal
    }
}

public enum SpeakingDecision: Sendable, Equatable {
    /// Read it, after the line being read and the lines already waiting.
    case speak
    /// Read it next: after the line being read, before the lines waiting (announcements).
    case speakNext
    /// Do not read it now. It stays unheard; a haptic tap tells the person when it is in another thread.
    case leaveUnheard
}

public enum SpeakingRules {
    public static func decide(_ line: ArrivingLine, state: SpeakingState) -> SpeakingDecision {
        if state.muted { return .leaveUnheard }
        if line.isAnnouncement && state.announcements { return .speakNext }
        return line.thread == state.speakingThread ? .speak : .leaveUnheard
    }

    /// What is read aloud for a line. An announcement starts with the session's name; a line from another
    /// session with "From" and that session's name ("another session" when it cannot be found).
    /// - Parameters:
    ///   - sessionName: the name of the thread the line is in.
    ///   - fromName: the name of the session that wrote it, when `line.fromTerminal` is known.
    public static func spokenText(words: String, line: ArrivingLine, decision: SpeakingDecision, sessionName: String,
                                  fromName: String?) -> String {
        var parts: [String] = []
        if line.isAnnouncement && decision == .speakNext { parts.append(sessionName + ".") }
        if line.fromTerminal != nil {
            let n = (fromName ?? "").trimmingCharacters(in: .whitespaces)
            parts.append("From \(n.isEmpty ? "another session" : n).")
        }
        parts.append(words)
        return parts.joined(separator: " ")
    }

    /// The label shown on a line from another session ("from <name>", or "another session").
    public static func fromLabel(fromName: String?) -> String {
        let n = (fromName ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "another session" : n
    }
}

/// What is waiting to be read aloud, in order, and what is being read.
public struct SpeechQueue: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var thread: String, seq: Int, text: String
        public init(thread: String, seq: Int, text: String) { self.thread = thread; self.seq = seq; self.text = text }
    }
    public private(set) var current: Item?
    public private(set) var pending: [Item] = []
    public init() {}

    /// Adds an item. `.speak` goes behind the waiting ones; `.speakNext` in front of them, behind the one being read.
    /// The waiting lines of one thread always stay in the record's order: an announcement does not pass an earlier line
    /// of its own thread, and a line goes in front of a later line of its thread that already waits (an announcement
    /// queued before its thread was opened). The heard mark is one number, and a later line read first would hide the
    /// earlier ones.
    public mutating func add(_ item: Item, _ decision: SpeakingDecision) {
        guard !(pending + (current.map { [$0] } ?? [])).contains(where: { $0.thread == item.thread && $0.seq == item.seq }) else { return }
        switch decision {
        case .speak:
            let later = pending.firstIndex { $0.thread == item.thread && $0.seq > item.seq }
            pending.insert(item, at: later ?? pending.count)
        case .speakNext:
            let earlier = pending.lastIndex { $0.thread == item.thread && $0.seq < item.seq }
            pending.insert(item, at: earlier.map { $0 + 1 } ?? 0)
        case .leaveUnheard: break
        }
    }
    /// The line being read is done; the next one starts. Returns it.
    @discardableResult
    public mutating func advance() -> Item? {
        current = pending.isEmpty ? nil : pending.removeFirst()
        return current
    }
    /// A thread's voice stops at once: what is being read and what waits for it are dropped.
    public mutating func stop(thread: String) {
        if current?.thread == thread { current = nil }
        pending.removeAll { $0.thread == thread }
    }
    /// Everything stops (mute).
    public mutating func stopAll() { current = nil; pending.removeAll() }
}

/// Which agent lines are still unheard (a line is unheard only if it is an agent's
/// line after both the heard mark and the person's own latest message in the thread).
public enum UnheardCount {
    /// The seq at or below which no line is unheard: the heard mark, or the person's latest message in the
    /// record when that is higher. Sending a message means the person has moved on from what came before it.
    public static func floor(lines: [RecordLine], heard: Int?) -> Int {
        max(heard ?? 0, lines.last(where: { $0.who == .me })?.seq ?? 0)
    }

    /// The agent lines (plain or announcements) that are unheard, oldest first. A record that was trimmed on
    /// the machine, or a mark that points at a line that is gone, changes nothing.
    public static func unheard(lines: [RecordLine], heard: Int?) -> [RecordLine] {
        let f = floor(lines: lines, heard: heard)
        return lines.filter { $0.isAgent && $0.seq > f }
    }

    public static func count(lines: [RecordLine], heard: Int?) -> Int { unheard(lines: lines, heard: heard).count }

    /// What a message sent now marks as heard: the last line of the record before the message's own line,
    /// or nil when that is not above the mark already there (so the mark is written once, and never moves back).
    public static func markOnSending(lines: [RecordLine], messageSeq: Int, heard: Int?) -> Int? {
        guard let last = lines.last(where: { $0.seq < messageSeq })?.seq, last > (heard ?? 0) else { return nil }
        return last
    }
}

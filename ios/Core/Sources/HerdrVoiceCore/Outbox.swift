import Foundation

/// How the app's own messages are matched to the person's lines in the record. `hear` writes a line once a message is sent:
/// spoken words tidied, line breaks and tabs as spaces. So a message is matched on its words with every line break and run of
/// white space taken as one space, and a spoken message whose words were tidied takes its device's next free line.
public enum OutboxMatch {
    /// One message as the matching needs it.
    public struct Item: Sendable, Equatable {
        public var words: String
        public var spoken: Bool
        /// The record's last `seq` when the message was sent: its line has a larger one.
        public var seqBefore: Int
        /// Its line, once it has one.
        public var seq: Int?
        /// Whether it may take a line now (a message that failed or was refused has none to take).
        public var eligible: Bool

        public init(words: String, spoken: Bool, seqBefore: Int, seq: Int? = nil, eligible: Bool = true) {
            self.words = words; self.spoken = spoken; self.seqBefore = seqBefore; self.seq = seq; self.eligible = eligible
        }
    }

    /// The words in the form they are compared in: control characters (line breaks and tabs among them) are spaces, every
    /// run of white space is one space, and the ends are trimmed.
    public static func comparable(_ words: String) -> String {
        var out = String.UnicodeScalarView()
        var space = false
        for s in words.unicodeScalars {
            if s.properties.generalCategory == .control || s.properties.isWhitespace {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" "); space = false }
            out.append(s)
        }
        return String(out)
    }

    /// For each item, in order, the `seq` of the line it takes now, or nil (it already has one, may not take one, or none
    /// fits). A line is the person's, from `device`, after the item's `seqBefore` and not taken by another item. The line
    /// with the same words wins; a spoken item takes the first such line when none has its words.
    public static func assign(_ items: [Item], lines: [RecordLine], device: String) -> [Int?] {
        var claimed = Set(items.compactMap(\.seq))
        return items.map { item in
            guard item.seq == nil, item.eligible else { return nil }
            let mine = lines.filter { $0.who == .me && $0.device == device && $0.seq > item.seqBefore && !claimed.contains($0.seq) }
            let want = comparable(item.words)
            guard let l = mine.first(where: { comparable($0.words) == want }) ?? (item.spoken ? mine.first : nil) else { return nil }
            claimed.insert(l.seq)
            return l.seq
        }
    }

    /// Whether a message whose call failed was delivered all the same: the `seq` of its line, or nil. `hear` writes the
    /// line only after a successful send, so a line that fits means it arrived. The thread's other messages take their
    /// lines first, so a message never takes a line that belongs to another.
    public static func arrived(_ item: Item, others: [Item], lines: [RecordLine], device: String) -> Int? {
        var target = item
        target.eligible = true
        target.seq = nil
        return assign(others + [target], lines: lines, device: device).last ?? nil
    }
}

/// Runs jobs one at a time for each key, in the order they were added. A job starts only once the job added before it for
/// the same key has ended. Jobs for different keys do not wait for each other.
@MainActor
public final class SerialLanes {
    private var tails: [String: (n: Int, task: Task<Void, Never>)] = [:]
    private var count = 0

    public init() {}

    /// Adds a job to the lane of `key` and returns the task that runs it (await its value to wait for the job).
    @discardableResult
    public func add(_ key: String, _ job: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        count += 1
        let n = count
        let previous = tails[key]?.task
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await job()
            if self?.tails[key]?.n == n { self?.tails[key] = nil }
        }
        tails[key] = (n, task)
        return task
    }

    /// Whether a job of `key` is waiting or running.
    public func busy(_ key: String) -> Bool { tails[key] != nil }
}

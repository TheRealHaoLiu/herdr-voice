import Foundation

// What the person typed in a thread and has not sent: one draft per thread, kept on the phone so it survives leaving the
// thread, opening another one, and a restart of the app. Keyed by the thread id, as the app keys its other per-thread data.
//
// A draft goes when its text is sent, when the field is emptied, or when the person ends that session from the app. It does not
// go because a thread is missing from the list for a while (a machine can be unreachable): only age removes it otherwise.

public struct Drafts: Sendable, Equatable, Codable {
    public struct Draft: Sendable, Equatable, Codable {
        public var text: String
        /// When it was last changed, seconds since 1970.
        public var at: Double
        public init(text: String, at: Double) { self.text = text; self.at = at }
    }

    /// Drafts not changed for this many days are dropped at launch.
    public static let keepDays = 30

    public private(set) var byThread: [String: Draft] = [:]

    public init() {}

    public var count: Int { byThread.count }

    /// The draft of a thread, or nil when there is none.
    public func text(for thread: String) -> String? { byThread[thread]?.text }

    /// The field of a thread now holds this text. An empty field is no draft. Setting the same text again changes nothing (the
    /// age stays that of the last real change). Returns whether anything changed.
    @discardableResult
    public mutating func set(_ text: String, for thread: String, now: Date) -> Bool {
        if text.isEmpty { return clear(thread) }
        if byThread[thread]?.text == text { return false }
        byThread[thread] = Draft(text: text, at: now.timeIntervalSince1970)
        return true
    }

    /// The draft of a thread goes (sent, or its session ended). Returns whether there was one.
    @discardableResult
    public mutating func clear(_ thread: String) -> Bool { byThread.removeValue(forKey: thread) != nil }

    /// Drops the drafts last changed more than `days` days before `now`. Returns how many went.
    @discardableResult
    public mutating func prune(now: Date, days: Int = Drafts.keepDays) -> Int {
        let oldest = now.timeIntervalSince1970 - Double(days) * 86_400
        let before = byThread.count
        byThread = byThread.filter { $0.value.at >= oldest }
        return before - byThread.count
    }

    /// As stored on the phone.
    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    /// What was stored; nothing (or something unreadable) is no drafts.
    public static func decode(_ data: Data?) -> Drafts {
        guard let data, let d = try? JSONDecoder().decode(Drafts.self, from: data) else { return Drafts() }
        return d
    }
}

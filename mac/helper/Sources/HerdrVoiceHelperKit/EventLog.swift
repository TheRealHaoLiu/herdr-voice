import Foundation

/// The helper's event log: one short line per event in `events.log` in its state folder, so a fault seen in use can be read
/// afterwards. Each line starts with the local time to the millisecond; a date line comes first after a start and when the
/// day changes. It never holds what the person said, the words shown while talking, the text of an agent's line, keys, or
/// anything from the server's state: for text only counts are logged (`EventLog.size`). The helper's own notices may be
/// logged in full; terminal addresses and agent names may be logged.
///
/// Lines are written on a queue of their own, so the main thread is never held up by the disk; a write that fails is
/// dropped and nothing is thrown to the caller.
public final class EventLog: @unchecked Sendable {
    public static let fileName = "events.log"
    /// At a start, a log longer than this is cut to its last `keep` lines.
    public static let trimAbove = 4000
    public static let keep = 2000

    public let file: URL
    private let queue = DispatchQueue(label: "herdr-voice.event-log")
    private let clock: @Sendable () -> Date
    // only touched on `queue`
    private var lastDay: String?
    private let time = EventLog.formatter("HH:mm:ss.SSS")
    private let day = EventLog.formatter("yyyy-MM-dd")

    /// The log in `folder` (the helper's state folder, `DeviceIdentity.stateFolder()`). The folder is made when missing.
    public init(folder: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        file = folder.appendingPathComponent(Self.fileName)
        self.clock = clock
        queue.async { [self] in prepare(folder) }
    }

    /// Appends one line, stamped with the time of this call.
    public func write(_ line: String) {
        let at = clock()
        let text = line.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        queue.async { [self] in append(text, at: at) }
    }

    /// Waits until every line written so far is on disk (tests, and quitting).
    public func flush() { queue.sync {} }

    /// "12 chars, 3 words": what may be said about a text in the log.
    public static func size(_ text: String) -> String {
        "\(text.count) chars, \(text.split(whereSeparator: { $0.isWhitespace }).count) words"
    }

    // MARK: on the queue

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = format
        return f
    }

    private func prepare(_ folder: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = fm.contents(atPath: file.path) else { return }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        let count = lines.last == "" ? lines.count - 1 : lines.count
        guard count > Self.trimAbove else { return }
        let kept = lines.prefix(count).suffix(Self.keep).joined(separator: "\n") + "\n"
        let temp = folder.appendingPathComponent(Self.fileName + ".new")
        guard fm.createFile(atPath: temp.path, contents: Data(kept.utf8), attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? fm.replaceItemAt(file, withItemAt: temp)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func append(_ text: String, at: Date) {
        var out = ""
        let today = day.string(from: at)
        if today != lastDay {
            out += "---- \(today)\(lastDay == nil ? " (start)" : "") ----\n"
        }
        out += time.string(from: at) + " " + text + "\n"
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) {
            guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
        }
        guard let h = FileHandle(forWritingAtPath: file.path) else { return }
        defer { try? h.close() }
        do {
            try h.seekToEnd()
            try h.write(contentsOf: Data(out.utf8))
            lastDay = today
        } catch {}
    }
}

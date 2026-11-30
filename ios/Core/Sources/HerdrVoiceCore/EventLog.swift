import Foundation

/// What the app's event log may keep in its file on the phone (Debug builds): no spoken or typed words, and not the names
/// the person gave to machines and sessions.
public enum LogScrub {
    /// Replaces every double-quoted stretch (the app quotes words that way: `text="..."`, `heard "..."`) by its length,
    /// and every name in `hide` by `<name>`.
    public static func forFile(_ line: String, hide: [String] = []) -> String {
        var out = ""
        var inQuote = false
        var quoted = 0
        for ch in line {
            if ch == "\"" || ch == "\u{201C}" || ch == "\u{201D}" {
                if inQuote { out += "<\(quoted) chars>\"" ; inQuote = false; quoted = 0 }
                else { out.append("\""); inQuote = true }
                continue
            }
            if inQuote { quoted += 1 } else { out.append(ch) }
        }
        if inQuote { out += "<\(quoted) chars>" }   // an unclosed quote hides the rest of the line
        for name in hide.sorted(by: { $0.count > $1.count }) where name.count >= 3 {
            out = out.replacingOccurrences(of: name, with: "<name>", options: [.caseInsensitive])
        }
        return out
    }
}

/// A log file that cannot grow past `limit` bytes in all: two files, `<name>` and `<name>.1`; when the first reaches half
/// the limit it becomes the second (the older second is dropped) and a new first starts.
public final class RollingLog: @unchecked Sendable {
    public let directory: URL
    public let name: String
    public let limit: Int
    private let lock = NSLock()

    public init(directory: URL, name: String, limit: Int = 1_000_000) {
        self.directory = directory; self.name = name; self.limit = limit
    }

    public var current: URL { directory.appendingPathComponent(name) }
    public var previous: URL { directory.appendingPathComponent(name + ".1") }

    /// Adds one line (a newline is added). Writes at once, so a kill loses nothing already written.
    public func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data((line + "\n").utf8)
        let size = (try? fm.attributesOfItem(atPath: current.path)[.size] as? Int) ?? 0
        if size + data.count > limit / 2 {
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: current, to: previous)
        }
        if let h = try? FileHandle(forWritingTo: current) {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.close()
        } else {
            fm.createFile(atPath: current.path, contents: data)
        }
    }
}

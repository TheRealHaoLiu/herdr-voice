import Foundation

/// Follows one line across one or more readings by the system voice. That voice sometimes reports its end as finished
/// while words are still left (about 6 lines in 94 were cut like this, losing 4 to 7 seconds). The reader is told the full
/// line, each word report and each end report; it answers whether the line is finished or which text to read next.
///
/// Positions the outside sees (`heard`) are always in the full original line, in UTF-16 units. Word ranges are given as
/// the voice reports them: within the text of the current reading.
///
/// The rest of an early-ended line starts at the start of the last word reported (that word may have been cut in the
/// middle, so it is read again: one word heard twice is accepted, a lost word is not).
public struct LineReading: Equatable, Sendable {
    public enum Next: Equatable, Sendable {
        case finished
        /// Read this text next: the rest of the line.
        case read(String)
    }

    /// The most readings added to the first one for one line.
    public static let maxContinuations = 5

    public let line: String
    private let length: Int
    /// Where the current reading began, in the full line.
    private var base = 0
    /// Start of the last word reported in the current reading, in the full line; nil when none was.
    private var lastWordStart: Int?
    /// How far the line has been heard, in the full line.
    public private(set) var heard = 0
    /// Readings added to the first one so far.
    public private(set) var continuations = 0
    /// Whether the reading before this one ended inside its first word, so this one began at the same place.
    private var stalled = false

    public init(line: String) {
        self.line = line
        self.length = (line as NSString).length
    }

    /// The full line's length in UTF-16 units.
    public var fullLength: Int { length }

    /// A word report: the range within the current reading's text.
    public mutating func word(_ range: NSRange) {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0 else { return }
        lastWordStart = min(base + range.location, length)
        heard = min(base + range.location + range.length, length)
    }

    /// An end report for the current reading (whatever flag the voice gave).
    public mutating func ended() -> Next {
        guard let wordStart = lastWordStart else { return .finished }   // no word reported: never read on
        guard continuations < Self.maxContinuations else { return .finished }
        guard Self.holdsLetterOrDigit(line, from: aligned(heard, forward: true)) else { return .finished }
        // An end inside the reading's first word: the same text is read once more (the word was cut, and dropping the
        // rest would lose the line). Twice in a row finishes the line, so a voice that keeps failing cannot loop.
        if wordStart <= base {
            guard !stalled else { return .finished }
            stalled = true
        } else {
            stalled = false
        }
        var start = aligned(max(wordStart, base), forward: false)
        // trim leading whitespace, counting UTF-16 units
        let tail = (line as NSString).substring(from: start)
        var skipped = 0
        for scalar in tail.unicodeScalars {
            guard scalar.properties.isWhitespace else { break }
            skipped += String(scalar).utf16.count
        }
        start += skipped
        guard start < length else { return .finished }
        base = start
        lastWordStart = nil
        continuations += 1
        return .read((line as NSString).substring(from: start))
    }

    /// Moves a position off the middle of a surrogate pair.
    private func aligned(_ position: Int, forward: Bool) -> Int {
        guard position > 0, position < length else { return min(max(position, 0), length) }
        let ns = line as NSString
        let unit = ns.character(at: position)
        guard (0xDC00...0xDFFF).contains(unit), (0xD800...0xDBFF).contains(ns.character(at: position - 1)) else { return position }
        return forward ? position + 1 : position - 1
    }

    /// Whether the text from this position holds a letter or a digit of any script.
    static func holdsLetterOrDigit(_ line: String, from position: Int) -> Bool {
        let tail = (line as NSString).substring(from: position)
        return tail.unicodeScalars.contains { s in
            switch s.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                return true
            default:
                return false
            }
        }
    }
}

/// `HerdrVoiceHelper --voice-cut-probe --after-words <n> [--text "<text>"] [--out <file>]`: reads a text through the app's
/// own `SystemVoice` and, after n word reports, makes the voice end as it does in the fault, so the reading on from the
/// last word really runs, with sound. It plays sound. It makes no panel and neither reads nor writes the settings or the
/// event log.
public struct VoiceCutProbeArguments: Equatable, Sendable {
    public var afterWords: Int
    /// The text to read; nil is `sampleText`.
    public var text: String?
    /// Where the lines go (an absolute path); nil is standard output.
    public var out: String?

    public static let afterWordsRange = 1...500

    /// About 40 words.
    public static let sampleText = "The quick brown fox walked across the quiet meadow at dawn, past the old stone wall and the "
        + "row of tall trees. Every few steps it stopped to listen, then went on toward the river, where the water ran "
        + "clear and cold."

    public init(afterWords: Int, text: String? = nil, out: String? = nil) {
        self.afterWords = afterWords; self.text = text; self.out = out
    }

    public static func parse(_ args: [String]) -> Result<VoiceCutProbeArguments, MicrophoneProbeArguments.Wrong> {
        var after: Int?, text: String?, out: String?, seen = false
        var i = 0
        func value() -> String? {
            guard i + 1 < args.count, !args[i + 1].hasPrefix("--"), !args[i + 1].isEmpty else { return nil }
            i += 1
            return args[i]
        }
        while i < args.count {
            let flag = args[i]
            switch flag {
            case "--voice-cut-probe":
                guard !seen else { return .failure(.init(words: "--voice-cut-probe is given twice")) }
                seen = true
            case "--after-words":
                guard let v = value(), let n = Int(v), afterWordsRange.contains(n) else {
                    return .failure(.init(words: "--after-words needs a whole number from \(afterWordsRange.lowerBound) to \(afterWordsRange.upperBound)"))
                }
                after = n
            case "--text":
                guard let v = value() else { return .failure(.init(words: "--text needs a text")) }
                text = v
            case "--out":
                guard let v = value(), v.hasPrefix("/") else { return .failure(.init(words: "--out needs an absolute file path")) }
                out = v
            default:
                return .failure(.init(words: "unknown argument \(flag)"))
            }
            i += 1
        }
        guard let after else { return .failure(.init(words: "--voice-cut-probe needs --after-words <n>")) }
        return .success(VoiceCutProbeArguments(afterWords: after, text: text, out: out))
    }
}

import Foundation

// The long silence that ends a recording the headset button started. Silence is measured in words, not in loudness: every two and a half seconds the last five seconds of the sound are
// transcribed, and a check "has words" when what came out, cleaned as a finished message is, is not empty and not a phantom phrase.
// A stretch the near-silent test calls silent is not transcribed and has no words. Pure: the sound's own clock is the number of
// samples, so the same checks always give the same answer and a test can make its own.
//
// The first build measured loudness against the room's noise floor; children playing in the room kept a recording open.

/// What one check found.
public enum SilenceCheck: Equatable, Sendable {
    /// The stretch was near silent, so it was not transcribed.
    case skippedSilent
    /// It was transcribed; `words` is how many words are left once cleaned (0 when nothing, or only a phantom phrase, came out).
    case transcribed(words: Int)
    /// The check failed, or took too long: it counts as no words.
    case failed

    public var hasWords: Bool { if case .transcribed(let n) = self { return n > 0 }; return false }

    /// A check from the text the speech model gave for a stretch. Sounds that are never words ("um", "uh") do not count, nor
    /// does a phantom phrase of the guard; the number of words is a count, never the words. This only decides when a
    /// recording ends: what is sent is tidied on the machine.
    public static func from(text: String) -> SilenceCheck {
        let cleaned = VoiceGuard.withoutSounds(text)
        if cleaned.isEmpty || VoiceGuard.isPhantom(cleaned) { return .transcribed(words: 0) }
        return .transcribed(words: cleaned.split(whereSeparator: { $0.isWhitespace }).count)
    }

    /// Short name for the log: what happened, never the words.
    public var logName: String {
        switch self {
        case .skippedSilent: return "skipped as silent"
        case .transcribed: return "transcribed"
        case .failed: return "failed or too slow"
        }
    }
}

/// When a recording that the headset button started must end by itself.
public enum RecordingTimeout: Equatable, Sendable {
    /// No words for this long.
    case silence
    /// The recording is as long as the cap allows.
    case tooLong
}

/// The state of the silence watch of one recording: when the next check is due and when words were last heard.
public struct SilenceWatch: Equatable, Sendable {
    public static let rate = 16000.0
    /// A check every this many seconds of sound.
    public static let interval = 2.5
    /// A check looks at the last this many seconds.
    public static let window = 5.0
    public static let windowSamples = Int(window * rate)

    /// Seconds of sound at which the next check is due.
    public private(set) var nextCheckAt = SilenceWatch.interval
    /// The end of the last check that had words (seconds of sound), nil while none had.
    public private(set) var lastWordsAt: Double?
    public private(set) var checks = 0
    public private(set) var checksWithWords = 0

    public init() {}

    /// Whether any check had words.
    public var spoke: Bool { lastWordsAt != nil }

    /// Seconds without words: from the end of the last check that had words, and from the start (the tone) when none had.
    public func silentFor(_ elapsed: Double) -> Double { max(0, elapsed - (lastWordsAt ?? 0)) }

    /// Whether a check is due now.
    public func checkIsDue(elapsed: Double) -> Bool { elapsed >= nextCheckAt }

    /// The part of `total` samples a check looks at: the last five seconds (less at the start).
    public static func windowRange(total: Int) -> Range<Int> { max(0, total - windowSamples)..<max(0, total) }

    /// A check has been started at `elapsed`: the next is due one interval later (a slow check does not make two follow each other).
    public mutating func started(at elapsed: Double) { nextCheckAt = max(nextCheckAt, elapsed) + Self.interval }

    /// What a check found. `elapsed` is the end of the stretch it looked at.
    public mutating func record(_ check: SilenceCheck, at elapsed: Double) {
        checks += 1
        if check.hasWords { checksWithWords += 1; lastWordsAt = max(lastWordsAt ?? 0, elapsed) }
    }
}

/// Runs `body` and gives up after `seconds`, answering nil. A task group is not used: it would wait for a stuck `body`, and this
/// is what makes a slow check count as no words. (The abandoned work goes on until it ends by itself.)
public func runWithin<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async -> T? {
    let box = OneShot<T?>()
    Task { do { box.resume(.success(try await body())) } catch { box.resume(.success(nil)) } }
    Task { try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)); box.resume(.success(nil)) }
    return (try? await box.wait()) ?? nil
}

public struct SilenceRule: Equatable, Sendable {
    /// The longest a recording the headset button started may last: five minutes.
    public static let cap = 300.0
    /// A check that takes longer than this counts as no words.
    public static let checkBound = 2.0

    /// The silence settings the person may choose, in seconds; 0 means never.
    public static let choices: [Int] = [10, 20, 30, 60, 0]
    public static let defaultSeconds = 20

    public static func title(_ seconds: Int) -> String { seconds == 0 ? "Never" : "\(seconds) seconds" }

    /// Whether the recording must end now. `elapsed` is the seconds of sound so far, `seconds` the setting (0 = never); the cap
    /// holds whatever it says. A value that is not one of the choices counts as the default.
    public static func due(_ watch: SilenceWatch, elapsed: Double, seconds: Int) -> RecordingTimeout? {
        if elapsed >= cap { return .tooLong }
        let s = choices.contains(seconds) ? seconds : defaultSeconds
        if s > 0, watch.silentFor(elapsed) >= Double(s) { return .silence }
        return nil
    }
}

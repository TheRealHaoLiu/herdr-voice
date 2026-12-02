import Foundation

/// What one call to this Mac's herdr-core said about herdr-core itself.
public enum HerdrCoreSign: Equatable, Sendable {
    /// herdr-core answered (with a result or with an error of its own): it runs.
    case answered
    /// `hc` is not installed where the helper looks for it.
    case notInstalled
    /// `hc connect` could not be started, ended, or stayed silent before answering: herdr-core is not running.
    case noAnswer
}

/// "Herdr is not running": a standing problem read from the calls the helper makes anyway (the reads and writes of this
/// Mac's note over `hc connect`, every five seconds and with the heartbeat); no call is added for it. `hc` missing sets it
/// at once; no answer sets it after `missesBeforeNotRunning` in a row (so one slow answer does not flash it); any answer
/// clears it.
public struct HerdrReach: Equatable, Sendable {
    public static let missesBeforeNotRunning = 2

    public private(set) var notRunning = false
    /// No-answer signs in a row.
    public private(set) var misses = 0

    public init() {}

    /// The sign in a call's outcome (nil error: it worked). Nil when the error says nothing about herdr-core running (it
    /// leaves the state as it was).
    public static func sign(of error: Error?) -> HerdrCoreSign? {
        guard let error else { return .answered }
        if error is HCConnect.RPCFailure { return .answered }
        switch error as? HCConnect.Unreachable {
        case .notFound: return .notInstalled
        case .noAnswer: return .noAnswer
        case nil: return nil
        }
    }

    /// Takes one sign; true when `notRunning` changed.
    @discardableResult
    public mutating func see(_ sign: HerdrCoreSign) -> Bool {
        let was = notRunning
        switch sign {
        case .answered: misses = 0; notRunning = false
        case .notInstalled: misses = Self.missesBeforeNotRunning; notRunning = true
        case .noAnswer:
            misses += 1
            if misses >= Self.missesBeforeNotRunning { notRunning = true }
        }
        return was != notRunning
    }
}

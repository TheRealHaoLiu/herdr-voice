import Foundation

/// The talk key's times, in one place.
public enum TalkKeyTiming {
    /// How long the modifier-key choices must be held by themselves before a recording starts. A press shorter than this is a
    /// tap, for every kind of talk key.
    public static let holdSeconds = 0.35
    /// A double tap: the second press must begin within this time of the first release.
    public static let doubleTapGap = 0.5
}

/// Two taps of the talk key, the second press beginning within `TalkKeyTiming.doubleTapGap` of the first release; a tap is a
/// press shorter than `TalkKeyTiming.holdSeconds`. Any other key pressed during the taps or between them spoils it. Fed with
/// the talk key's presses and releases and their times (seconds, on any one clock), and with other keys; says what they came
/// to. It knows nothing of recordings: what a double tap does is the client's (`VoiceClient.doubleTapped`).
public struct DoubleTapRecognizer: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case nothingYet
        case doubleTap
        /// What was pending is not a double tap (a hold, too slow, or spoiled by another key).
        case notDoubleTap
    }

    private enum State: Equatable {
        case idle
        case firstDown(Double)
        /// A first tap, released at this time, waiting for its second.
        case firstUp(Double)
        case secondDown(Double)
    }

    private var state = State.idle
    public let hold: Double
    public let gap: Double

    public init(hold: Double = TalkKeyTiming.holdSeconds, gap: Double = TalkKeyTiming.doubleTapGap) {
        self.hold = hold; self.gap = gap
    }

    /// The talk key went down.
    public mutating func keyDown(at t: Double) -> Verdict {
        switch state {
        case .idle:
            state = .firstDown(t); return .nothingYet
        case .firstUp(let up):
            if t - up <= gap { state = .secondDown(t); return .nothingYet }
            state = .firstDown(t)   // too slow: the first tap stands alone, and this press may be a new first tap
            return .notDoubleTap
        case .firstDown, .secondDown:
            return .nothingYet      // the key repeating while it is down
        }
    }

    /// The talk key went up.
    public mutating func keyUp(at t: Double) -> Verdict {
        switch state {
        case .firstDown(let down):
            if t - down < hold { state = .firstUp(t); return .nothingYet }
            state = .idle; return .notDoubleTap
        case .secondDown(let down):
            state = .idle
            return t - down < hold ? .doubleTap : .notDoubleTap
        case .idle, .firstUp:
            return .nothingYet
        }
    }

    /// Another key was pressed.
    public mutating func otherKey() -> Verdict {
        guard state != .idle else { return .nothingYet }
        state = .idle
        return .notDoubleTap
    }

    /// Time passed: a first tap whose window has closed stands alone.
    public mutating func tick(at t: Double) -> Verdict {
        guard case .firstUp(let up) = state, t - up > gap else { return .nothingYet }
        state = .idle
        return .notDoubleTap
    }

    /// A first tap waits for its second.
    public var awaitingSecondTap: Bool { if case .firstUp = state { return true }; return false }

    /// Nothing is pending.
    public var isIdle: Bool { state == .idle }
}

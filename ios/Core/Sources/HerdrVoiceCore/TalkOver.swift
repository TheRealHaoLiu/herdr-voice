import Foundation

// Talking over a reply (CONTRACT.md, "Which device speaks"): a recording that starts while a line is read pauses it, and how the
// recording ends decides what becomes of that line. Pure, so the phone, the Mac helper and the web page can be held to one table.

/// How a recording ended, as the rule of talking over a reply sees it.
public enum TalkOverEnding: String, Sendable, Equatable, CaseIterable {
    /// The message was sent. The phrase for yes is a message like any other.
    case sent
    /// The person cancelled it: Cancel, a slide away from the button, a headset's cancel gesture, a press while a message waits to go.
    case cancelled
    /// A hold found no finger on the button.
    case noFinger
    /// The app left the screen, or something else took it.
    case leftForeground
    /// The thread's screen was closed while a recording its button began was running.
    case leftThread
    /// The system took the microphone or the audio away (a call, the assistant, an alarm), or the microphone was lost.
    case interrupted
    /// The recording could not start or go on: no microphone, no permission, no speech model, the call way failed.
    case couldNotStart
    /// The phantom guard kept it from being sent: near silent, or a phantom phrase.
    case phantom
    /// The speech model failed on it.
    case transcriptionFailed
    /// It could not be sent, or the machine refused it.
    case sendFailed
    /// The whole message was the phrase that stops the agent.
    case stopPhrase
    /// A long silence ended it and what was heard was kept in the thread, not sent.
    case keptNotSent
    /// Too short to count.
    case tooShort
    /// Nothing was heard in it. Also a long silence (or the cap) ending a recording in which nothing was said.
    case nothingHeard
}

/// What becomes of the line a recording paused.
public enum TalkOverAnswer: String, Sendable, Equatable, CaseIterable {
    /// The line goes on from where it was paused.
    case resume
    /// The line is stopped and not read again. It stays heard (it counted as heard when it began); reading goes on with the next
    /// waiting line by the usual rules.
    case skip
    /// The message went: the rest of the line and that thread's waiting lines are dropped, and the message carries the note of how
    /// far the person heard.
    case drop
}

public enum TalkOverRule {
    /// The answer for a recording that ended this way. `replyPaused`: a line was being read when the recording started, so the
    /// recording paused it. Without one there is nothing to decide (nil), and every ending behaves as it does without a reply.
    ///
    /// | ending                                                    | answer |
    /// | sent                                                      | drop   |
    /// | tooShort, nothingHeard                                    | skip   |
    /// | cancelled, noFinger, leftForeground, leftThread,          | resume |
    /// | interrupted, couldNotStart, phantom, transcriptionFailed, |        |
    /// | sendFailed, stopPhrase, keptNotSent                       |        |
    public static func answer(_ ending: TalkOverEnding, replyPaused: Bool) -> TalkOverAnswer? {
        guard replyPaused else { return nil }
        switch ending {
        case .sent:
            return .drop
        case .tooShort, .nothingHeard:
            // a quick press with nothing said: the way to skip a line, and, pressed again and again, to get through a queue
            return .skip
        case .cancelled, .noFinger, .leftForeground, .leftThread, .interrupted, .couldNotStart, .phantom, .transcriptionFailed,
             .sendFailed, .stopPhrase, .keptNotSent:
            return .resume
        }
    }
}

/// What the person did not hear because a headset silenced the reading (previous track while a line is read), kept per thread until
/// the next message to that thread, which carries it as the notes of talking over a reply (`Interruption`, the same notes and
/// the same `hear` arguments). Nothing is sent at the moment of the silence.
public struct SilencedReplies: Sendable, Equatable {
    public private(set) var pending: [String: Interruption] = [:]
    public init() {}

    /// A silence cut the line being read (`playing`, nil when the voice held none) and dropped `queuedLines` waiting lines of
    /// `thread`. What is missed is worked out as when a person talks over a reply (`Interruption.forTalkingOver`); it is added to
    /// what the thread already holds (`Interruption.then`). Returns what this silence adds, nil when nothing was missed.
    @discardableResult
    public mutating func silence(thread: String, playing: PlayingLine?, queuedLines: Int) -> Interruption? {
        guard let now = Interruption.forTalkingOver(playing: playing, queuedLines: queuedLines) else { return nil }
        pending[thread] = pending[thread].map { $0.then(now) } ?? now
        return now
    }

    /// Takes what waits for `thread`, once: a second call gives nil.
    public mutating func take(thread: String) -> Interruption? { pending.removeValue(forKey: thread) }
    public func holds(thread: String) -> Bool { pending[thread] != nil }
}

extension Interruption {
    /// This, which came first, followed by `later`: the newest cut-off line gives the words heard (an earlier one stays when the
    /// later has none), and the counts of lines never played add up. Either may be nil.
    public func then(_ later: Interruption) -> Interruption {
        Interruption(heardTail: later.heardTail ?? heardTail, unheardLines: unheardLines + later.unheardLines)
    }
    public static func combine(_ first: Interruption?, _ later: Interruption?) -> Interruption? {
        guard let first else { return later }
        guard let later else { return first }
        return first.then(later)
    }
}

import Foundation

// The headset button, as pure types: what a press means, which recordings the
// screen may end, and what is said and played when a recording ends. The app only
// translates: the phone's remote commands in, audio and the recorder out.

// MARK: - what arrived

/// A command the phone passes on from a headset's buttons. A headset sends play, pause or the toggle for one press, depending
/// on what the phone believes is playing; a double press arrives as next track and a triple press as previous track.
/// Accessories also send play and pause by themselves (a headset connected to two devices when it changes device or loses one,
/// a car when its own voice assistant starts or ends), and the app cannot tell those from a press: so none of the three does
/// anything, except cancel a message waiting out its two seconds. Only the double press (next track), which no accessory
/// sends by itself, starts a recording, also while a line is read (the line is paused by the recording, as everywhere), and the triple
/// press (previous track) while a line is read silences the reading. A recording in the call way is sent by hanging up, which is not a remote command.
/// The setting "one press starts a recording" (`onePressStarts`) changes that for the person who has no accessory sending
/// play and pause by itself: then one press starts a recording, and the next press sends one the screen began.
public enum HeadsetCommand: String, Sendable, Equatable, CaseIterable {
    case play, pause, toggle, nextTrack, previousTrack

    /// Play, pause and toggle are the one press of the one button (and also what accessories send unasked).
    public var isPress: Bool { self == .play || self == .pause || self == .toggle }
}

/// What the app is doing when a command arrives.
public enum HeadsetActivity: String, Sendable, Equatable {
    /// Nothing is being said or recorded.
    case idle
    /// A line is being read aloud.
    case reading
    /// A recording that this button started is running.
    case recording
    /// Anything else that must not be disturbed: a clip being transcribed or sent, a recording held with a finger on the screen.
    case busy
    /// A message of the call way waits two seconds to be sent: any command cancels it.
    case holding
}

public enum HeadsetAction: String, Sendable, Equatable {
    case start, send, cancel, nothing
    /// Make the next favourite thread the speaking thread.
    case moveNext
    /// The line being read stops and everything waiting in the speaking thread is dropped, as the tap on the line does.
    case silence
}

public struct HeadsetDecision: Sendable, Equatable {
    public var action: HeadsetAction
    /// Why, in a few words, for the log.
    public var reason: String
}

/// The rules of the button. It has no memory: each command is decided on its own.
public struct HeadsetButtonRules: Sendable {
    public init() {}

    /// Decides what a command does. `at` is a monotonic time in seconds (the system's uptime; unused now that one press decides
    /// nothing by its timing). `inCall`: the recording is the headset button's own, through a call, which has no cancel.
    ///
    /// | command                 | idle      | reading   | recording                            | busy    | holding |
    /// | play / pause / toggle   | nothing   | nothing   | nothing                              | nothing | cancel  |
    /// | next track (double)     | start     | start     | cancel (nothing in the call way)     | nothing | cancel  |
    /// | previous track (triple) | moveNext  | silence   | nothing                              | nothing | cancel  |
    ///
    /// With `onePressStarts` the first row becomes (the other rows stay as they are):
    ///
    /// | play / pause / toggle   | start     | start     | send (nothing in the call way)       | nothing | cancel  |
    public mutating func handle(_ command: HeadsetCommand, at: TimeInterval, enabled: Bool, hasSpeakingThread: Bool,
                                activity: HeadsetActivity, inCall: Bool = false, onePressStarts: Bool = false) -> HeadsetDecision {
        guard enabled else { return .init(action: .nothing, reason: "the setting is off") }
        guard hasSpeakingThread else { return .init(action: .nothing, reason: "no speaking thread") }
        // a message waiting out its two seconds: any command of the button, whatever it is, cancels it
        if activity == .holding {
            return .init(action: .cancel, reason: "a command in the two seconds in which the message can be cancelled")
        }
        switch command {
        case .previousTrack:
            // the triple press: moves to the next starred thread; nothing is moved while recording or busy
            switch activity {
            case .idle: return .init(action: .moveNext, reason: "three presses (previous track) move to the next starred thread")
            case .reading: return .init(action: .silence, reason: "three presses (previous track) while a line is read: the reading stops and what waits is dropped")
            default: return .init(action: .nothing, reason: "previous track does nothing now")
            }
        case .nextTrack:
            switch activity {
            case .idle: return .init(action: .start, reason: "double press (next track) while idle: starts a recording")
            case .reading: return .init(action: .start, reason: "double press (next track) while a line is read: the reading stops and a recording starts")
            case .recording:
                // the double press: only a recording of this button is cancelled by it, and not in the call way (no cancel there)
                if inCall { return .init(action: .nothing, reason: "no cancel in the call way") }
                return .init(action: .cancel, reason: "double press during a recording")
            default: return .init(action: .nothing, reason: "next track does nothing now")
            }
        case .play, .pause, .toggle:
            if onePressStarts {
                switch activity {
                case .idle: return .init(action: .start, reason: "one press while idle: starts a recording")
                case .reading: return .init(action: .start, reason: "one press while a line is read: the reading stops and a recording starts")
                case .recording:
                    // in the call way the hang-up sends; a recording the screen began (no call) is sent by the press
                    if inCall { return .init(action: .nothing, reason: "in the call way the hang-up sends") }
                    return .init(action: .send, reason: "one press ends a recording the screen began, and sends it")
                default: return .init(action: .nothing, reason: "one press does nothing now")
                }
            }
            // one press does nothing: headsets and cars send play and pause by themselves
            return .init(action: .nothing, reason: "one press does nothing: headsets and cars send play and pause by themselves")
        }
    }
}

// MARK: - recordings without a finger

/// How a recording began. A finger on the app's own button is the only start the screen may end.
public enum RecordingOrigin: String, Sendable, Equatable {
    case finger
    case headset
}

/// What happened to a recording or to the thing it depends on.
public enum RecordingEvent: String, Sendable, Equatable {
    /// The scene went inactive or to the background, or the touch was cancelled by the system.
    case sceneChange
    /// The check that no hold runs without a finger on the button.
    case noFinger
    /// A call, the assistant, an alarm or the system took the microphone or the audio away.
    case systemInterruption
}

public enum RecordingGuard {
    /// Whether the event ends the recording (nothing is sent). `locked` is true for a recording the person locked on.
    ///
    /// - A held recording (finger, not locked) ends on every event, as before.
    /// - A recording the person locked on with a finger on the app's own button is not touched, as before.
    /// - A recording without a finger on the button (the headset) is never ended by the screen
    ///   changing or by the guard for a stuck hold; only the person, or the system taking the audio away, ends it.
    public static func ends(origin: RecordingOrigin, locked: Bool, event: RecordingEvent) -> Bool {
        switch origin {
        case .finger:
            return !locked
        case .headset:
            return event == .systemInterruption
        }
    }
}

// MARK: - the three sounds and what is said with them

/// A tone the app makes itself. Made in code (`Tones`), clearly different by ear.
public enum Cue: String, Sendable, Equatable, CaseIterable {
    /// Recording has begun: the person speaks after it.
    case started
    /// The message was sent.
    case sent
    /// The recording was cancelled, or nothing could be sent.
    case notSent
}

public enum HeadsetOutcome: Sendable, Equatable {
    case recordingStarted
    case sent
    case cancelled
    /// The system took the microphone away.
    case interrupted
    case tooShort
    case nothingHeard
    case phantom
    case deliveryFailed
    /// The microphone, the speech model or the permission was not there; the reason is a short sentence.
    case couldNotStart(String)
    /// The call way did not work: the system refused the call, gave no sound in time, or ended the call for its own reasons.
    case callWayFailed
    /// Next or previous track with no favourite thread whose session is there.
    case noFavourites
    /// The phrase that stops the agent: the turn was stopped / the agent was not working / the stop did not work (the agent
    /// still works after the presses, or the call failed).
    case agentStopped
    case nothingToStop
    case couldNotStop
    /// A long silence ended the recording and what was heard was kept in the thread, not sent.
    case keptNotSent
}

/// What a stop came to, from what `hear --stop` answered. The app never says the agent was stopped before `hear` says so.
public enum StopReport {
    /// `stopped`: stopped. `not-stopped not-working`: there was nothing to stop. Anything else, still working (exit 3), any
    /// other line, or no answer at all (nil: the call failed): it could not be stopped.
    public static func outcome(_ reply: HearReply?) -> HeadsetOutcome {
        guard let reply else { return .couldNotStop }
        if reply.status == "stopped" { return .agentStopped }
        if reply.status == "not-stopped" && reply.detail == "not-working" { return .nothingToStop }
        return .couldNotStop
    }

    /// The same in words for the screen. `why`: what went wrong, a sentence, for a stop that failed.
    public static func notice(_ outcome: HeadsetOutcome, why: String? = nil) -> String {
        switch outcome {
        case .agentStopped: return "The agent was stopped."
        case .nothingToStop: return "The agent was not working, so there was nothing to stop."
        default:
            let w = why?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "The agent could not be stopped." + (w.isEmpty ? "" : " \(w)")
        }
    }
}

public struct HeadsetCuePlan: Sendable, Equatable {
    public var cue: Cue
    /// Spoken after the tone, or nil. Never set while muted.
    public var words: String?
}

public enum HeadsetCues {
    /// The tone and the words for an outcome. A mute keeps the tone and drops the words.
    public static func plan(_ outcome: HeadsetOutcome, muted: Bool) -> HeadsetCuePlan {
        let (cue, words): (Cue, String?)
        switch outcome {
        case .recordingStarted: (cue, words) = (.started, nil)
        case .sent: (cue, words) = (.sent, nil)
        case .cancelled: (cue, words) = (.notSent, nil)
        case .interrupted: (cue, words) = (.notSent, nil)
        case .tooShort: (cue, words) = (.notSent, "Too short.")
        case .nothingHeard: (cue, words) = (.notSent, "Nothing heard.")
        case .phantom: (cue, words) = (.notSent, "Nothing sent. That did not sound like a message.")
        case .deliveryFailed: (cue, words) = (.notSent, "Could not send.")
        case .couldNotStart(let why): (cue, words) = (.notSent, why)
        case .callWayFailed: (cue, words) = (.notSent, "The call way did not work.")
        case .noFavourites: (cue, words) = (.notSent, "No favourite threads. Star one in the app.")
        case .agentStopped: (cue, words) = (.sent, "Agent stopped.")
        case .nothingToStop: (cue, words) = (.notSent, "Nothing to stop.")
        case .couldNotStop: (cue, words) = (.notSent, "Could not stop the agent.")
        case .keptNotSent: (cue, words) = (.notSent, "Not sent. Kept in the thread.")
        }
        return HeadsetCuePlan(cue: cue, words: muted ? nil : words)
    }

    /// What is said at a press before anything is recorded: the thread's name as the list shows it. It is said whether or not the
    /// voice is muted (a muted app still tells the person where the message will go).
    public static func nameWords(_ thread: String) -> String {
        let t = thread.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Unnamed session" : t
    }
}

// MARK: - the microphone

/// Tells a recorder's stop that was asked for earlier from a start that came after it, so that a stop that is
/// still running cannot tear down the next recording's microphone.
public struct MicTurn: Sendable, Equatable {
    public private(set) var generation = 0

    public init() {}

    /// A recording starts its microphone; returns the number of this turn.
    public mutating func begin() -> Int { generation += 1; return generation }
    /// The turn a stop belongs to, taken when the stop is asked for.
    public var current: Int { generation }
    /// Whether a stop asked for in `turn` may still switch the microphone off: only when no later turn began.
    public func mayTearDown(turn: Int) -> Bool { turn == generation }
}

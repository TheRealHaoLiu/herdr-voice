import Foundation

// What happens between a press of the headset button and the moment sound is kept, and between the end of a recording and the
// moment the message is sent, as a pure state machine: events go in, steps come out, and nothing
// here touches audio. The app carries out the steps and reports what came of them. Each recording goes through a call:
//
//   press, let go of the app's own audio, ask for a call, the system says the call's audio is active, start the engine, tone,
//   keep sound, say the name over the call (when it is on); the person hangs up, the clip is stopped and its text made while the
//   message waits two seconds in which any press cancels it, then it is sent
//
// A recording the headset button started can also end by itself, by a long silence or by the cap on its length.
// The call framework sits behind `CallFramework`, so the order of steps is tested with a fake.

public enum HeadsetFlowTimer: String, Sendable, Equatable, CaseIterable {
    /// The call's audio was not active in time.
    case callAudio
    /// The tone is over: sound is kept from here.
    case tone
    /// The system did not confirm that the call ended: go on.
    case callEnd
    /// The system did not give the session back: take it anyway.
    case restore
    /// The two seconds in which a message waiting after a call can be cancelled.
    case undo

    /// How long each may take, in seconds.
    public var seconds: Double {
        switch self {
        case .callAudio: return 4
        case .tone: return Tones.duration(.started) + 0.05
        case .callEnd: return 3
        case .restore: return 1.5
        case .undo: return HeadsetFlow.undoSeconds
        }
    }
}

public enum HeadsetFlowEvent: Equatable, Sendable {
    /// The rules said start. `speakName`: the setting that says the thread's name at the press.
    case press(name: String, speakName: Bool = true)
    case engineStarted
    case engineFailed(String)
    case audioReleased
    /// The tone is playing now (the player's play() returned): the time it takes is counted from here, not from the asking.
    case toneStarted
    case callRequestAnswered(error: String?)
    case callAudioActive
    case callAudioDeactivated
    /// The call is over. `byPerson`: the headset's button or the call screen; otherwise the system's own reasons or the app's own request.
    case callEnded(byPerson: Bool)
    /// A press (or the call screen) while a recording of this button runs: send.
    case sendPressed
    /// The system took the microphone away.
    case interrupted
    /// The app could not go on (the recorder did not start, no sound arrived): nothing is sent, with this outcome's tone and words.
    case failed(HeadsetOutcome)
    case timer(HeadsetFlowTimer)
    /// The text of the clip that was stopped for the two seconds is ready (or it is known that there is none to send).
    case textReady
    /// Any command of the headset's button (play, pause, next, previous) while a message waits its two seconds.
    case anyPress
    /// A long silence or the cap ended the recording. `spoke`: any speech was heard; `sends`: the setting that says whether it is sent.
    case recordingTimeout(spoke: Bool, sends: Bool)
}

public enum HeadsetStep: Equatable, Sendable {
    /// Say the name with the system voice (also while muted).
    case sayName(String)
    /// Stop the app's own audio and give the session up, so the system can hand it to the call.
    case releaseOwnAudio
    case requestCall(name: String)
    case endCall
    /// The call's audio is active: start the engine on the hands-free route (sound thrown away until `keepSound`).
    case startCallEngine
    case playTone(Cue)
    /// Keep sound from now on (the recording begins).
    case keepSound
    case arm(HeadsetFlowTimer)
    case cancel(HeadsetFlowTimer)
    /// Stop the recording and send its clip at once.
    case sendClip
    /// Stop the recording and start making its text; the message is held and nothing is sent until `deliverHeld`. The app tells
    /// the flow with `textReady` when the text is made.
    case stopClip
    /// The two seconds are over (or the text came after them) and nobody cancelled: send the held message now.
    case deliverHeld
    /// A press cancelled the held message: throw it away, whether its text is ready or not.
    case discardHeld
    /// Stop the recording and keep what was heard in the thread, not sent.
    case keepClip
    /// Stop the recording and throw it away; no sound.
    case dropClip
    /// The tone and the words of an outcome.
    case cue(HeadsetOutcome)
    /// The app takes its waiting state and the button back.
    case restoreWaiting
}

public struct HeadsetFlow: Sendable {
    /// The time in which a message of the call way can be cancelled after the call ended.
    public static let undoSeconds = 2.0

    public enum Phase: Equatable, Sendable {
        case idle
        case releasingAudio
        case callRequested
        case startingCallEngine
        case playingTone
        case recording
        /// The app asked the call to end; `then` is what follows once it is over.
        case endingCall(then: After)
        /// The call is over; waiting for the system to give the session back.
        case restoring(then: After)
    }

    /// What follows the end of a call.
    public enum After: Equatable, Sendable {
        case nothing
        /// The person ended the recording: the message waits two seconds before it is sent.
        case send
        case cue(HeadsetOutcome)
        /// The recording ended by itself (a long silence or the cap).
        case timeout(spoke: Bool, sends: Bool)
    }

    /// A message waiting after a call ended (the two seconds), apart from the phase: the session is given back while it waits.
    public enum Held: Equatable, Sendable {
        case none
        /// The two seconds run. `ready`: the text is made.
        case window(ready: Bool)
        /// The two seconds are over and nobody cancelled, but the text is not made yet: it is sent when it is.
        case late
        /// A press cancelled it before its text was made: the text, when it comes, is thrown away.
        case cancelled
    }

    public private(set) var phase = Phase.idle
    public private(set) var held = Held.none
    private var name = ""
    private var speakName = true

    public init() {}

    /// Anything between the press and the end of the recording or the restoring.
    public var isActive: Bool { phase != .idle }
    /// A message waits its two seconds: any command of the button cancels it.
    public var isHolding: Bool { if case .window = held { return true }; return false }
    /// A call of the app's own exists or is being asked for or ended.
    public var callInvolved: Bool {
        switch phase {
        case .callRequested, .startingCallEngine, .endingCall, .restoring, .releasingAudio, .playingTone, .recording: return true
        case .idle: return false
        }
    }
    /// The recording that this flow started has begun keeping sound.
    private var isEnding: Bool { if case .endingCall = phase { return true }; if case .restoring = phase { return true }; return false }
    public var isRecording: Bool { phase == .recording }

    public mutating func handle(_ event: HeadsetFlowEvent) -> [HeadsetStep] {
        // the held message first: its events do not belong to the phase
        switch (held, event) {
        case (.window(false), .textReady): held = .window(ready: true); return []
        case (.window(true), .timer(.undo)): held = .none; return [.deliverHeld]
        case (.window(false), .timer(.undo)): held = .late; return []
        case (.late, .textReady): held = .none; return [.deliverHeld]
        case (.window(let ready), .anyPress):
            held = ready ? .none : .cancelled
            return [.cancel(.undo), .discardHeld, .cue(.cancelled)]
        case (.cancelled, .textReady): held = .none; return []
        default: break
        }
        switch (phase, event) {
        // MARK: start
        case (.idle, .press(let n, let say)):
            name = n; speakName = say
            phase = .releasingAudio; return [.releaseOwnAudio]   // no name before the call

        // MARK: the call
        case (.releasingAudio, .audioReleased):
            phase = .callRequested
            return [.requestCall(name: name), .arm(.callAudio)]
        case (.callRequested, .callRequestAnswered(let error)):
            if error != nil { return fail(.callWayFailed, callExists: false) }
            return []
        case (.callRequested, .callAudioActive):
            phase = .startingCallEngine
            return [.cancel(.callAudio), .startCallEngine]
        case (.callRequested, .timer(.callAudio)):
            return fail(.callWayFailed, callExists: true)
        case (.startingCallEngine, .engineStarted):
            return startTone()
        case (.startingCallEngine, .engineFailed):
            return fail(.callWayFailed, callExists: true)

        // MARK: the tone, then sound is kept
        case (.playingTone, .toneStarted):
            return [.arm(.tone)]
        case (.playingTone, .timer(.tone)):
            phase = .recording
            // the name is said over the call, while the recording already runs
            return speakName ? [.keepSound, .sayName(name)] : [.keepSound]

        // MARK: recording ends
        case (.recording, .sendPressed):
            phase = .endingCall(then: .send)
            return [.endCall, .arm(.callEnd)]
        case (.recording, .recordingTimeout(let spoke, let sends)):
            phase = .endingCall(then: .timeout(spoke: spoke, sends: sends))
            return [.endCall, .arm(.callEnd)]
        case (_, .interrupted) where phase != .idle && !isEnding:
            return fail(.interrupted, callExists: callInvolved)
        case (_, .failed(let outcome)) where phase != .idle && !isEnding:
            return fail(outcome, callExists: callInvolved)

        // MARK: the call is over
        case (.endingCall(let then), .callEnded), (.endingCall(let then), .timer(.callEnd)):
            let (steps, carry) = afterCall(then)
            phase = .restoring(then: carry)
            return [.cancel(.callEnd)] + steps + [.arm(.restore)]
        case (.endingCall(let then), .callAudioDeactivated):
            let (steps, carry) = afterCall(then)
            return [.cancel(.callEnd)] + steps + restore(carry)
        case (.restoring(let then), .callAudioDeactivated), (.restoring(let then), .timer(.restore)):
            return restore(then)
        case (.restoring, _), (.endingCall, _):
            return []
        case (.callRequested, .callEnded(let byPerson)), (.startingCallEngine, .callEnded(let byPerson)),
             (.playingTone, .callEnded(let byPerson)):
            phase = .restoring(then: .cue(byPerson ? .cancelled : .callWayFailed))
            return [.cancel(.callAudio), .cancel(.tone), .dropClip, .arm(.restore)]
        case (.recording, .callEnded(let byPerson)):
            if byPerson {
                // the person hung up (the headset's button or the call screen): the message waits its two seconds
                phase = .restoring(then: .nothing)
                return hold() + [.arm(.restore)]
            }
            phase = .restoring(then: .cue(.callWayFailed))
            return [.dropClip, .arm(.restore)]
        case (.releasingAudio, .callEnded):
            return []

        default:
            return []
        }
    }

    // MARK: pieces

    private mutating func startTone() -> [HeadsetStep] {
        phase = .playingTone
        return [.playTone(.started)]
    }

    /// The clip is stopped and its text is made while the message waits.
    private mutating func hold() -> [HeadsetStep] {
        held = .window(ready: false)
        return [.stopClip, .arm(.undo)]
    }

    /// What a recording that ended by itself comes to, once the call is over.
    private func ending(spoke: Bool, sends: Bool) -> [HeadsetStep] {
        if !spoke { return [.dropClip, .cue(.nothingHeard)] }
        return sends ? [.sendClip] : [.keepClip]
    }

    /// The call is over: what is done now, and what the restoring carries on to.
    private mutating func afterCall(_ then: After) -> (steps: [HeadsetStep], carry: After) {
        switch then {
        case .send: return (hold(), .nothing)
        case .timeout(let spoke, let sends): return (ending(spoke: spoke, sends: sends), .nothing)
        default: return ([], then)
        }
    }

    /// Something went wrong: nothing is sent, the call (if any) is ended, the third tone with a spoken reason.
    private mutating func fail(_ outcome: HeadsetOutcome, callExists: Bool) -> [HeadsetStep] {
        var steps: [HeadsetStep] = [.cancel(.callAudio), .cancel(.tone), .dropClip]
        if callExists {
            phase = .endingCall(then: .cue(outcome))
            steps += [.endCall, .arm(.callEnd)]
        } else {
            phase = .idle
            steps += [.restoreWaiting, .cue(outcome)]
        }
        return steps
    }

    private mutating func restore(_ then: After) -> [HeadsetStep] {
        phase = .idle
        var steps: [HeadsetStep] = [.cancel(.callEnd), .cancel(.restore), .restoreWaiting]
        if case .cue(let o) = then { steps.append(.cue(o)) }
        return steps
    }
}

// MARK: - the call framework behind a protocol

/// What the system's call framework tells the app, in the app's own words.
public enum CallFrameworkEvent: Equatable, Sendable {
    /// The system answered the request to place the call.
    case requestAnswered(error: String?)
    /// The system says the call's audio is active: the session is the app's to record with.
    case audioActive
    /// The system took the call's audio session away again.
    case audioDeactivated
    /// The call ended. `byPerson`: not asked for by the app and not a reset.
    case ended(byPerson: Bool)
}

public protocol CallFramework: AnyObject {
    /// Set by the runner; the framework reports every answer through it.
    var onEvent: ((CallFrameworkEvent) -> Void)? { get set }
    /// Place an outgoing call named for the thread that goes nowhere (no ringing, not in recent calls).
    func requestStart(name: String)
    /// End the call the app placed.
    func requestEnd()
}

public protocol HeadsetFlowEffects: AnyObject {
    /// Carry out one step (everything but the call framework's own two).
    func perform(_ step: HeadsetStep)
}

/// Runs a `HeadsetFlow`: steps go to the effects and the call framework; events are handled one at a time even when a step
/// answers at once, so the order of steps is the order the machine gave them.
public final class HeadsetFlowRunner {
    public private(set) var flow = HeadsetFlow()
    private let effects: HeadsetFlowEffects
    private let call: CallFramework
    private var queue: [HeadsetFlowEvent] = []
    private var draining = false
    /// Every event and step in order, for the log.
    public var trace: (String) -> Void = { _ in }

    public init(effects: HeadsetFlowEffects, call: CallFramework) {
        self.effects = effects; self.call = call
        call.onEvent = { [weak self] e in self?.callEvent(e) }
    }

    public var isActive: Bool { flow.isActive }

    public func send(_ event: HeadsetFlowEvent) {
        queue.append(event)
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !queue.isEmpty {
            let e = queue.removeFirst()
            let before = flow.phase
            let steps = flow.handle(e)
            trace("flow: \(Self.short(e)) in \(before) -> \(flow.phase)\(steps.isEmpty ? "" : ": \(steps.map(Self.short).joined(separator: ", "))")")
            for s in steps {
                switch s {
                case .requestCall(let name): call.requestStart(name: name)
                case .endCall: call.requestEnd()
                default: effects.perform(s)
                }
            }
        }
    }

    /// The case name only: a name or a sentence inside an event never reaches the log.
    static func short<T>(_ v: T) -> String {
        let m = Mirror(reflecting: v)
        if m.displayStyle == .enum, let c = m.children.first { return c.label ?? String(describing: v) }
        return String(describing: v)
    }

    private func callEvent(_ e: CallFrameworkEvent) {
        switch e {
        case .requestAnswered(let error): send(.callRequestAnswered(error: error))
        case .audioActive: send(.callAudioActive)
        case .audioDeactivated: send(.callAudioDeactivated)
        case .ended(let byPerson): send(.callEnded(byPerson: byPerson))
        }
    }
}

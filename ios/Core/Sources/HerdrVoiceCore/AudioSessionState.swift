import Foundation

// What the app does with the phone's audio, as a pure type. The app's
// audio session is always in one of three states, each a named value here, and nowhere else:
//
//   keeping alive   the app only holds the session so it can speak later; other apps' audio plays on
//   reading a line  an agent's line is being read aloud; other apps' audio is paused
//   recording       the talk button is held or locked on; other apps' audio is paused
//
// The type only decides; the app applies the decision to AVAudioSession and logs every change.

public enum AudioMode: String, Sendable, Equatable, CaseIterable {
    case keepingAlive
    case readingLine
    case recording

    /// Other apps' audio keeps playing alongside ours (the session mixes).
    public var mixesWithOthers: Bool { self == .keepingAlive }
    /// Other apps' audio is paused while we are in this state.
    public var pausesOthers: Bool { !mixesWithOthers }

    public var title: String {
        switch self {
        case .keepingAlive: return "keeping alive"
        case .readingLine: return "reading a line"
        case .recording: return "recording"
        }
    }
}

public struct AudioSessionState: Sendable, Equatable {
    /// The app is holding its background session (a speaking thread exists and the quiet time has not run out).
    public private(set) var held = false
    /// A line is being read aloud (also while it is paused for the person to talk).
    public private(set) var reading = false
    /// The microphone is being recorded for a message.
    public private(set) var recording = false
    /// The headset button is wanted: the app must be the phone's player, so while it only
    /// waits (keeping alive) the session no longer mixes with other apps.
    public private(set) var button = false
    /// The setting "keep idle silence off the headset" (on in the app unless the person turned it off).
    public private(set) var idleSilenceOnSpeaker: Bool
    /// A tone or a short spoken cue is sounding (outside a call): the silence may use the headset again meanwhile, so the
    /// cue is heard where the person listens.
    public private(set) var cueSounding = false
    /// The id of the latest cue; only the end of that one clears `cueSounding` (an older cue that ends late changes nothing).
    public private(set) var cue = 0

    /// `idleSilenceOnSpeaker`: the setting as it is stored (the app passes it at launch; a plain state has it off).
    public init(idleSilenceOnSpeaker: Bool = false) { self.idleSilenceOnSpeaker = idleSilenceOnSpeaker }

    /// The state the session is in, or nil when the app holds no session at all.
    public var mode: AudioMode? {
        if recording { return .recording }
        if reading { return .readingLine }
        return held ? .keepingAlive : nil
    }

    /// The silent loop is kept off the Bluetooth route now (it plays on the phone's own speaker): see `IdleSilenceRoute`.
    public var silenceOnSpeaker: Bool {
        IdleSilenceRoute.onPhoneSpeaker(mode: mode, button: button, switchOn: idleSilenceOnSpeaker, cueSounding: cueSounding)
    }

    /// One step from one mode to another.
    public struct Change: Sendable, Equatable {
        public var from: AudioMode?
        public var to: AudioMode?
        /// The headset button was held before and after (it only matters while keeping alive).
        public var fromButton = false
        public var toButton = false
        /// The silence was kept off the Bluetooth route before and after (`AudioSessionState.silenceOnSpeaker`).
        public var fromSpeaker = false
        public var toSpeaker = false
        public init(from: AudioMode?, to: AudioMode?, fromButton: Bool = false, toButton: Bool = false,
                    fromSpeaker: Bool = false, toSpeaker: Bool = false) {
            self.from = from; self.to = to; self.fromButton = fromButton; self.toButton = toButton
            self.fromSpeaker = fromSpeaker; self.toSpeaker = toSpeaker
        }
        /// Other apps' audio is paused in the state before, or after: keeping alive with the headset button does not mix.
        public var fromPausesOthers: Bool { from.map { $0.pausesOthers || fromButton } ?? false }
        public var toPausesOthers: Bool { to.map { $0.pausesOthers || toButton } ?? false }
        /// Other apps were paused by us and now may resume: leaving a pausing state for keeping alive or for
        /// nothing. The app deactivates the session with `notifyOthersOnDeactivation` then.
        public var tellOthersTheyMayResume: Bool { fromPausesOthers && !toPausesOthers }
        /// The line for the log.
        public var logText: String {
            func title(_ m: AudioMode?, _ button: Bool, _ speaker: Bool) -> String {
                guard let m else { return "not held" }
                let t = button && m == .keepingAlive ? "keeping alive for the headset button" : m.title
                return speaker ? t + ", silence on the phone's speaker" : t
            }
            var s = "audio session: \(title(from, fromButton, fromSpeaker)) -> \(title(to, toButton, toSpeaker)) (others \(to == nil ? "free" : (toPausesOthers ? "paused" : "mixed")))"
            if tellOthersTheyMayResume { s += ", others told they may resume" }
            return s
        }
    }

    /// What the app asks of the session in this moment: the state, whether the headset button is wanted, and whether the
    /// silence stays off the Bluetooth route.
    private var configuration: (AudioMode?, Bool, Bool) { (mode, mode == .keepingAlive && button, silenceOnSpeaker) }

    private mutating func apply(_ change: (inout AudioSessionState) -> Void) -> Change? {
        let before = configuration
        change(&self)
        let after = configuration
        return before == after ? nil : Change(from: before.0, to: after.0, fromButton: before.1, toButton: after.1,
                                              fromSpeaker: before.2, toSpeaker: after.2)
    }

    /// The app takes the session (a thread starts speaking, or the app comes back to the front).
    public mutating func hold() -> Change? { apply { $0.held = true } }
    /// The app lets go of the session (quiet time ran out, or nothing is left to speak for). A cue that was sounding is over too:
    /// nothing is left to play it on.
    public mutating func release() -> Change? { apply { $0.held = false; $0.reading = false; $0.recording = false; $0.cueSounding = false } }
    /// The headset button is wanted or not (the setting is on and there is a speaking thread). Changes how the waiting session
    /// treats other apps; nothing else.
    public mutating func setButton(_ on: Bool) -> Change? { apply { $0.button = on } }
    /// A line starts or stops being read.
    public mutating func setReading(_ on: Bool) -> Change? { apply { $0.reading = on } }
    /// A recording starts or ends.
    public mutating func setRecording(_ on: Bool) -> Change? { apply { $0.recording = on } }
    /// The setting "keep idle silence off the headset" changed.
    public mutating func setIdleSilenceOnSpeaker(_ on: Bool) -> Change? { apply { $0.idleSilenceOnSpeaker = on } }

    /// A tone or a spoken cue is about to sound: the silence may use the Bluetooth route until the cue ends. Returns the cue's
    /// id (for `endCue`) and the change, if the session must change for it. A cue that begins while another sounds takes its place.
    public mutating func beginCue() -> (id: Int, change: Change?) {
        let id = cue + 1
        let change = apply { $0.cue = id; $0.cueSounding = true }
        return (id, change)
    }
    /// The cue with this id is over. Nothing changes when a later cue has taken its place or no cue is sounding.
    public mutating func endCue(_ id: Int) -> Change? {
        guard cueSounding, cue == id else { return nil }
        return apply { $0.cueSounding = false }
    }
    /// Whatever cue is sounding is over (a press starts a message, or the call takes the session).
    public mutating func endAnyCue() -> Change? { apply { $0.cueSounding = false } }
    /// The cue with this id is the one sounding now.
    public func isSounding(_ id: Int) -> Bool { cueSounding && cue == id }
}

/// "Keep idle silence off the headset": whether the silent keep-alive loop leaves the Bluetooth route alone. A headset connected to
/// two devices answered the idle silent stream with a pause every few seconds; on the phone's own speaker it does not. A line read
/// aloud and a recording are other states and keep the Bluetooth route; a tone or a short spoken cue lets the silence onto it while
/// it sounds, so the cue is heard on the headset.
public enum IdleSilenceRoute {
    /// True when the category options must leave out the Bluetooth stereo route, so the silent loop plays through the phone's own
    /// speaker: only while keeping alive, only with the headset button wanted, only with the setting on, and not while a cue sounds.
    public static func onPhoneSpeaker(mode: AudioMode?, button: Bool, switchOn: Bool, cueSounding: Bool) -> Bool {
        switchOn && button && mode == .keepingAlive && !cueSounding
    }
}

/// The audio output as kinds of port (`AVAudioSession.Port` raw values), for the wait before a cue's tone.
public enum CueRoute {
    /// The phone's own speaker and receiver.
    public static let phonePorts: Set<String> = ["Speaker", "Receiver"]
    /// The output has left the phone's own speaker and receiver (a headset or another device has it).
    public static func leftThePhone(outputs: [String]) -> Bool {
        !outputs.isEmpty && !outputs.allSatisfy { phonePorts.contains($0) }
    }
    /// How long a tone (or the first spoken words) waits at most for the output to leave the phone, in seconds. On a real phone
    /// the output took between 0.9 and 1.4 seconds to reach the headset after the category change.
    public static let waitLimit = 2.0
    /// The safety for a cue whose end is never reported (words that never finish), in seconds after its last part began.
    public static let safetySeconds = 5.0
}

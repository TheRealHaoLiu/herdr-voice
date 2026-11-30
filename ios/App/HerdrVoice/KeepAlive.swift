// Keeps the app running in the background while there is a speaking thread, the way a music app does: it
// plays silence on the app's audio session (`UIBackgroundModes` lists `audio`). It lets go after the
// configured quiet time with no speech in either direction, and then a backgrounded app is suspended again.
//
// It also owns the app's audio session. The session is always in one of three states, which are named values
// of `AudioMode` in Core (the only place they are defined) and every change is logged:
//
//   keeping alive   mixes with other apps (their audio plays on)
//   reading a line  does not mix: other apps' audio is paused
//   recording       does not mix: other apps' audio is paused
//
// With the headset button wanted (`setHeadsetButton`), keeping alive does not mix either: a phone gives the button to
// the one app it shows as playing, and an app that mixes is not that one. Then, unless the person turned it off, the silent
// loop is kept off the Bluetooth route (it plays on the phone's own speaker): a headset connected to two devices answered the
// idle silent stream with a pause every few seconds. A tone or a short spoken cue lets the silence onto the headset while it
// sounds (`beginCue`), so the cue is heard where the person listens. `AudioSessionState` in Core decides all of it.
// (There is no choice of microphone and no hands-free route held while waiting.)
//
// While the call way records (`suspendForCall`) the session belongs to the system's call framework: this class neither
// configures nor activates it, and the silent loop is stopped, until `resumeAfterCall`.
//
// Leaving a pausing state for keeping alive, or for nothing, deactivates the session with
// `notifyOthersOnDeactivation`, which tells the other apps they may resume (whether one does is up to it).
import AVFoundation
import Foundation
import HerdrVoiceCore

@MainActor
final class KeepAlive {
    private(set) var audio = AudioSessionState()
    /// The silent loop is playing and the session is held.
    var engaged: Bool { audio.held }
    var mode: AudioMode? { audio.mode }
    private(set) var lastActivity = Date()

    /// Seconds of quiet before letting go; 0 means never.
    var quietSeconds: () -> TimeInterval = { 0 }
    /// True while a line is being read or the person is talking: never let go in the middle of that.
    var isBusy: () -> Bool = { false }
    /// Called after the session was let go because of the quiet time.
    var onQuietRelease: () -> Void = {}
    /// Called whenever `engaged` changes.
    var onChange: () -> Void = {}
    /// Called after the session was taken (the recorder is made ready then).
    var onEngaged: () -> Void = {}
    /// Called (on the main actor) when something else took the audio: a call, Siri, an alarm.
    var onInterruptionBegan: () -> Void = {}
    /// Called after an interruption ended and the session was taken again (the headset button is asserted again then).
    var onInterruptionEnded: () -> Void = {}
    var log: (String) -> Void = { _ in }

    private let controller = AudioSessionController()
    /// The audio queue the session changes run on (the recorder starts and stops its microphone there too).
    var queue: AudioSessionController { controller }
    private var watcher: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            Task { @MainActor in
                if self?.callHasTheSession == true { self?.log("audio interruption \(type == .began ? "began" : "ended") while the call has the session: left to the call"); return }
                if type == .began { self?.log("audio interruption began"); self?.onInterruptionBegan() }
                if type == .ended { self?.resumeAfterInterruption() }
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if self?.callHasTheSession == true { return }
                self?.resumeAfterInterruption()
            }
        })
        // the route (input and output) is logged whenever it changes: port kinds only, never the names of devices
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let text = "audio route changed (\(reason.map { AudioRouteText.reason($0) } ?? "unknown")): \(AudioRouteText.describe(AVAudioSession.sharedInstance()))"
            Task { @MainActor in self?.log(text) }
        })
        controller.log = { [weak self] text in Task { @MainActor in self?.log(text) } }
    }

    /// Start (or keep) holding the session, and count this moment as activity.
    func engage() {
        lastActivity = Date()
        guard let change = audio.hold() else { return }
        apply(change)
        log("keepalive engaged")
        watch()
        onChange()
        onEngaged()
    }

    /// The headset button is wanted or not: the waiting session stops or starts mixing with other apps.
    func setHeadsetButton(_ on: Bool) {
        guard let change = audio.setButton(on) else { return }
        apply(change)
        onChange()
    }

    /// The setting "keep idle silence off the headset" (`AudioSessionState.idleSilenceOnSpeaker` is the only copy): takes effect at
    /// once when the session is held.
    func setIdleSilenceOnSpeaker(_ on: Bool) {
        guard let change = audio.setIdleSilenceOnSpeaker(on) else { return }
        apply(change)
    }

    /// A tone or a short spoken cue is about to sound. Outside a call the silence may use the Bluetooth route again until `endCue`,
    /// so the cue is heard on the headset. Returns the cue's id and whether the session changed for it (then the route moves, and a
    /// tone waits for it); nil while the call has the session (the call's route is used and nothing changes).
    func beginCue(_ what: String) -> (id: Int, moved: Bool)? {
        guard !callHasTheSession else { return nil }
        let (id, change) = audio.beginCue()
        log("cue \(id): \(what)\(change == nil ? "" : "; the silence may use the headset meanwhile")")
        if let change { apply(change) }
        return (id, change != nil)
    }

    /// The cue with this id is over; the silence goes back to the phone's speaker unless a later cue has taken its place.
    func endCue(_ id: Int, _ why: String) {
        guard audio.isSounding(id) else { return }
        log("cue \(id) over (\(why))")
        if let change = audio.endCue(id) { apply(change) }
    }

    /// Whatever cue is sounding is over (a press starts a message, or the call takes the session).
    func endAnyCue(_ why: String) {
        guard audio.cueSounding else { return }
        log("cue \(audio.cue) over (\(why))")
        if let change = audio.endAnyCue() { apply(change) }
    }

    /// The cue with this id is the one sounding now.
    func cueIsSounding(_ id: Int) -> Bool { audio.isSounding(id) }

    /// The app takes the button again: the session is made active again and the silent loop is made sure to play, so the
    /// phone shows this app as the one playing. A no-op when nothing is held.
    func reassert() {
        guard audio.held else { return }
        controller.reassert(mode: audio.mode, button: audio.button, loop: true)
        log("audio session asserted again for the headset button")
    }

    /// A tone, played through the current output, in order with the session changes. `routeWait`: the milliseconds it waited for
    /// the output to leave the phone (nil: it had nothing to wait for), for the log. `started` runs on the audio queue once
    /// `play()` has returned (the simulator has no audio hardware and only logs).
    func playTone(_ cue: Cue, routeWait: Int? = nil, started: (@Sendable () -> Void)? = nil) {
        controller.playTone(cue, routeWait: routeWait, inCall: callHasTheSession, started: started)
    }

    /// Something was said or heard.
    func touch() { lastActivity = Date() }

    /// Let go now (nothing is left to speak for) or because the quiet time ran out.
    func release(quiet: Bool = false) {
        guard audio.held else { return }
        guard let change = audio.release() else { return }
        watcher?.cancel(); watcher = nil
        apply(change) // hands the session back so the phone can sleep and other apps' audio is not held down
        log(quiet ? "keepalive released after quiet time" : "keepalive released")
        onChange()
        if quiet { onQuietRelease() }
    }

    /// A line starts or stops being read. `then` runs once the session is in its new state (at once when
    /// nothing changes), so a line never starts before other apps have been paused.
    func setReading(_ on: Bool, then: @escaping () -> Void = {}) {
        guard let change = audio.setReading(on) else { then(); return }
        apply(change, then: then)
    }

    /// A recording starts or ends. `onQueue` runs on the audio queue right after the session change, so the
    /// microphone starts in the same step (see `Recorder`); `then` gets its error back on the main actor.
    func setRecording(_ on: Bool, onQueue: (@Sendable () throws -> Void)? = nil, then: @escaping (Error?) -> Void = { _ in }) {
        guard let change = audio.setRecording(on) else {
            // no change of state: still run the step (a second hold while the state already says recording)
            controller.run(onQueue) { error in Task { @MainActor in then(error) } }
            return
        }
        apply(change, onQueue: onQueue, thenError: then)
    }

    /// The call framework has the session (the call way records): the app's own audio is let go (loop and tones stopped, the session
    /// deactivated) and nothing touches the session until `resumeAfterCall`. `done` runs on the main actor with the error, if any.
    private(set) var callHasTheSession = false
    func suspendForCall(done: @escaping () -> Void) {
        endAnyCue("the call takes the session")
        callHasTheSession = true
        log("audio session: let go for the call")
        controller.suspend { error in
            Task { @MainActor in
                if let error { self.log("audio session: letting go for the call failed: \(Recorder.describe(error))") }
                done()
            }
        }
    }

    /// The call is over: the app takes its session and its silent loop again, in the state it was in.
    func resumeAfterCall() {
        callHasTheSession = false
        controller.unsuspend()
        if let mode = audio.mode {
            controller.resume(mode: mode, button: audio.button, silenceOnSpeaker: audio.silenceOnSpeaker, loop: audio.held)
            log("audio session: taken back after the call")
        }
    }

    /// Something to run on the audio queue after everything already asked of it.
    func runOnAudioQueue(_ work: @escaping @Sendable () -> Void) { controller.run({ work() }) { _ in } }

    private func apply(_ change: AudioSessionState.Change, onQueue: (@Sendable () throws -> Void)? = nil,
                       then: (() -> Void)? = nil, thenError: ((Error?) -> Void)? = nil) {
        log(change.logText)
        controller.apply(change, loop: audio.held, onQueue: onQueue) { error in
            Task { @MainActor in then?(); thenError?(error) }
        }
    }

    private func resumeAfterInterruption() {
        guard let mode = audio.mode else { return }
        controller.resume(mode: mode, button: audio.button, silenceOnSpeaker: audio.silenceOnSpeaker, loop: audio.held)
        log("audio session resumed after an interruption")
        onInterruptionEnded()
    }

    private func watch() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                let quiet = self.quietSeconds()
                if self.isBusy() { self.touch() }
                else if quiet > 0, Date().timeIntervalSince(self.lastActivity) >= quiet { self.release(quiet: true); return }
            }
        }
    }
}

/// Applies the audio session's states to `AVAudioSession` and plays the silent loop. Everything runs on its own
/// queue, in order: audio calls can block (the simulator has no audio hardware and starting a player waits for
/// it), and the main thread must never wait on them.
final class AudioSessionController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "herdr-voice.audio")
    private var player: AVAudioPlayer?
    private var tonePlayer: AVAudioPlayer?
    var log: @Sendable (String) -> Void = { _ in }
    /// The call framework has the session: nothing here configures, activates or plays on it. Only touched on `queue`.
    private var suspended = false

    /// One second of silence as a WAV (8 kHz, mono, 16 bit).
    static let silence: Data = {
        let rate = 8000, bytes = rate * 2
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes); d.append(Data(count: bytes))
        return d
    }()

    /// The category options of each state: only keeping alive mixes with other apps, and not while the headset button is wanted.
    /// `silenceOnSpeaker` (`AudioSessionState.silenceOnSpeaker`, which is only ever true while keeping alive): the Bluetooth stereo
    /// route is left out, so the silent loop plays on the phone's own speaker.
    static func options(for mode: AudioMode, button: Bool = false, silenceOnSpeaker: Bool = false) -> AVAudioSession.CategoryOptions {
        var o: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if mode.mixesWithOthers && !button { o.insert(.mixWithOthers) }
        if silenceOnSpeaker { o.remove(.allowBluetoothA2DP) }
        return o
    }

    /// Sets the category only when it differs from what the session already has: with the microphone's engine running, a
    /// needless change of category would make the system reconfigure it.
    private func setCategory(_ session: AVAudioSession, _ options: AVAudioSession.CategoryOptions) throws {
        if session.category == .playAndRecord, session.mode == .default, session.categoryOptions == options { return }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
    }

    /// Lets go of the app's own audio for the call way: stops the loop and the tone, deactivates the session, then stays away from it.
    func suspend(done: @escaping @Sendable (Error?) -> Void) {
        queue.async {
            self.stopLoop(); self.tonePlayer?.stop(); self.tonePlayer = nil
            var failure: Error?
            do { try AVAudioSession.sharedInstance().setActive(false) } catch { failure = error }
            self.suspended = true
            done(failure)
        }
    }

    func unsuspend() { queue.async { self.suspended = false } }

    /// The call's own session category: hands-free input allowed, so the headset's microphone is the input. Set in the call
    /// framework's start handler, before the system activates the session (Apple's sample does the same).
    func configureForCall() {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            do { try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker]) }
            catch { self.log("audio session: setCategory for the call failed: \(Recorder.describe(error))") }
        }
    }

    func run(_ work: (@Sendable () throws -> Void)?, done: @escaping @Sendable (Error?) -> Void) {
        queue.async {
            do { try work?(); done(nil) } catch { done(error) }
        }
    }

    func apply(_ change: AudioSessionState.Change, loop: Bool, onQueue: (@Sendable () throws -> Void)?,
               done: @escaping @Sendable (Error?) -> Void) {
        queue.async {
            if self.suspended {   // the call has the session: only the step the caller asked for is run
                self.log("audio session: change left to the call (\(change.logText))")
                var failure: Error?
                do { try onQueue?() } catch { failure = error }
                done(failure)
                return
            }
            let session = AVAudioSession.sharedInstance()
            func configure(_ mode: AudioMode) {
                do { try self.setCategory(session, Self.options(for: mode, button: change.toButton, silenceOnSpeaker: change.toSpeaker)) }
                catch { self.log("audio session: setCategory failed: \(Recorder.describe(error))") }
            }
            func activate(_ on: Bool, notify: Bool = false) {
                do { try session.setActive(on, options: notify ? .notifyOthersOnDeactivation : []) }
                catch { self.log("audio session: setActive(\(on)) failed: \(error.localizedDescription)") }
            }
            switch (change.from, change.to) {
            case (_, nil):
                self.stopLoop()
                activate(false, notify: true)
            case (nil, let to?):
                configure(to); activate(true)
                if loop { self.startLoop() }
            case (_?, let to?) where change.fromPausesOthers && !change.toPausesOthers:
                // leaving a pausing state for keeping alive: let the other apps know, then mix again
                self.stopLoop()
                activate(false, notify: true)
                configure(to); activate(true)
                if loop { self.startLoop() }
            case (_, let to?):
                configure(to); activate(true)
                if loop, self.player?.isPlaying != true { self.startLoop() }
            }
            var failure: Error?
            do { try onQueue?() } catch { failure = error }
            done(failure)
        }
    }

    /// After an interruption (or a change of the microphone choice): take the session again in the state it was in, and the loop.
    func resume(mode: AudioMode, button: Bool, silenceOnSpeaker: Bool, loop: Bool) {
        queue.async {
            if self.suspended { return }
            let session = AVAudioSession.sharedInstance()
            do { try self.setCategory(session, Self.options(for: mode, button: button && mode == .keepingAlive, silenceOnSpeaker: silenceOnSpeaker)) }
            catch { self.log("audio session: setCategory failed: \(Recorder.describe(error))") }
            do { try session.setActive(true) } catch { self.log("audio session: setActive(true) failed: \(Recorder.describe(error))") }
            if loop { self.startLoop() }
        }
    }

    /// Takes the button back: the session active again and the silent loop playing, so the phone shows this app as the player.
    func reassert(mode: AudioMode?, button: Bool, loop: Bool) {
        queue.async {
            if self.suspended { return }
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(true)
            if loop, self.player?.isPlaying != true { self.startLoop() }
        }
    }

    /// Plays one of the app's tones through the current output (the session's state is not changed). On the audio queue,
    /// in order with everything else asked of the session. The log line says where the sound went when `play()` was called
    /// (kinds of port only) and how long the tone waited for the route before it was asked for.
    func playTone(_ cue: Cue, routeWait: Int?, inCall: Bool, started: (@Sendable () -> Void)? = nil) {
        queue.async {
            defer { started?() }   // told once play() has returned, whether or not it worked
            guard let p = try? AVAudioPlayer(data: Tones.wav(cue)) else { self.log("tone: could not make the \(cue.rawValue) tone"); return }
            p.volume = 1
            let output = AudioRouteText.outputs(AVAudioSession.sharedInstance())
            let ok = p.play()
            self.tonePlayer = p   // kept until the next tone: the player must not go away while it sounds
            let wait = routeWait.map { "waited \($0) ms for the route" } ?? (inCall ? "no wait (the call's route)" : "no wait for the route")
            self.log("tone: \(cue.rawValue) play() returned \(ok), \(Int(Tones.duration(cue) * 1000)) ms, \(output), \(wait)")
        }
    }

    private func startLoop() {
        player?.stop()
        guard let p = try? AVAudioPlayer(data: Self.silence) else { log("keepalive: could not make the silent loop"); return }
        p.numberOfLoops = -1
        let ok = p.play()
        player = p
        log("keepalive silent loop play() returned \(ok), isPlaying \(p.isPlaying)")
    }

    private func stopLoop() { player?.stop(); player = nil }
}

/// The audio route as text for the log: kinds of port only (built-in microphone, Bluetooth hands-free, speaker...), never
/// the name of a device, which can be a person's name.
enum AudioRouteText {
    static func describe(_ session: AVAudioSession) -> String {
        func kind(_ p: AVAudioSessionPortDescription) -> String {
            var s = p.portType.rawValue
            if #available(iOS 26.0, *), let ext = p.bluetoothMicrophoneExtension, ext.highQualityRecording.isEnabled { s += "+highQuality" }
            return s
        }
        let r = session.currentRoute
        let ins = r.inputs.map(kind).joined(separator: ","), outs = r.outputs.map(kind).joined(separator: ",")
        return "input [\(ins.isEmpty ? "none" : ins)] output [\(outs.isEmpty ? "none" : outs)]"
    }

    /// The kinds of port the sound goes to now (`AVAudioSession.Port` raw values).
    static func outputKinds(_ session: AVAudioSession) -> [String] { session.currentRoute.outputs.map { $0.portType.rawValue } }

    /// The output alone, as text for the log.
    static func outputs(_ session: AVAudioSession) -> String {
        let outs = outputKinds(session).joined(separator: ",")
        return "output [\(outs.isEmpty ? "none" : outs)]"
    }

    static func reason(_ r: AVAudioSession.RouteChangeReason) -> String {
        switch r {
        case .unknown: return "unknown"
        case .newDeviceAvailable: return "new device"
        case .oldDeviceUnavailable: return "device gone"
        case .categoryChange: return "category change"
        case .override: return "override"
        case .wakeFromSleep: return "wake from sleep"
        case .noSuitableRouteForCategory: return "no suitable route"
        case .routeConfigurationChange: return "route configuration"
        @unknown default: return "other"
        }
    }
}

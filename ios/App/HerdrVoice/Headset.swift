// The headset button: the phone's remote commands and now-playing information, and the spoken part of the sounds.
// What a command means (a double press starts, or skips the line being read; a triple press moves, or silences the line being read; one press does nothing but cancel a message waiting to be sent; a recording is sent by hanging up the call) is `HeadsetButtonRules` in Core; what the sounds are is `Tones` and `HeadsetCues` in Core. This file
// only connects them to the phone.
//
// What this relies on (Apple's documentation, MediaPlayer): an app receives the headset's play, pause, toggle,
// next-track and previous-track presses through `MPRemoteCommandCenter` only while the system takes it for the app that is playing, which
// needs an active audio session that does not mix with other apps and now-playing information set on
// `MPNowPlayingInfoCenter`. The commands are handled on the main queue here.
import AVFoundation
import Foundation
import HerdrVoiceCore
import MediaPlayer

@MainActor
final class HeadsetButton {
    /// Every command that arrives goes here; the handler returns at once and the work is done after it.
    var onCommand: (HeadsetCommand) -> Void = { _ in }
    var log: (String) -> Void = { _ in }
    private(set) var registered = false
    private var tokens: [(MPRemoteCommand, Any)] = []
    private var title = ""

    /// The app becomes the phone's player: remote commands registered and now-playing information naming the speaking thread.
    /// Calling it again takes the button back (the targets are removed and added again so the system sees the app act).
    func take(title: String) {
        let center = MPRemoteCommandCenter.shared()
        removeTargets()
        func add(_ command: MPRemoteCommand, _ kind: HeadsetCommand) {
            command.isEnabled = true
            let token = command.addTarget { [weak self] _ in
                // the system calls this on its own queue: the answer is given now, the work is done on the main actor
                Task { @MainActor in self?.onCommand(kind) }
                return .success
            }
            tokens.append((command, token))
        }
        add(center.playCommand, .play)
        add(center.pauseCommand, .pause)
        add(center.togglePlayPauseCommand, .toggle)
        add(center.nextTrackCommand, .nextTrack)
        add(center.previousTrackCommand, .previousTrack)   // the triple press: moves to the next starred thread (silences the reading while a line is read)
        center.stopCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        self.title = title
        setInfo()
        registered = true
        log("headset: remote commands registered, now playing \"\(title)\"")
    }

    /// The speaking thread's name changed.
    func rename(_ title: String) {
        guard registered, title != self.title else { return }
        self.title = title
        setInfo()
    }

    private func setInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Herdr Voice",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        let c = MPNowPlayingInfoCenter.default()
        c.nowPlayingInfo = info
        c.playbackState = .playing
    }

    /// Everything undone: no targets, nothing playing.
    func release() {
        guard registered else { return }
        removeTargets()
        let c = MPNowPlayingInfoCenter.default()
        c.nowPlayingInfo = nil
        c.playbackState = .stopped
        registered = false
        log("headset: remote commands removed, now playing cleared")
    }

    private func removeTargets() {
        for (command, token) in tokens { command.removeTarget(token) }
        tokens = []
    }
}

/// Says the thread's name at a press, and the short reason after a third tone. Not the app's line reader: that has queues and
/// marks lines as heard. This one only speaks one short sentence, in the app's one voice (`SpeechVoice`), which is loaded
/// at launch so the name can start at once.
@MainActor
final class CueVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    var log: (String) -> Void = { _ in }
    private var done: (() -> Void)?
    private var token = 0
    private var current: AVSpeechUtterance?

    override init() { super.init(); synth.delegate = self }

    /// Words are being said now.
    var isSpeaking: Bool { synth.isSpeaking }

    /// Says the words; `finished` runs once when they are over (or could not be said), never twice.
    func say(_ words: String, finished: @escaping () -> Void = {}) {
        let u = SpeechVoice.utterance(words, language: .english)
        log("headset: says \"\(words)\" (voice quality \(u.voice.map { String($0.quality.rawValue) } ?? "none"))")
        token += 1
        let mine = token
        done = finished
        if SpeechStub.on {   // the simulator's voice never finishes; a stand-in takes about as long as speaking would
            if SpeechStub.cueWordsNeverEnd { log("headset: (debug) these words will never say that they are over"); return }
            let seconds = max(0.4, Double(words.split(separator: " ").count) * SpeechStub.wordSeconds)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                if mine == self.token { self.finish() }
            }
            return
        }
        synth.stopSpeaking(at: .immediate)
        current = u
        synth.speak(u)
    }

    func stop() {
        token += 1
        done = nil
        current = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }

    private func finish() { let d = done; done = nil; d?() }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in if u === self.current { self.finish() } } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in if u === self.current { self.finish() } } }
}

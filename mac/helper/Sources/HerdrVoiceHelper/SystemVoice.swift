// The Mac's own text-to-speech, one voice for every line: the best American English voice installed.
import AVFoundation
import HerdrVoiceHelperKit

@MainActor
final class SystemVoice: NSObject, VoiceOutput, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?
    private(set) var isBusy = false
    private(set) var isPaused = false
    private var synth = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var text = ""
    /// How much of the line (UTF-16 units) has been heard: up to the end of the word that is starting.
    private var heardChars = 0

    static let voice: AVSpeechSynthesisVoice? = {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
        return english.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    override init() { super.init(); synth.delegate = self }

    var progress: VoiceProgress? {
        guard isBusy else { return nil }
        let ns = text as NSString
        return VoiceProgress(text: text, heardText: ns.substring(to: min(heardChars, ns.length)))
    }

    func speak(_ line: String) {
        _ = halt()   // the client never speaks over a line; if it ever did, the old one ends without a second onFinish
        text = line; heardChars = 0; isBusy = true; isPaused = false
        let u = AVSpeechUtterance(string: line)
        u.voice = Self.voice
        utterance = u
        synth.speak(u)
    }

    func pause() {
        guard isBusy, !isPaused, synth.isSpeaking else { return }
        synth.pauseSpeaking(at: .immediate)
        isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        synth.continueSpeaking()
    }

    /// Stops for good. A paused synthesiser is not always cleared by `stopSpeaking` alone (the phone found the paused line
    /// coming back), so it is replaced by a new one.
    func stop() { if halt() { onFinish?() } }

    private func halt() -> Bool {
        let was = isBusy
        isBusy = false; isPaused = false
        let old = synth
        old.delegate = nil
        if old.isPaused { old.continueSpeaking() }
        if old.isSpeaking || old.isPaused { old.stopSpeaking(at: .immediate) }
        synth = AVSpeechSynthesizer()
        synth.delegate = self
        utterance = nil
        return was
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            guard u === self.utterance else { return }
            self.isBusy = false; self.isPaused = false; self.utterance = nil
            self.onFinish?()
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance u: AVSpeechUtterance) {
        Task { @MainActor in if u === self.utterance { self.heardChars = range.location + range.length } }
    }
}

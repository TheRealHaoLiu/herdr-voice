// The Mac's own voice, one line at a time: the system voice chosen in System Settings, Accessibility, Read & Speak (it may
// be a Siri voice). `AVSpeechSynthesisVoice.speechVoices()` does not list that voice, but `NSSpeechSynthesizer(voice: nil)`
// speaks in it and reports each word and the end. A new synthesizer is made for every line, so a voice changed in System
// Settings is used from the next line on. When one cannot be made or does not start, that line is read by
// `AVSpeechSynthesizer` in the best American English voice installed, so the helper is never mute.
// The system voice sometimes reports its end as finished while words are left. `LineReading` notices that, and the rest of
// the line, from the last word reported, is read by a new synthesizer; the client hears one line, ended once.
// NSSpeechSynthesizer is deprecated; its warnings are accepted (it is the one interface that speaks in the chosen voice).
// The speaker chosen in the settings window (Audio) gets the line through the Speech Manager's "output to audio device"
// property, set before the line starts; the word reports and the end report are unchanged by it. The fallback voice has no
// device choice and reads on the system default output.
import AppKit
import AVFoundation
import HerdrVoiceHelperKit

@MainActor
final class SystemVoice: NSObject, VoiceOutput, NSSpeechSynthesizerDelegate, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?
    /// One line per event for the app's event log: the engine, counts and timings, never the text.
    var log: (String) -> Void = { _ in }
    private(set) var isBusy = false
    private(set) var isPaused = false
    // for the log: when the line started, and how many word reports came (kept in memory, logged with each event)
    private var startedAt = Date()
    private var wordReports = 0
    /// The line being read in the system voice; nil when none is, or when the fallback reads it.
    private var system: NSSpeechSynthesizer?
    private var synth = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var text = ""
    /// Follows the line across readings (system voice only); positions are in the full line.
    private var reading = LineReading(line: "")
    /// How much of the line (UTF-16 units) has been heard: up to the end of the word that is starting.
    private(set) var heardChars = 0
    /// The full line's length in UTF-16 units.
    var lineLength: Int { (text as NSString).length }
    /// Readings added to the first one for the line being read, or for the last one read.
    private(set) var continuations = 0
    /// For the probe: called on the main thread after each system-voice word report, with the count so far.
    var onWordReport: ((Int) -> Void)?

    /// The fallback's voice.
    static let voice: AVSpeechSynthesisVoice? = {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
        return english.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    private let store: SettingsStore
    private let devices: CoreAudioDevices
    /// The Speech Manager's `soOutputToAudioDevice` ('opad'), the value an `AudioDeviceID` as a number. NSSpeechSynthesizer's
    /// own property keys are the Speech Manager's four-letter codes too (`outputToFileURL` is 'opaf'), and this one is passed
    /// through to it: tried on the build Mac, the line played on the chosen device only, with every word report and the end.
    static let outputDevice = NSSpeechSynthesizer.SpeechPropertyKey(rawValue: "opad")

    init(store: SettingsStore, devices: CoreAudioDevices) {
        self.store = store; self.devices = devices
        super.init()
        synth.delegate = self
    }

    var progress: VoiceProgress? {
        guard isBusy else { return nil }
        let ns = text as NSString
        return VoiceProgress(text: text, heardText: ns.substring(to: min(heardChars, ns.length)))
    }

    func speak(_ line: String) {
        if isBusy { log("voice: speak over a line still busy (\(where_()))") }
        _ = halt()   // the client never speaks over a line; if it ever did, the old one ends without a second onFinish
        text = line; heardChars = 0; isBusy = true; isPaused = false
        reading = LineReading(line: line); continuations = 0
        startedAt = Date(); wordReports = 0
        let size = EventLog.size(line)
        let use = AudioDeviceSetting.use(.speaker, store, devices)
        if let s = NSSpeechSynthesizer(voice: nil) {
            s.delegate = self
            let on = route(s, use)
            if s.startSpeaking(line) { system = s; log("voice: speak (system), \(size)\(on)"); return }
            s.delegate = nil
            log("voice: the system voice did not start (startSpeaking false)")
        } else {
            log("voice: the system voice could not be made")
        }
        log("voice: speak (fallback), \(size)"
            + (use == .systemDefault ? "" : ", on the system default output (the fallback voice has no device choice)"))
        let u = AVSpeechUtterance(string: line)
        u.voice = Self.voice
        utterance = u
        synth.speak(u)
    }

    /// Sends the line to the chosen speaker when it is connected. What is added to the log's speak line: nothing when no
    /// speaker is chosen, else where the line goes. A device that cannot be set gets a line of its own.
    private func route(_ s: NSSpeechSynthesizer, _ use: AudioDeviceUse) -> String {
        guard case .device(let d) = use else { return use.words.map { ", on \($0)" } ?? "" }
        guard let id = devices.id(uid: d.uid, for: .speaker) else {
            return ", on the system default (\(d.name) is chosen but not connected)"
        }
        do {
            try s.setObject(NSNumber(value: id), forProperty: Self.outputDevice)
            return ", on \(d.name) (chosen)"
        } catch {
            log("voice: could not read on \(d.name) (chosen): \(error.localizedDescription); reading on the system default")
            return ", on the system default"
        }
    }

    func pause() {
        guard isBusy, !isPaused else { return }
        log("voice: pause (\(where_()))")
        if let s = system {
            s.pauseSpeaking(at: .immediateBoundary)
        } else {
            guard synth.isSpeaking else { log("voice: pause skipped, the fallback was not speaking"); return }
            synth.pauseSpeaking(at: .immediate)
        }
        isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        log("voice: resume (\(where_()))")
        isPaused = false
        if let s = system { s.continueSpeaking() } else { synth.continueSpeaking() }
    }

    /// Stops for good.
    func stop() {
        if isBusy { log("voice: stop (\(where_()))") }
        if halt() { onFinish?() }
    }

    /// Where the line is, for the log: time since it started, word reports so far, how far they reached, and whether the
    /// synthesizer says it is speaking.
    private func where_() -> String {
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        let speaking = system?.isSpeaking ?? synth.isSpeaking
        return "\(system != nil ? "system" : "fallback"), \(ms) ms, \(wordReports) word reports, "
            + "heard to char \(heardChars) of \((text as NSString).length), isSpeaking \(speaking)"
    }

    private func halt() -> Bool {
        let was = isBusy
        isBusy = false; isPaused = false
        if let s = system {
            s.delegate = nil   // no end is reported for a line that was stopped; stop() reports it once
            s.stopSpeaking()
            system = nil
        }
        // A paused AVSpeechSynthesizer is not always cleared by `stopSpeaking` alone (the phone found the paused line
        // coming back), so it is replaced by a new one.
        if utterance != nil {
            let old = synth
            old.delegate = nil
            if old.isPaused { old.continueSpeaking() }
            if old.isSpeaking || old.isPaused { old.stopSpeaking(at: .immediate) }
            synth = AVSpeechSynthesizer()
            synth.delegate = self
            utterance = nil
        }
        return was
    }

    // MARK: the system voice's reports (on the main thread)

    nonisolated func speechSynthesizer(_ sender: NSSpeechSynthesizer, willSpeakWord range: NSRange, of string: String) {
        let id = ObjectIdentifier(sender)
        Task { @MainActor in
            if self.system.map(ObjectIdentifier.init) == id {
                self.reading.word(NSRange(location: range.location, length: range.length))
                self.heardChars = self.reading.heard; self.wordReports += 1
                self.onWordReport?(self.wordReports)
            }
        }
    }

    nonisolated func speechSynthesizer(_ sender: NSSpeechSynthesizer, didFinishSpeaking finishedSpeaking: Bool) {
        let id = ObjectIdentifier(sender)
        Task { @MainActor in
            guard self.system.map(ObjectIdentifier.init) == id else { return }
            self.systemEnded(finishedSpeaking)
        }
    }

    /// The system voice reported an end. The flag is logged only: a line with words left after the heard position is read
    /// on whatever the flag says; otherwise the client is told the line ended.
    private func systemEnded(_ finishedSpeaking: Bool) {
        let here = where_()
        let next = reading.ended()
        guard case .read(let rest) = next else {
            finishSystemLine(finishedSpeaking, here)
            return
        }
        system = nil
        continuations = reading.continuations
        log("voice: ended early (\(here), finished normally \(finishedSpeaking)); reading the rest, "
            + "\((rest as NSString).length) chars (continuation \(continuations))")
        guard let s = NSSpeechSynthesizer(voice: nil) else {
            log("voice: the system voice could not be made for the rest; the line ends here")
            finishSystemLine(finishedSpeaking, here)
            return
        }
        s.delegate = self
        _ = route(s, AudioDeviceSetting.use(.speaker, store, devices))
        guard s.startSpeaking(rest) else {
            s.delegate = nil
            log("voice: the system voice did not start the rest (startSpeaking false); the line ends here")
            finishSystemLine(finishedSpeaking, here)
            return
        }
        system = s
        if isPaused { s.pauseSpeaking(at: .immediateBoundary) }
    }

    private func finishSystemLine(_ finishedSpeaking: Bool, _ here: String) {
        let more = continuations > 0 ? ", \(continuations) continuation\(continuations == 1 ? "" : "s")" : ""
        log("voice: finish (\(here)\(more), finished normally \(finishedSpeaking))")
        system = nil
        isBusy = false; isPaused = false
        onFinish?()
    }

    /// For the probe only: imitates the fault. The current synthesizer is stopped and its end is fed to the same path a real
    /// end report takes, as finished normally. Returns false when the system voice is not reading.
    @discardableResult
    func imitateEarlyEnd() -> Bool {
        guard let s = system else { return false }
        s.delegate = nil   // the stop's own end report must not arrive as a second end
        s.stopSpeaking()
        systemEnded(true)
        return true
    }

    // MARK: the fallback's reports

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            guard u === self.utterance else { return }
            self.log("voice: finish (\(self.where_()), finished normally true)")
            self.isBusy = false; self.isPaused = false; self.utterance = nil
            self.onFinish?()
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance u: AVSpeechUtterance) {
        Task { @MainActor in
            if u === self.utterance { self.heardChars = range.location + range.length; self.wordReports += 1 }
        }
    }
}

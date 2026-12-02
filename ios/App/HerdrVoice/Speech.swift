// Speech on this phone. Speech-to-text is a Parakeet model through FluidAudio. Text-to-speech is the
// phone's built-in voice. Everything here runs on the device.
//
// In the iOS simulator the models and the microphone are replaced by a stub (see `SpeechStub`): the
// real code below still compiles and is what a device runs.
import AVFoundation
import FluidAudio
import Foundation
import HerdrVoiceCore

struct SpeechError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// What runs where. In the simulator there is no usable microphone and the models are large, so the
/// recorder returns a fixed clip and the transcriber returns a canned sentence.
enum SpeechStub {
    static var on: Bool {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["HV_REAL_SPEECH"] != "1"
        #else
        return false
        #endif
    }
    /// What the stub "hears".
    static var words = "Skip the slow tests for now."
    /// Debug steps only: the stand-in for the short spoken cues (`CueVoice`) never says that its words are over, as a voice that
    /// hangs would (the cue's safety must end it).
    static var cueWordsNeverEnd = false
    /// Whether the stub recorder returns silence instead of a speech-level tone (debug steps only).
    static var silent = false
    /// Debug steps only: how many seconds of speech-level sound the stub recorder makes after its quiet start, then silence
    /// (nil = speech for as long as it runs). Lets the simulator show a long silence.
    static var speechSeconds: Double?
    /// The stub recorder's sound: a quiet start of 0.4 s (the room), then a tone at speech level for `speechSeconds`.
    static func sample(_ i: Int) -> Float {
        if silent { return 0 }
        let t = Double(i) / Recorder.rate
        if t < 0.4 { return 0 }
        if let n = speechSeconds, t >= 0.4 + n { return noiseAfterSpeech ? 0.03 * sinf(Float(i) * 2 * .pi * 1130 / Float(Recorder.rate)) : 0 }
        return 0.1 * sinf(Float(i) * 2 * .pi * 200 / Float(Recorder.rate))
    }
    /// Debug steps only: after its speech the stub recorder makes steady room noise (loud enough to be transcribed, not near
    /// silent) instead of silence, and this is what the stub's check hears in it ("" = nothing, "thank you" = a phantom phrase).
    static var noiseAfterSpeech = false
    static var noiseHears = ""
    /// Debug steps only: the stub's check takes this long (seconds), or fails with this text; nil = it answers.
    static var checkSeconds = 0.05
    static var checkFails: String?
    /// What the stub's check hears in a stretch: words when the stretch holds a speech-level tone, `noiseHears` when it holds noise.
    static func checkText(_ samples: [Float]) -> String {
        var sum: Float = 0
        for x in samples { sum += x * x }
        let rms = (sum / Float(max(1, samples.count))).squareRoot()
        return rms > 0.04 ? words : noiseHears
    }
    /// How long the stub voice takes per word (the simulator's real voice never finishes).
    static var wordSeconds = 0.18
    /// Debug steps only: the recorder's start raises an Objective-C exception, as the audio engine did on the phone.
    static var raiseInStart = false
    /// Debug steps only: the microphone's engine refuses to open, with this text as the system's error; nil = it opens.
    static var openFails: String?
    /// Debug steps only: the phone is taken to have no Chinese voice, to show what the app does then (it logs it and leaves the voice unset).
    static var noChineseVoice = false
}

actor LocalSpeech {
    static let shared = LocalSpeech()
    private var asr: AsrManager?

    /// The speech-to-text model: Parakeet TDT 0.6B v2, which is English only. FluidAudio's
    /// default is `.v3`, the multilingual one, which the first build used; `.v2` is in the pinned 0.18.3.
    static let hearingVersion = AsrModelVersion.v2

    /// Whether the model is already on the phone. When it is not, loading it downloads it.
    static var hearingModelIsOnThePhone: Bool {
        if SpeechStub.on { return true }
        return AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: hearingVersion), version: hearingVersion)
    }

    /// Loads the speech-to-text model; the first time downloads it. A stub in the simulator.
    func prepareHearing() async throws {
        if SpeechStub.on { return }
        guard asr == nil else { return }
        let models = try await AsrModels.downloadAndLoad(version: Self.hearingVersion)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        asr = manager
    }

    /// A finished message is waiting for the model (or being transcribed): checks of the long silence do not start meanwhile.
    private var finalsWaiting = 0

    /// A check of the long silence: the words in a stretch of a recording that is still going. It never starts while a
    /// finished message is waiting for the model; a check that has already begun is the only thing a finished message waits for
    /// (the model's own queue is first come, first served), which is one stretch of five seconds. Never used for the live words or
    /// for what is sent. A stub in the simulator.
    func checkWords(_ samples: [Float]) async throws -> String {
        if SpeechStub.on {
            try await Task.sleep(nanoseconds: UInt64(SpeechStub.checkSeconds * 1e9))
            if let why = SpeechStub.checkFails { throw SpeechError(message: why) }
            return SpeechStub.checkText(samples)
        }
        guard finalsWaiting == 0 else { throw SpeechError(message: "A message is being transcribed.") }
        guard let asr else { throw SpeechError(message: "The speech model is not loaded yet.") }
        var audio = samples
        if audio.count < 16000 { audio += [Float](repeating: 0, count: 16000 - audio.count) }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 16 kHz mono samples in, words out.
    func transcribe(_ samples: [Float]) async throws -> String {
        if SpeechStub.on { return SpeechStub.words }
        guard let asr else { throw SpeechError(message: "The speech model is not loaded yet.") }
        var audio = samples
        if audio.count < 16000 { audio += [Float](repeating: 0, count: 16000 - audio.count) } // the model wants a second at least
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same, for a finished message: checks of the long silence wait while it runs.
    /// The live words while talking use `transcribe` and never this.
    func transcribeMessage(_ samples: [Float]) async throws -> String {
        if SpeechStub.on { return SpeechStub.words }
        finalsWaiting += 1; defer { finalsWaiting -= 1 }
        guard let asr else { throw SpeechError(message: "The speech model is not loaded yet.") }
        var audio = samples
        if audio.count < 16000 { audio += [Float](repeating: 0, count: 16000 - audio.count) }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The microphone, as 16 kHz mono samples that can be read while the recording is still going.
///
/// The microphone is open only between `start()` and `stop()`: the engine is stopped as soon as a message ends.
/// What can be done ahead of the touch is done ahead of it (`prepare()`): the engine's resources are made while the app
/// only keeps alive, so the touch itself only has to start the hardware. `start()` and `prepare()` run on the audio queue
/// (see `AudioSessionController`); the main thread never waits for the engine.
///
/// The tap on the microphone must not be installed with a format read from an engine made
/// earlier. Apple's documentation says an engine that sees the hardware's rate or channels change stops and keeps its
/// nodes "connected with previously set formats", so after the session or the route changed the format no longer matched
/// the hardware and `installTap` raised an Objective-C exception, which Swift cannot catch. Now: the tap takes the
/// node's own format (`nil`) and the converter is made from the first buffer's real format; the engine is made again
/// when the system says its configuration changed and once more if a start fails; every call into the engine runs
/// inside `ExceptionGuard`; and a stop that was asked for earlier cannot switch off a recording that started after it
/// (`MicTurn`).
final class Recorder: @unchecked Sendable {
    static let rate = 16000.0
    static let longest = Int(rate) * 305 // a recording stops counting at five minutes (the longest a headset recording may last, with a margin)
    /// The buffer the tap asks for. The first version asked for 4096 frames, which at 48 kHz is 85 ms that
    /// pass before the first audio can arrive; this is a quarter of that.
    static let tapFrames: AVAudioFrameCount = 1024
    private var engine = AVAudioEngine()
    /// The engine was made before something the system says changed its configuration: a new one is made before it is used.
    private var engineStale = false
    private var configObserver: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private var converterFormat: AVAudioFormat?
    private let lock = NSLock()
    private var turn = MicTurn()
    private var samples: [Float] = []
    private var capturing = false
    private var stubStart: Date?
    /// the engine is running with its sound thrown away (or kept, while a recording runs). Guarded by `lock`.
    private var micOpen = false
    /// The simulator's stand-in for a running engine.
    private var stubOpen = false
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Recorder.rate, channels: 1, interleaved: false)!

    /// When the person's finger touched the button (`ProcessInfo.systemUptime`), for the log.
    var touchedAt: TimeInterval = 0
    private var startedAt: TimeInterval = 0
    private var firstAudioLogged = false
    var log: @Sendable (String) -> Void = { _ in }
    /// Called once, on whatever thread delivers it, when the first audio of a recording has been kept.
    var onFirstAudio: (@Sendable () -> Void)?
    /// The queue the engine is touched on; set by the app (a configuration change is handled there).
    var audioQueue: AudioSessionController?
    /// Called when a recording that was running could not be kept going (the engine could not be rebuilt).
    var onLost: (@Sendable (String) -> Void)?

    /// An error as the system gave it: domain, code and text.
    static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code): \(e.localizedDescription)"
    }

    var soFar: [Float] {
        if let s = stubStart {
            let n = Int(Date().timeIntervalSince(s) * Recorder.rate)
            return (0..<n).map(SpeechStub.sample)   // speech-level energy after a quiet start
        }
        lock.lock(); defer { lock.unlock() }; return samples
    }

    /// The last `count` samples kept, and how many have been kept in all (a check of the long silence looks at the last five seconds).
    func tail(_ count: Int) -> (samples: [Float], total: Int) {
        if let s = stubStart {
            let total = Int(Date().timeIntervalSince(s) * Recorder.rate)
            return ((max(0, total - count)..<max(0, total)).map(SpeechStub.sample), total)
        }
        lock.lock(); defer { lock.unlock() }
        return (Array(samples.suffix(count)), samples.count)
    }

    /// Makes a new engine when the old one is stale, and listens for its configuration changes. Only on the audio queue.
    private func freshEngineIfStale() {
        lock.lock(); let stale = engineStale; engineStale = false; lock.unlock()
        if stale {
            if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
            engine = AVAudioEngine()
            log("talk: the audio engine was made again")
        }
        if configObserver == nil { observe(engine) }
    }

    private func observe(_ e: AVAudioEngine) {
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.engineStale = true; let live = self.capturing || self.micOpen; self.lock.unlock()
            self.log("talk: the system says the audio engine's configuration changed\(live ? "; the running engine is moved to a new one" : "")")
            // never tear the engine down inside this callback (Apple: it can deadlock): the audio queue does it
            if live, let q = self.audioQueue { q.run({ self.moveRecordingToNewEngine() }) { _ in } }
        }
    }

    /// A recording was running when the engine's configuration changed: the tap goes to a new engine and it goes on.
    private func moveRecordingToNewEngine() {
        do {
            try ExceptionGuard.run {
                let old = engine
                old.inputNode.removeTap(onBus: 0); old.stop()
            }
            freshEngineIfStale()
            try installAndStart()
            log("talk: the engine goes on as a new one")
        } catch {
            lock.lock(); let was = capturing; capturing = false; micOpen = false; lock.unlock()
            log("talk: the engine could not go on after the configuration change: \(Self.describe(error))")
            if was { onLost?("The microphone was taken away.") }
        }
    }

    /// Makes what can be made before the touch: the engine's resources. Opens nothing: the microphone starts only in
    /// `start()`. Safe to call again.
    func prepare() {
        if SpeechStub.on { return }
        guard AVAudioApplication.shared.recordPermission == .granted else { return }
        lock.lock(); let open = micOpen; lock.unlock()
        if open { return }   // the engine is running: it is not replaced
        do {
            try ExceptionGuard.run {
                freshEngineIfStale()
                engine.prepare()
            }
        } catch { log("talk: the engine could not be made ready ahead of the touch: \(error.localizedDescription)"); lock.lock(); engineStale = true; lock.unlock() }
    }

    /// Reads the hardware's format now (the session is active), installs the tap with the node's own format and starts the engine.
    private func installAndStart() throws {
        try ExceptionGuard.run {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError(message: "The microphone is not available.") }
            lock.lock(); converter = nil; converterFormat = nil; lock.unlock()
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: Recorder.tapFrames, format: nil) { [weak self] buffer, _ in self?.add(buffer) }
            engine.prepare()
            try engine.start()
        }
        lock.lock(); micOpen = true; lock.unlock()
    }

    /// Opens the microphone and throws its sound away until `start()` keeps it. Called on the audio queue. Two tries, as
    /// `start()` makes; every refusal is logged with the system's own error and thrown.
    func open() throws {
        if SpeechStub.on {
            if let why = SpeechStub.openFails {
                log("talk: the microphone's engine refused to open: \(why)")
                throw Self.plainStartError
            }
            lock.lock(); stubOpen = true; lock.unlock()
            log("talk: the microphone is open, its sound is thrown away (stubbed: no microphone in the simulator)")
            return
        }
        lock.lock(); capturing = false; lock.unlock()
        var lastError: Error?
        for attempt in 1...2 {
            do {
                if attempt == 2 { lock.lock(); engineStale = true; lock.unlock() }
                freshEngineIfStale()
                try installAndStart()
                log("talk: the microphone is open, its sound is thrown away (try \(attempt))")
                return
            } catch {
                lastError = error
                log("talk: the microphone's engine refused to open (try \(attempt)): \(Self.describe(error))")
                try? ExceptionGuard.run { engine.inputNode.removeTap(onBus: 0); engine.stop() }
            }
        }
        lock.lock(); micOpen = false; engineStale = true; lock.unlock()
        if let e = lastError as? SpeechError { throw e }
        throw Self.plainStartError
    }

    /// Closes the microphone (the engine stops), whatever was holding it open. Called on the audio queue.
    func close(_ why: String) {
        if SpeechStub.on {
            lock.lock(); let was = stubOpen; stubOpen = false; lock.unlock()
            if was { log("talk: the microphone is closed (\(why)) (stubbed)") }
            return
        }
        lock.lock(); let was = micOpen; capturing = false; lock.unlock()
        guard was else { return }
        do { try ExceptionGuard.run { engine.inputNode.removeTap(onBus: 0); engine.stop() } }
        catch { log("talk: the engine raised while closing: \(Self.describe(error))"); lock.lock(); engineStale = true; lock.unlock() }
        lock.lock(); micOpen = false; lock.unlock()
        log("talk: the microphone is closed (\(why))")
    }

    /// Starts the microphone. Called on the audio queue, right after the session was put in its recording state.
    func start() throws {
        let begun = ProcessInfo.processInfo.systemUptime
        startedAt = begun
        firstAudioLogged = false
        lock.lock(); _ = turn.begin(); lock.unlock()
        if SpeechStub.on {
            if SpeechStub.raiseInStart {
                // the same guard the real engine calls run in, with the kind of exception the engine raises
                do { try ExceptionGuard.run { NSException(name: NSExceptionName("com.apple.coreaudio.avfaudio"), reason: "required condition is false: format.sampleRate == hwFormat.sampleRate (forced for a test)", userInfo: nil).raise() } }
                catch { log("talk: the audio engine raised an exception and the app went on: \(error.localizedDescription)"); throw Self.plainStartError }
            }
            stubStart = Date()
            if stubOpen { log("talk: sound is kept now from the running microphone (stubbed)") }
            let ms = Int((ProcessInfo.processInfo.systemUptime - touchedAt) * 1000)
            log("talk: first audio kept \(ms) ms after the touch (stubbed recorder: no microphone in the simulator)")
            firstAudioLogged = true
            onFirstAudio?()
            return
        }
        lock.lock(); let running = micOpen && engine.isRunning; samples = []; capturing = true; lock.unlock()
        if running {
            log("talk: sound is kept now from the running microphone")
            return
        }
        // two tries: the engine made ahead of the touch, then, if that raised or failed, a new one
        var lastError: Error?
        for attempt in 1...2 {
            do {
                if attempt == 2 { lock.lock(); engineStale = true; lock.unlock() }
                freshEngineIfStale()
                try installAndStart()
                let ms = Int((ProcessInfo.processInfo.systemUptime - begun) * 1000)
                log("talk: engine started \(ms) ms after the session was ready, \(Int((begun - touchedAt) * 1000)) ms after the touch (try \(attempt))")
                return
            } catch {
                lastError = error
                log("talk: the microphone did not start (try \(attempt)): \(Self.describe(error))")
                try? ExceptionGuard.run { engine.inputNode.removeTap(onBus: 0); engine.stop() }
            }
        }
        lock.lock(); capturing = false; micOpen = false; engineStale = true; lock.unlock()
        if let e = lastError as? SpeechError { throw e }
        throw Self.plainStartError
    }

    static let plainStartError = SpeechError(message: "The microphone could not be started. Try again in a moment.")

    /// Ends the recording and returns what was heard. The microphone is switched off on the audio queue at once.
    func stop(then queue: AudioSessionController? = nil) -> [Float] {
        if stubStart != nil {
            let s = soFar; stubStart = nil
            if stubOpen { lock.lock(); stubOpen = false; lock.unlock(); log("talk: microphone closed (stubbed)") }
            return s
        }
        lock.lock(); capturing = false; let heard = samples; let ticket = turn.current; lock.unlock()
        let off: @Sendable () -> Void = { [self] in
            lock.lock(); let mine = turn.mayTearDown(turn: ticket); lock.unlock()
            guard mine else { log("talk: a stop was skipped because a newer recording had already started"); return }
            do { try ExceptionGuard.run { engine.inputNode.removeTap(onBus: 0); engine.stop() } }
            catch { log("talk: the engine raised while stopping: \(Self.describe(error))"); lock.lock(); engineStale = true; lock.unlock() }
            lock.lock(); micOpen = false; lock.unlock()
            prepare() // ready for the next touch, with the microphone closed
            log("talk: microphone closed")
        }
        if let queue { queue.run({ off() }) { _ in } } else { off() }
        return heard
    }

    private func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        // not recording: the sound is thrown away here, before anything is converted, kept or looked at
        guard capturing else { lock.unlock(); return }
        if converter == nil || converterFormat != buffer.format {
            converterFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        let converter = self.converter
        lock.unlock()
        guard let converter else { return }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * Recorder.rate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return }
        var given = false
        var problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return buffer
        }
        guard problem == nil, out.frameLength > 0, let channel = out.floatChannelData else { return }
        let chunk = UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength))
        lock.lock()
        if capturing && samples.count < Recorder.longest { samples.append(contentsOf: chunk) }
        let first = !firstAudioLogged
        firstAudioLogged = true
        lock.unlock()
        if first {
            let now = ProcessInfo.processInfo.systemUptime
            log("talk: first audio kept \(Int((now - touchedAt) * 1000)) ms after the touch (\(Int((now - startedAt) * 1000)) ms after the engine started)")
            onFirstAudio?()
        }
    }
}

/// How far the voice got through the line it was reading.
struct SpeakProgress: Equatable {
    /// The text being read.
    var text: String
    /// What the person heard, for the interruption note: up to the last word the voice began.
    var heardText: String
}

/// One stretch of a line as the speaker reads it: its words, its language, where it starts in the whole line
/// (UTF-16 units, as the system voice counts).
struct SpeakPart {
    var text: String
    var language: SpeechLanguage
    var offset: Int

    /// The stretches of a line, each knowing where it starts. They put end to end are the line.
    static func parts(of line: String) -> [SpeakPart] {
        var offset = 0
        return LanguageSplit.stretches(line).map { s in
            defer { offset += (s.text as NSString).length }
            return SpeakPart(text: s.text, language: s.language, offset: offset)
        }
    }
}

/// The voice every line the app speaks is in. Each utterance is made by `utterance`, so a reply, a session's name at a
/// press, a short confirmation and a sample in Settings all take their voice from the same place: English is left to the phone's
/// own Read & Speak settings, Chinese is read with the chosen (else best installed) Chinese voice. Not tied to the main thread, so the voice can be loaded off it.
enum SpeechVoice {
    /// The voice to read Chinese with: the chosen one while it is installed, else the best Mandarin voice installed (else
    /// the best Chinese voice of any kind). Nil when the phone has no Chinese voice.
    static func chineseVoice(chosen: String?) -> AVSpeechSynthesisVoice? {
        guard let v = ChineseVoices.resolve(chosen: chosen, in: Speaker.installedVoices()) else { return nil }
        return AVSpeechSynthesisVoice(identifier: v.id)
    }

    /// An utterance of `text` in the voice for its language. English is left to iOS: no voice, no rate, pitch or volume of
    /// ours, and the person's own Read & Speak settings asked for. Chinese has the chosen Chinese voice set directly
    /// (`chineseId` nil = the best installed) and does not ask for the assistive settings.
    static func utterance(_ text: String, language: SpeechLanguage, chineseId: String? = nil) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        if language == .chinese {
            u.voice = chineseVoice(chosen: chineseId)
        } else {
            u.voice = nil
            u.prefersAssistiveTechnologySettings = true
        }
        return u
    }

    private static var warmer: AVSpeechSynthesizer?
    private static var warming = false

    /// Loads the English voice before a line needs it, off the main thread: at launch, and again when the system may have
    /// unloaded it (`VoiceWarmUp` in the model decides when). A short line is rendered into memory at zero volume by a
    /// synthesiser of its own: nothing is played, no audio session is used, and no line the app reads waits for it or
    /// counts it as speech. Called on the main thread; a warm-up that is still running is not started twice.
    static func warmUp(log: @escaping (String) -> Void) {
        guard !SpeechStub.on, !warming else { return }
        warming = true
        // a render that never reports its end does not block the next warm-up for ever
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { warming = false }
        DispatchQueue.global(qos: .utility).async {
            let began = Date()
            let u = utterance("Ready.", language: .english)
            u.volume = 0
            let name = u.voice.map { "\($0.name) (quality \($0.quality.rawValue))" } ?? "none"
            let synth = AVSpeechSynthesizer()
            DispatchQueue.main.async { warmer = synth }
            synth.write(u) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength == 0 else { return }
                let ms = Int(Date().timeIntervalSince(began) * 1000)
                DispatchQueue.main.async { warmer = nil; warming = false; log("voice: \(name) loaded in \(ms) ms") }
            }
        }
    }
}

/// Says one line at a time, as one or more stretches in order, each in the app's voice for its language (`SpeechVoice`).
///
/// Note: this is the app's only speaker. It does not touch the audio session; that is done
/// once by `AudioSession.configure()`.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private var synth = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var stubTask: Task<Void, Never>?
    private var text = ""
    private var parts: [SpeakPart] = []
    private var index = 0
    /// How much of the whole line (UTF-16 units) has been heard: everything before the stretch in progress, plus
    /// what that stretch's voice reported.
    private var heardChars = 0
    private(set) var busy = false
    private(set) var paused = false
    /// Called once when a line ends or is stopped.
    var finished: () -> Void = {}
    private let sampleSynth = AVSpeechSynthesizer()
    /// The identifier of the Chinese voice the person chose (Voices); nil = the best Mandarin voice installed.
    var chineseId: String?
    /// Whether the line "speaking with the iPhone's setting" has been logged in this run.
    private static var loggedPhoneSetting = false
    var log: (String) -> Void = { _ in }

    override init() { super.init(); synth.delegate = self }

    /// The speech voices installed on the phone (minus the Chinese ones when a debug step says the phone has none).
    nonisolated static func installedVoices() -> [VoiceOption] {
        return AVSpeechSynthesisVoice.speechVoices().filter { !(SpeechStub.noChineseVoice && $0.language.hasPrefix("zh")) }.map { VoiceOption(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue) }
    }

    /// Plays a short Chinese sample in one voice (Voices), replacing any sample still playing.
    func playSample(_ v: VoiceOption) {
        log("sample: \(v.name) (\(v.kind), \(v.qualityName)) \(v.id)")
        if SpeechStub.on { return }   // the simulator's voice never finishes; the phone plays it
        sampleSynth.stopSpeaking(at: .immediate)
        sampleSynth.speak(SpeechVoice.utterance(ChineseVoices.sample(language: v.language), language: .chinese, chineseId: v.id))
    }

    /// Plays the English sample the way every English line is read (the phone's own setting), replacing any sample still playing.
    func playEnglishSample() {
        noteIPhoneSetting()
        log("sample: English, in the iPhone's setting")
        if SpeechStub.on { return }
        sampleSynth.stopSpeaking(at: .immediate)
        sampleSynth.speak(SpeechVoice.utterance(EnglishVoices.sample, language: .english))
    }

    /// Logs once per app run that English is left to iOS.
    private func noteIPhoneSetting() {
        guard !Speaker.loggedPhoneSetting else { return }
        Speaker.loggedPhoneSetting = true
        log("speaking with the iPhone's setting (voice left to iOS)")
    }

    /// Which stretch of the line is being read (from 1), 0 when nothing is.
    var stretchNumber: Int { busy ? index + 1 : 0 }

    /// The line in progress and how far it got, or nil when nothing is being said.
    var progress: SpeakProgress? {
        guard busy else { return nil }
        let ns = text as NSString
        return SpeakProgress(text: text, heardText: ns.substring(to: min(heardChars, ns.length)))
    }

    /// Reads a line stretch by stretch, in order, as one line.
    func read(_ parts: [SpeakPart], line: String) {
        text = line; self.parts = parts; index = 0; heardChars = 0
        busy = true; paused = false
        guard !parts.isEmpty else { done(); return }
        start(0)
    }

    func say(_ words: String) { read(SpeakPart.parts(of: words), line: words) }

    private func start(_ i: Int) {
        index = i
        let part = parts[i]
        let u = SpeechVoice.utterance(part.text, language: part.language, chineseId: chineseId)
        if part.language == .english { noteIPhoneSetting() }
        let code = part.language == .chinese ? (u.voice?.language ?? "none") : "en"
        log("speak stretch \(i + 1)/\(parts.count) language=\(part.language.rawValue) voice=\(code) text=\"\(part.text.prefix(60))\"")
        if part.language == .chinese { log("speak: Chinese voice \(u.voice?.name ?? "none") \(u.voice?.identifier ?? "")") }
        if part.language == .chinese && u.voice == nil { log("speak: this phone has no Chinese voice") }
        utterance = u
        if SpeechStub.on {
            // The simulator here has no working audio output, so a real utterance would never finish. The stub
            // "reads" one word at a time, like the phone's voice does (so the position is exact to the word),
            // waits while paused, and ends as a real one does, through `partDone()`.
            let ns = part.text as NSString
            var ends: [Int] = []
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byWords) { _, r, _, _ in ends.append(r.location + r.length) }
            stubTask = Task { @MainActor in
                for end in ends {
                    while self.paused && !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
                    try? await Task.sleep(nanoseconds: UInt64(SpeechStub.wordSeconds * 1e9))
                    guard !Task.isCancelled, u === self.utterance else { return }
                    self.heardChars = part.offset + end
                }
                guard !Task.isCancelled, u === self.utterance else { return }
                self.partDone()
            }
            return
        }
        synth.speak(u)
    }

    /// The stretch in progress is over: the next one, or the end of the line.
    private func partDone() {
        guard busy else { return }
        let part = parts[index]
        heardChars = part.offset + (part.text as NSString).length
        utterance = nil; stubTask = nil
        if index + 1 < parts.count { start(index + 1) } else { done() }
    }

    func pause() {
        guard busy, !paused else { return }
        if stubTask != nil { paused = true }
        else if synth.isSpeaking { synth.pauseSpeaking(at: .immediate); paused = true }
    }

    func resume() {
        guard paused else { return }
        paused = false
        synth.continueSpeaking()
    }

    /// Stops for good. A system voice that was paused is not cleared by `stopSpeaking` alone (the paused
    /// line comes back later), so the synthesiser is wound forward, stopped and replaced by a new one.
    func stop() {
        let was = busy
        busy = false; paused = false
        stubTask?.cancel(); stubTask = nil
        let old = synth
        old.delegate = nil
        if old.isPaused { old.continueSpeaking() }
        if old.isSpeaking || old.isPaused { old.stopSpeaking(at: .immediate) }
        synth = AVSpeechSynthesizer()
        synth.delegate = self
        utterance = nil
        if was { finished() }
    }

    private func done() {
        guard busy else { return } // stop() has already said so
        busy = false; paused = false; utterance = nil; stubTask = nil
        finished()
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if u === self.utterance { self.partDone() } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance u: AVSpeechUtterance) {
        // The word that is starting counts as heard: the position is exact to the word.
        Task { @MainActor in if u === self.utterance, self.index < self.parts.count { self.heardChars = self.parts[self.index].offset + range.location + range.length } }
    }
}

/// The app's audio session is applied by `KeepAlive` (see there): it is only given its category at launch.
enum AudioSession {
    /// The category, without activating anything: other apps' audio is untouched until the app first holds the session.
    static func configure() {
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: AudioSessionController.options(for: .keepingAlive))
    }
}

// The microphone, as 16 kHz mono samples. A new engine for every recording, so a changed input device is picked up; the tap
// takes the input's own format and the converter is made from the first buffer's real format (what the phone learned).
// The microphone chosen in the settings window (Audio) is used when it is connected, through an AVCaptureSession of its own
// (ChosenMicrophone.swift); otherwise, or when it cannot be started in time, the system default as before. Both paths give
// their buffers to a `SampleSink` (in the Kit), which mixes any number of channels to mono by hand and only then changes the
// rate to 16 kHz. Every recording ends with one "stopped" line in the event log: the samples kept and how loud they were.
import AVFoundation
import HerdrVoiceHelperKit

@MainActor
final class AudioCapture: Microphone {
    nonisolated static let rate = SampleSink.rate
    private var engine: AVAudioEngine?
    /// The default input's name when the recording from the system default started, for its "stopped" line.
    private var defaultName: String?
    /// What the sink of the last recording that stopped was given (formats, buffers, raw channel peaks), for the probe.
    private(set) var lastReport: SinkReport?
    /// The recording from the chosen microphone; nil when recording from the default.
    private var chosen: ChosenMicrophone?
    /// A start from the chosen microphone that was given up on has not returned yet.
    private var waitingOnLateStart = false
    private let sink = SampleSink()
    private let store: SettingsStore
    private let devices: CoreAudioDevices
    /// One line per event for the app's event log (device names only).
    var log: (String) -> Void = { _ in }

    init(store: SettingsStore, devices: CoreAudioDevices) { self.store = store; self.devices = devices }

    func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() throws {
        teardown()
        sink.reset()
        lastReport = nil
        defaultName = nil
        let use = AudioDeviceSetting.use(.microphone, store, devices)
        if case .device(let d) = use {
            if startChosen(d) { return }
        } else if case .defaultBecauseMissing = use, let words = use.words {
            log("microphone: recording from \(words)")
        }
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
        let sink = self.sink
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in sink.add(buffer) }
        e.prepare()
        try e.start()
        engine = e
        defaultName = devices.defaultDevice(.microphone)?.name
    }

    /// Records from the chosen device through an `AVCaptureSession` of its own (`ChosenMicrophone`); false, with one log
    /// line, when it cannot, and the system default is used then. The device work runs on the recording's own queue and is
    /// waited for at most `ChosenMicrophoneWords.startLimit` seconds, so a device that stalls cannot hang the app; a start
    /// given up on is closed when it returns, and until it has returned the device is not tried again.
    private func startChosen(_ d: AudioDevice) -> Bool {
        guard !waitingOnLateStart else { log(ChosenMicrophoneWords.stillStuck(d.name)); return false }
        let recording = ChosenMicrophone(uid: d.uid, name: d.name)
        let t0 = DispatchTime.now()
        let outcome = BoundedWork.run(seconds: ChosenMicrophoneWords.startLimit, on: recording.queue, { recording.open() },
                                      late: { _ in
            recording.close()
            Task { @MainActor [weak self] in self?.waitingOnLateStart = false }
        })
        let ms = Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000)
        switch outcome {
        case .timedOut:
            waitingOnLateStart = true
            log(ChosenMicrophoneWords.timedOut(d.name))
            return false
        case .finished(.failure(let why)):
            recording.close()
            log(ChosenMicrophoneWords.fallback(d.name, why.words))
            return false
        case .finished(.success(let format)):
            chosen = recording
            log(ChosenMicrophoneWords.started(d.name, rate: format.rate, channels: format.channels, ms: ms))
            return true
        }
    }

    func stop() -> [Float] {
        if let recording = chosen {
            teardown()
            let samples = recording.sink.take()
            lastReport = recording.sink.given()
            log(ChosenMicrophoneWords.stopped(recording.name, samples: samples))
            return samples
        }
        let recorded = engine != nil
        teardown()
        let samples = sink.take()
        if recorded {
            lastReport = sink.given()
            log(ChosenMicrophoneWords.defaultStopped(defaultName, samples: samples))
        }
        return samples
    }

    func samplesSoFar() -> [Float] {
        if let recording = chosen { return recording.sink.soFar() }
        return engine == nil ? [] : sink.soFar()
    }

    func cancel() {
        if let recording = chosen { teardown(); _ = recording.sink.take(); return }
        teardown(); _ = sink.take()
    }

    private func teardown() {
        if let recording = chosen {
            // the session stops on its own queue: stopping never waits on the main thread
            recording.close()
            chosen = nil
        }
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
    }

    enum CaptureError: LocalizedError {
        case noInput
        var errorDescription: String? { "There is no microphone to record from." }
    }
}

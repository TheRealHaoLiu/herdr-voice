// The microphone, as 16 kHz mono samples. A new engine for every recording, so a changed input device is picked up; the tap
// takes the input's own format and the converter is made from the first buffer's real format (what the phone learned).
import AVFoundation
import HerdrVoiceHelperKit

@MainActor
final class AudioCapture: Microphone {
    nonisolated static let rate = 16000.0
    private var engine: AVAudioEngine?
    private let sink = SampleSink()

    func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() throws {
        teardown()
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
        sink.reset()
        let sink = self.sink
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in sink.add(buffer) }
        e.prepare()
        try e.start()
        engine = e
    }

    func stop() -> [Float] { teardown(); return sink.take() }

    func cancel() { teardown(); _ = sink.take() }

    private func teardown() {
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

/// Where the tap's buffers go, converted to 16 kHz mono. Called on the audio thread.
final class SampleSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private var from: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioCapture.rate, channels: 1, interleaved: false)!
    /// Five minutes at most.
    private let longest = Int(AudioCapture.rate) * 300

    func reset() { lock.lock(); samples = []; converter = nil; from = nil; lock.unlock() }

    func take() -> [Float] { lock.lock(); defer { samples = []; lock.unlock() }; return samples }

    func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if converter == nil || from != buffer.format { from = buffer.format; converter = AVAudioConverter(from: buffer.format, to: target) }
        let converter = self.converter
        lock.unlock()
        guard let converter else { return }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * AudioCapture.rate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return }
        var given = false
        var problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return buffer
        }
        guard problem == nil, out.frameLength > 0, let ch = out.floatChannelData else { return }
        let chunk = UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))
        lock.lock()
        if samples.count < longest { samples.append(contentsOf: chunk) }
        lock.unlock()
    }
}

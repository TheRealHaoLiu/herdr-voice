// `HerdrVoiceHelper --microphone-hold-call-mode [--seconds <s>] [--ask-access]`: does what another app does when it holds
// the microphone for a call. It opens the system default input through an `AVAudioEngine` with voice processing switched on
// (`setVoiceProcessingEnabled(true)` on the input node), keeps it open s seconds and throws every buffer away, then closes
// it. Nothing is played (the output side runs with nothing connected to it), nothing is written to disk, and no sample
// value is printed: one line when it is open, one when it closes, on standard output. No panel, no talk key, no settings,
// no event log. Exit 0 when it held the input, 1 when it could not open it, 3 without microphone access.
import AVFoundation
import Foundation
import HerdrVoiceHelperKit

@MainActor
enum MicrophoneHoldCallMode {
    static func say(_ line: String) { FileHandle.standardOutput.write(Data(("hold call mode: " + line + "\n").utf8)) }

    static func run(_ a: MicrophoneHoldArguments) async -> Int32 {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined, a.askAccess {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .authorized else {
            say("not opened: microphone access is \(MicrophoneProbe.words(status))")
            return 3
        }
        let name = CoreAudioDevices().defaultDevice(.microphone)?.name ?? "unknown"
        let engine = AVAudioEngine()
        let input = engine.inputNode
        do { try input.setVoiceProcessingEnabled(true) } catch {
            say("not opened: voice processing could not be switched on: \(error.localizedDescription)")
            return 1
        }
        // the voice-processing unit is one unit for input and output: the output side is made to run, with nothing in it
        _ = engine.mainMixerNode
        let buffers = BufferCount()
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in buffers.add() }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            say("not opened: the engine did not start: \(error.localizedDescription)")
            return 1
        }
        let f = input.outputFormat(forBus: 0)
        say("open: \(name) (system default), voice processing \(input.isVoiceProcessingEnabled ? "on" : "off"), "
            + "\(Int(f.sampleRate)) Hz, \(f.channelCount) ch, holding \(String(format: "%.0f", a.seconds)) s")
        try? await Task.sleep(nanoseconds: UInt64(a.seconds * 1_000_000_000))
        input.removeTap(onBus: 0)
        engine.stop()
        say("closed after \(String(format: "%.0f", a.seconds)) s, \(buffers.get()) buffers received and thrown away")
        return 0
    }

    /// Buffers seen by the tap (on the audio thread).
    final class BufferCount: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        func get() -> Int { lock.lock(); defer { lock.unlock() }; return n }
    }
}

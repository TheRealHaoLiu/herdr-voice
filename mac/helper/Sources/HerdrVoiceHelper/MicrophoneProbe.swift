// `HerdrVoiceHelper --microphone-probe <device UID | default> [--rounds <n>] [--seconds <s>] [--ask-access] --out <file>`:
// the app's own `AudioCapture` run n times in one process (start, hold s seconds looking at `samplesSoFar` four times, stop), one line per
// round in the file: the device, how long `start()` took, whether it fell back to the system default, the counts, the peak
// level; under it the format the device delivered, the buffers, the kept samples' peak and RMS and each raw input channel's
// peak (dBFS). It exits 0 when every round kept samples, 1 when one kept none. The samples stay in memory; no sound is written
// anywhere. No panel, no talk key, no voice client, no herdr, and the
// real settings and the event log are not touched: the device is given through settings kept in memory, and the
// microphone's event-log lines go to the probe's file. It never asks for microphone access unless given `--ask-access`:
// without access it writes why and stops before opening anything. Launch it through the bundle (`open -n -W <app> --args …`).
import AVFoundation
import Foundation
import HerdrVoiceHelperKit

@MainActor
enum MicrophoneProbe {
    /// Settings in memory: only the chosen microphone, never the real settings.
    final class MemoryStore: SettingsStore {
        var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    /// Lines to the probe's file, each written at once so a hang leaves what came before it.
    final class Lines {
        private let handle: FileHandle?
        init(path: String) {
            FileManager.default.createFile(atPath: path, contents: nil)
            handle = FileHandle(forWritingAtPath: path)
        }
        func write(_ line: String) {
            let stamp = Self.clock.string(from: Date())
            handle?.write(Data("\(stamp) \(line)\n".utf8))
            try? handle?.synchronize()
        }
        private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
    }

    static func run(_ a: MicrophoneProbeArguments) async -> Int32 {
        let out = Lines(path: a.out)
        let devices = CoreAudioDevices()
        out.write("probe: device \(a.uid ?? "default"), rounds \(a.rounds), seconds \(a.seconds), pid \(getpid())")
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined, a.askAccess {
            out.write("authorization: not asked yet; asking (--ask-access)")
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            out.write("authorization: \(granted ? "granted" : "refused")")
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .authorized else {
            out.write("stopped: microphone access for this build is \(words(status)); nothing was opened")
            return 3
        }
        out.write("authorization: authorized")
        // Which capture devices AVFoundation lists, against CoreAudio's UIDs (for audio devices on macOS the capture
        // device's unique ID is expected to be the CoreAudio UID).
        let known = devices.devices()
        for d in captureDevices() {
            let match = known.first { $0.uid == d.uniqueID }
            out.write("capture device: \(d.uniqueID) | \(d.localizedName) | CoreAudio "
                      + (match.map { "UID matches \($0.name)" } ?? "has no device with this UID"))
        }
        let store = MemoryStore()
        let label: String
        if let uid = a.uid {
            let name = known.first { $0.uid == uid }?.name
            AudioDeviceSetting.set(AudioDeviceChoice(uid: uid, name: name ?? "Probe Device"), .microphone, store)
            label = name.map { "\($0) (chosen)" } ?? "\(uid) (chosen, not connected)"
        } else {
            label = "default (\(devices.defaultDevice(.microphone)?.name ?? "none"))"
        }
        let capture = AudioCapture(store: store, devices: devices)
        var logged: [String] = []
        capture.log = { logged.append($0) }
        var silentRounds = 0
        for n in 1...a.rounds {
            let t0 = DispatchTime.now()
            var startError: String?
            do { try capture.start() } catch { startError = error.localizedDescription }
            let startMs = Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000)
            var soFar: [Int] = []
            let began = Date()
            if startError == nil {
                for _ in 0..<4 {
                    try? await Task.sleep(nanoseconds: UInt64(a.seconds / 4 * 1_000_000_000))
                    soFar.append(capture.samplesSoFar().count)
                }
            }
            let samples = capture.stop()
            let held = Date().timeIntervalSince(began)
            let fellBack = a.uid != nil && logged.contains { $0.contains("system default") }
            out.write(MicrophoneProbeRound(round: n, of: a.rounds, device: label, startMs: startMs, startError: startError,
                                           fellBack: fellBack, soFar: soFar, kept: samples.count, held: held,
                                           peak: MicrophoneProbeRound.peak(samples)).line)
            for l in MicrophoneProbeFacts.lines(startError == nil ? capture.lastReport : nil, kept: samples) { out.write(l) }
            if samples.isEmpty { silentRounds += 1 }
            for l in logged { out.write("  log: \(l)") }
            logged = []
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // lines the microphone logs after the last stop (a late start given up on, for example)
        try? await Task.sleep(nanoseconds: 500_000_000)
        for l in logged { out.write("  log: \(l)") }
        out.write("done: \(a.rounds) rounds, \(silentRounds) kept no samples")
        return silentRounds == 0 ? 0 : 1
    }

    static func captureDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    static func words(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }
}

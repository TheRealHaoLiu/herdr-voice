// `HerdrVoiceHelper --voice-cut-probe --after-words <n> [--text "<text>"] [--out <file>]`: reads a text (about 40 words
// built in, or the one given) through the app's own `SystemVoice` on the system default output, and after n word reports
// imitates the fault in the system voice: the current synthesizer is stopped and its end is fed to the same path a real end
// report takes, so the reading on from the last word runs with real sound. IT PLAYS SOUND. It writes the lines `SystemVoice`
// logs, the time from the forced end to the continuation's first word report, and the heard position at the end. It exits 0
// when the cut was made and the line finished with the heard position at the full length, 1 otherwise.
// No panel, no talk key, no voice client, no herdr; the real settings and the event log are not touched (settings are kept
// in memory, with no speaker chosen). Launch it through the bundle (`open -n -W <app> --args …`).
import AppKit
import Foundation
import HerdrVoiceHelperKit

@MainActor
enum VoiceCutProbe {
    static let timeoutSeconds = 120.0

    static func run(_ a: VoiceCutProbeArguments) async -> Int32 {
        let sink: (String) -> Void
        if let path = a.out {
            let lines = MicrophoneProbe.Lines(path: path)
            sink = { lines.write($0) }
        } else {
            sink = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        }
        let text = a.text ?? VoiceCutProbeArguments.sampleText
        let voice = SystemVoice(store: MicrophoneProbe.MemoryStore(), devices: CoreAudioDevices())
        voice.log = sink
        var finished = false
        voice.onFinish = { finished = true }
        var forcedAt: Date?
        var cutMade = false
        var firstAfterMs: Int?
        voice.onWordReport = { count in
            if let t = forcedAt, firstAfterMs == nil {
                firstAfterMs = Int(Date().timeIntervalSince(t) * 1000)
                sink("probe: first word report after the forced end came \(firstAfterMs ?? 0) ms later (word report \(count))")
            }
            if count == a.afterWords, !cutMade {
                cutMade = true
                Task { @MainActor in
                    forcedAt = Date()
                    let done = voice.imitateEarlyEnd()
                    sink("probe: forced an early end after \(a.afterWords) word reports (\(done ? "made" : "the system voice was not reading"))")
                    if !done { forcedAt = nil }
                }
            }
        }
        sink("probe: \((text as NSString).length) chars, forced end after \(a.afterWords) words, this plays sound, pid \(getpid())")
        voice.speak(text)
        let began = Date()
        while !finished, Date().timeIntervalSince(began) < timeoutSeconds {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if !finished { voice.stop() }
        let length = voice.lineLength
        sink("probe: \(finished ? "finished" : "did not finish in \(Int(timeoutSeconds)) s"), "
             + "heard to char \(voice.heardChars) of \(length), \(voice.continuations) continuations, "
             + "forced end \(cutMade ? "made" : "not made"), "
             + "forced end to first word \(firstAfterMs.map { "\($0) ms" } ?? "none")")
        let ok = finished && cutMade && voice.heardChars == length
        sink("probe: \(ok ? "PASS" : "FAIL")")
        return ok ? 0 : 1
    }
}

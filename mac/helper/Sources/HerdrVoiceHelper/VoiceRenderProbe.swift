// `HerdrVoiceHelper --voice-render-probe [--silent] [--text "<text>"] [--out <file>]`: the rendered voice on a text (about
// 60 words in 5 sentences built in, or the one given).
// With `--silent` it PLAYS NOTHING: it cuts the text into pieces and renders each one in turn exactly as the app does
// (`SystemVoiceRenderer`), and writes per piece the characters, the render time, the sound's length as rendered and as
// played, and the silence at its start and end (below -50 dBFS); then the estimated time to the first sound and the waits
// the schedule would have. It exits 0 when every piece rendered, 1 otherwise.
// Without `--silent` IT PLAYS SOUND on the system default output: the text goes through the real `RenderedVoice`, which
// writes what it would write to the event log, then the measured time to the first sound and each wait between pieces.
// It exits 0 when the line finished, rendered to its end, 1 otherwise.
// No panel, no talk key, no voice client, no herdr; the real settings and the event log are not touched (settings are kept
// in memory, with no speaker chosen).
import Foundation
import HerdrVoiceHelperKit

@MainActor
enum VoiceRenderProbe {
    static let timeoutSeconds = 180.0

    static func run(_ a: VoiceRenderProbeArguments) async -> Int32 {
        let sink: (String) -> Void
        if let path = a.out {
            let lines = MicrophoneProbe.Lines(path: path)
            sink = { lines.write($0) }
        } else {
            sink = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
        }
        let text = a.text ?? VoiceRenderProbeArguments.sampleText
        return a.silent ? await silent(text, sink) : await aloud(text, sink)
    }

    static func silent(_ text: String, _ sink: (String) -> Void) async -> Int32 {
        let pieces = SpeechPieces.split(text)
        sink("probe: silent, \(EventLog.size(text)), \(pieces.count) pieces, nothing is played, pid \(getpid())")
        let renderer = SystemVoiceRenderer()
        renderer.beginLine()
        var results: [RenderedPiece?] = []
        for (i, p) in pieces.enumerated() {
            let r = await withCheckedContinuation { (c: CheckedContinuation<Result<RenderedPiece, SpeechFileError>, Never>) in
                renderer.render(p.text) { c.resume(returning: $0) }
            }
            switch r {
            case .success(let piece):
                results.append(piece)
                sink("piece \(i + 1) of \(pieces.count): \(p.range.length) chars, render \(piece.renderMs) ms, sound "
                     + "\(f(piece.renderedSeconds)) s as rendered, \(f(piece.seconds)) s as played, silence at the start "
                     + "\(piece.leadingSilenceMs) ms, at the end \(piece.trailingSilenceMs) ms")
            case .failure(let e):
                results.append(nil)
                sink("piece \(i + 1) of \(pieces.count): \(p.range.length) chars, not rendered: \(e.why)")
            }
        }
        renderer.endLine()
        let done = results.compactMap { $0 }
        guard done.count == pieces.count, let first = done.first else {
            sink("probe: \(pieces.count - done.count) of \(pieces.count) pieces not rendered")
            return 1
        }
        // The schedule: piece k is ready when the renders before it and its own are done; it is needed when the one before
        // it ends. Starting a player is not counted.
        var readyAt = 0.0, playEnds = 0.0, waits: [Int] = []
        for (k, piece) in done.enumerated() {
            readyAt += Double(piece.renderMs) / 1000
            if k == 0 { playEnds = readyAt + piece.seconds; continue }
            let start = max(readyAt, playEnds)
            if readyAt > playEnds { waits.append(Int(((readyAt - playEnds) * 1000).rounded())) }
            playEnds = start + piece.seconds
        }
        sink("probe: estimated time to first sound \(first.renderMs) ms (the first piece's render; starting the player "
             + "not counted), estimated waits between pieces: \(waits.isEmpty ? "none" : waits.map { "\($0) ms" }.joined(separator: ", ")), "
             + "sound in all \(f(done.reduce(0) { $0 + $1.seconds })) s")
        return 0
    }

    static func aloud(_ text: String, _ sink: @escaping (String) -> Void) async -> Int32 {
        let store = MicrophoneProbe.MemoryStore()
        let devices = CoreAudioDevices()
        let live = SystemVoice(store: store, devices: devices)
        live.log = sink
        let player = RenderedPiecePlayer(store: store, devices: devices)
        player.log = sink
        let voice = RenderedVoice(renderer: SystemVoiceRenderer(), player: player, live: live)
        voice.log = sink
        var finished = false
        var firstSound: Int?
        voice.onFinish = { finished = true }
        voice.onFirstSound = { firstSound = $0 }
        sink("probe: \(EventLog.size(text)), \(SpeechPieces.split(text).count) pieces, this plays sound, pid \(getpid())")
        voice.speak(text)
        let began = Date()
        while !finished, Date().timeIntervalSince(began) < timeoutSeconds {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if !finished { voice.stop() }
        let length = (text as NSString).length
        sink("probe: \(finished ? "finished" : "did not finish in \(Int(timeoutSeconds)) s"), heard to char \(voice.lastHeard) "
             + "of \(length), time to first sound \(firstSound.map { "\($0) ms" } ?? "none"), waits between pieces: "
             + "\(voice.waits.isEmpty ? "none" : voice.waits.map { "\($0) ms" }.joined(separator: ", ")), "
             + "read live \(voice.lastWentLive ? "yes" : "no")")
        let ok = finished && voice.lastHeard == length && !voice.lastWentLive
        sink("probe: \(ok ? "PASS" : "FAIL")")
        return ok ? 0 : 1
    }

    static func f(_ s: Double) -> String { String(format: "%.2f", s) }
}

import Foundation

/// The three sounds of the headset button, made in code: no sound files, nothing copied from elsewhere. Each is a
/// 16-bit mono WAV of sine notes with a short fade at both ends (no click), clearly different by ear:
///
///   started   one short high note               "go ahead, speak"
///   sent      two notes, low then higher        "done"
///   notSent   one longer, low, falling note     "no"
public enum Tones {
    public static let sampleRate = 22050

    /// One note: `from` Hz gliding to `to` Hz over `seconds`, at `level` of full scale.
    struct Note { var from: Double; var to: Double; var seconds: Double; var level = 0.5 }

    static func notes(_ cue: Cue) -> [(Note, gapAfter: Double)] {
        switch cue {
        case .started: return [(Note(from: 1320, to: 1320, seconds: 0.11), 0)]
        case .sent: return [(Note(from: 660, to: 660, seconds: 0.09), 0.04), (Note(from: 990, to: 990, seconds: 0.13), 0)]
        case .notSent: return [(Note(from: 330, to: 196, seconds: 0.34), 0)]
        }
    }

    /// How long the tone lasts, in seconds.
    public static func duration(_ cue: Cue) -> Double {
        notes(cue).reduce(0) { $0 + $1.0.seconds + $1.gapAfter }
    }

    /// The samples of a tone, -1...1.
    public static func samples(_ cue: Cue) -> [Float] {
        var out: [Float] = []
        let rate = Double(sampleRate)
        for (note, gap) in notes(cue) {
            let n = Int(note.seconds * rate)
            var phase = 0.0
            let fade = Int(0.012 * rate)
            for i in 0..<n {
                let t = Double(i) / Double(max(1, n - 1))
                let hz = note.from + (note.to - note.from) * t
                phase += 2 * Double.pi * hz / rate
                var amp = note.level
                if i < fade { amp *= Double(i) / Double(fade) }
                if i >= n - fade { amp *= Double(n - 1 - i) / Double(fade) }
                out.append(Float(sin(phase) * amp))
            }
            out += [Float](repeating: 0, count: Int(gap * rate))
        }
        return out
    }

    /// The tone as WAV data, ready for `AVAudioPlayer`.
    public static func wav(_ cue: Cue) -> Data {
        let pcm = samples(cue)
        let bytes = pcm.count * 2
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in pcm { var v = Int16((max(-1, min(1, s)) * 32767).rounded()).littleEndian; d.append(Data(bytes: &v, count: 2)) }
        return d
    }
}

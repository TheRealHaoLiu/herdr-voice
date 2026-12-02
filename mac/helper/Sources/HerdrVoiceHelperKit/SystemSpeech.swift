import Foundation

/// Words to sound for the server's jobs, in the Mac's system voice: the one chosen in System Settings, Accessibility, Read &
/// Speak, the same voice the helper reads lines in. `/usr/bin/say -o <file>.aiff`, with the words on standard input (so no
/// word can be read as an option, and no shell is involved), writes the sound to a file in the helper's own temporary folder
/// and plays nothing; the file becomes a WAV and is deleted. `say` is a child process rather than NSSpeechSynthesizer's
/// `startSpeaking(_:to:)` because the latter reports its end through a run loop, which the headless worker does not run, and
/// a child process can be stopped when it takes too long. A new `say` per job, so a changed system voice is used from the
/// next job on. One job at a time.
public actor SystemSpeech: TextToSpeech {
    /// Longer than this and the job is answered with the reason. Under the server's own 30 s wait, so the answer reaches it.
    public static let defaultLimit: Double = 25

    private let runner: CommandRunner
    private let folder: URL
    private let say: String
    private let limit: Double
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// `folder`: where the sound file is written for a moment (the helper's temporary folder; never the server's).
    public init(runner: CommandRunner = LocalRunner(), folder: URL = FileManager.default.temporaryDirectory,
                say: String = "/usr/bin/say", limit: Double = SystemSpeech.defaultLimit) {
        self.runner = runner; self.folder = folder; self.say = say; self.limit = limit
    }

    public func wav(_ text: String) async throws -> Data {
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        defer { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
        let file = folder.appendingPathComponent("herdr-voice-speech-\(UUID().uuidString.lowercased()).aiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let r = try await runner.run([say, "-o", file.path], input: Data(text.utf8), timeout: limit)
        if r.timedOut { throw SpeechFileError("The system voice took longer than \(Int(limit)) seconds.") }
        guard r.ok else { throw SpeechFileError("The system voice failed (status \(r.code.map(String.init) ?? "none")).") }
        guard let sound = FileManager.default.contents(atPath: file.path), !sound.isEmpty else {
            throw SpeechFileError("The system voice wrote nothing.")
        }
        return try AIFF.wav(sound)
    }
}

public struct SpeechFileError: LocalizedError, Equatable {
    public var why: String
    public init(_ why: String) { self.why = why }
    public var errorDescription: String? { why }
}

/// The sound file `say` writes (AIFF-C with uncompressed `twos` sound; plain AIFF is read too), as a WAV the server's
/// clients play.
public enum AIFF {
    /// PCM 16-bit mono WAV at the file's own sample rate. Two or more channels are mixed down. Only 16-bit sound is read.
    public static func wav(_ aiff: Data) throws -> Data {
        let b = [UInt8](aiff)
        func text(_ i: Int) -> String { String(decoding: b[i..<i + 4], as: UTF8.self) }
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
        guard b.count >= 12, text(0) == "FORM", text(8) == "AIFF" || text(8) == "AIFC" else {
            throw SpeechFileError("The system voice's file is not AIFF.")
        }
        var channels = 0, bits = 0, rate = 0.0, littleEndian = false
        var sound: ArraySlice<UInt8>?
        var i = 12
        while i + 8 <= b.count {
            let id = text(i), n = u32(i + 4), body = i + 8
            guard body + n <= b.count else { break }
            if id == "COMM", n >= 18 {
                channels = u16(body); bits = u16(body + 6); rate = extended(Array(b[body + 8..<body + 18]))
                if text(8) == "AIFC", n >= 22 {
                    // uncompressed: `NONE` and `twos` are big-endian (what `say` writes is `twos`), `sowt` little-endian
                    let compression = text(body + 18)
                    guard ["NONE", "twos", "sowt"].contains(compression) else {
                        throw SpeechFileError("The system voice's file is compressed (\(compression)).")
                    }
                    littleEndian = compression == "sowt"
                }
            } else if id == "SSND", n >= 8 {
                let offset = u32(body)
                sound = b[min(body + 8 + offset, body + n)..<(body + n)]
            }
            i = body + n + (n & 1)
        }
        guard channels > 0, rate > 0, let sound else { throw SpeechFileError("The system voice's file has no sound in it.") }
        guard bits == 16 else { throw SpeechFileError("The system voice's file is not 16-bit (\(bits)).") }
        let frame = 2 * channels
        var mono = [Int16](); mono.reserveCapacity(sound.count / frame)
        var k = sound.startIndex
        while k + frame <= sound.endIndex {
            var sum = 0
            for c in 0..<channels {
                let p = k + 2 * c
                let v = littleEndian ? UInt16(sound[p]) | UInt16(sound[p + 1]) << 8 : UInt16(sound[p]) << 8 | UInt16(sound[p + 1])
                sum += Int(Int16(bitPattern: v))
            }
            mono.append(Int16(sum / channels))
            k += frame
        }
        guard !mono.isEmpty else { throw SpeechFileError("The system voice made no sound.") }
        return SpeechClip.wav(mono, rate: Int(rate.rounded()))
    }

    /// An 80-bit IEEE extended number (AIFF's sample rate).
    static func extended(_ e: [UInt8]) -> Double {
        let exponent = Int(e[0] & 0x7F) << 8 | Int(e[1])
        var mantissa: UInt64 = 0
        for k in 2..<10 { mantissa = mantissa << 8 | UInt64(e[k]) }
        guard exponent != 0 || mantissa != 0 else { return 0 }
        let v = Double(mantissa) * pow(2, Double(exponent - 16383 - 63))
        return e[0] & 0x80 != 0 ? -v : v
    }
}

extension SpeechClip {
    /// A PCM 16-bit mono WAV file.
    public static func wav(_ samples: [Int16], rate: Int) -> Data {
        var d = Data()
        func text(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        text("RIFF"); u32(36 + bytes); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        text("data"); u32(bytes)
        for s in samples { withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }
}

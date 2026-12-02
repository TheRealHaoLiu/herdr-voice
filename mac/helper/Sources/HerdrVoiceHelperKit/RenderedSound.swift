import Foundation

/// The rendered voice's sound files: `say` writes 48000 Hz 16-bit mono WAV (`--file-format=WAVE --data-format=LEI16@48000`);
/// it is read here, its silent ends are measured, and silence beyond 150 ms at either end is cut before it plays.
public enum RenderedSound {
    /// What `say` is asked for.
    public static let sayFormat = ["--file-format=WAVE", "--data-format=LEI16@48000"]
    /// Below this level a sample counts as silence.
    public static let silenceDBFS = -50.0
    /// Silence kept at each end of a piece; more is cut.
    public static let keepSilence = 0.150

    /// The 16-bit sound of a WAV file, mixed to mono, and its rate. 16-bit PCM only (format 1, or 0xFFFE with 16 bits).
    public static func read(_ wav: Data) throws -> (samples: [Int16], rate: Int) {
        let b = [UInt8](wav)
        func text(_ i: Int) -> String { String(decoding: b[i..<i + 4], as: UTF8.self) }
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count >= 12, text(0) == "RIFF", text(8) == "WAVE" else { throw SpeechFileError("The system voice's file is not WAV.") }
        var format: (tag: Int, channels: Int, rate: Int, bits: Int)?
        var i = 12
        while i + 8 <= b.count {
            let id = text(i), n = u32(i + 4), body = i + 8
            if id == "fmt ", n >= 16, body + 16 <= b.count {
                format = (u16(body), u16(body + 2), u32(body + 4), u16(body + 14))
            } else if id == "data" {
                guard let f = format, f.tag == 1 || f.tag == 0xFFFE, f.bits == 16, f.channels > 0, f.rate > 0 else {
                    throw SpeechFileError("The system voice's file is not 16-bit PCM.")
                }
                let end = min(b.count, body + n), frame = 2 * f.channels
                var mono = [Int16](); mono.reserveCapacity(max(0, (end - body) / frame))
                var k = body
                while k + frame <= end {
                    var sum = 0
                    for c in 0..<f.channels { sum += Int(Int16(bitPattern: UInt16(b[k + 2 * c]) | UInt16(b[k + 2 * c + 1]) << 8)) }
                    mono.append(Int16(sum / f.channels))
                    k += frame
                }
                guard !mono.isEmpty else { throw SpeechFileError("The system voice made no sound.") }
                return (mono, f.rate)
            }
            i = body + n + (n & 1)
        }
        throw SpeechFileError("The system voice's file has no sound in it.")
    }

    /// Samples of silence at the start and at the end. All silent: the whole length at both ends.
    public static func silentEnds(_ samples: [Int16], below dBFS: Double = silenceDBFS) -> (leading: Int, trailing: Int) {
        let limit = Int((32768 * pow(10, dBFS / 20)).rounded(.up))
        guard let first = samples.firstIndex(where: { abs(Int($0)) >= limit }),
              let last = samples.lastIndex(where: { abs(Int($0)) >= limit }) else { return (samples.count, samples.count) }
        return (first, samples.count - 1 - last)
    }

    /// The samples with silence beyond `keep` seconds cut at each end. All silent: `keep` seconds of it.
    public static func trimmed(_ samples: [Int16], rate: Int, keep: Double = keepSilence) -> [Int16] {
        let k = Int((Double(rate) * keep).rounded())
        let (lead, trail) = silentEnds(samples)
        if lead == samples.count { return Array(samples.prefix(k)) }
        let from = max(0, lead - k), to = samples.count - max(0, trail - k)
        return Array(samples[from..<to])
    }

    /// A rendered file made ready to play.
    public static func piece(from wav: Data, renderMs: Int) throws -> RenderedPiece {
        let (samples, rate) = try read(wav)
        let (lead, trail) = silentEnds(samples)
        let cut = trimmed(samples, rate: rate)
        func ms(_ n: Int) -> Int { Int((Double(n) * 1000 / Double(rate)).rounded()) }
        return RenderedPiece(sound: SpeechClip.wav(cut, rate: rate), seconds: Double(cut.count) / Double(rate),
                             renderedSeconds: Double(samples.count) / Double(rate), renderMs: renderMs,
                             leadingSilenceMs: ms(lead), trailingSilenceMs: ms(trail))
    }
}

/// Renders pieces in the system voice: `/usr/bin/say -o <file> --file-format=WAVE --data-format=LEI16@48000`, with no `-v`
/// (the voice chosen in System Settings, Accessibility, Read & Speak) and the text on standard input (never in the
/// arguments, never in a file). Each line gets its own folder, mode 700, in the helper's temporary folder
/// (`herdr-voice-rendered-<pid>-<random>`), removed when the line ends or stops; each file is removed as soon as it is
/// read. Folders left by a helper that is no longer running are removed when a renderer is made. A render that takes
/// longer than 15 seconds is stopped and counts as failed.
@MainActor
public final class SystemVoiceRenderer: PieceRendering {
    public nonisolated static let defaultLimit: Double = 15
    public nonisolated static let folderPrefix = "herdr-voice-rendered-"

    private let runner: CommandRunner
    private let base: URL
    private let say: String
    private let limit: Double
    private var folder: URL?
    private var generation = 0
    private var count = 0

    public init(runner: CommandRunner = LocalRunner(), base: URL = FileManager.default.temporaryDirectory,
                say: String = "/usr/bin/say", limit: Double = SystemVoiceRenderer.defaultLimit) {
        self.runner = runner; self.base = base; self.say = say; self.limit = limit
        Self.sweep(base)
    }

    public func beginLine() {
        endLine()
        let f = base.appendingPathComponent("\(Self.folderPrefix)\(getpid())-\(UUID().uuidString.lowercased())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            folder = f
        } catch {
            folder = nil
        }
    }

    public func render(_ text: String, done: @escaping @MainActor (Result<RenderedPiece, SpeechFileError>) -> Void) {
        let g = generation
        guard let folder else {
            Task { @MainActor in if g == self.generation { done(.failure(SpeechFileError("No private folder for the sound."))) } }
            return
        }
        count += 1
        let file = folder.appendingPathComponent("piece-\(count).wav")
        let runner = self.runner, say = self.say, limit = self.limit
        Task { @MainActor in
            let result = await Self.renderOne(text, to: file, runner: runner, say: say, limit: limit)
            guard g == self.generation else { return }
            done(result)
        }
    }

    public func endLine() {
        generation += 1
        if let f = folder { try? FileManager.default.removeItem(at: f) }
        folder = nil
    }

    /// One render, off the main actor: run `say`, read and trim the file, remove it.
    nonisolated static func renderOne(_ text: String, to file: URL, runner: CommandRunner, say: String,
                                      limit: Double) async -> Result<RenderedPiece, SpeechFileError> {
        let t0 = DispatchTime.now()
        defer { try? FileManager.default.removeItem(at: file) }
        let r: CommandResult
        do {
            r = try await runner.run([say, "-o", file.path] + RenderedSound.sayFormat, input: Data(text.utf8), timeout: limit)
        } catch {
            return .failure(SpeechFileError("The system voice could not be started."))
        }
        let ms = Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000)
        if r.timedOut { return .failure(SpeechFileError("The system voice took longer than \(Int(limit)) seconds.")) }
        guard r.ok else { return .failure(SpeechFileError("The system voice failed (status \(r.code.map(String.init) ?? "none")).")) }
        guard let data = FileManager.default.contents(atPath: file.path), !data.isEmpty else {
            return .failure(SpeechFileError("The system voice wrote nothing."))
        }
        do { return .success(try RenderedSound.piece(from: data, renderMs: ms)) } catch let e as SpeechFileError {
            return .failure(e)
        } catch {
            return .failure(SpeechFileError("The system voice's file could not be read."))
        }
    }

    /// Removes the folders of helpers that are no longer running.
    static func sweep(_ base: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: base.path) else { return }
        for name in names where name.hasPrefix(folderPrefix) {
            let rest = name.dropFirst(folderPrefix.count)
            guard let dash = rest.firstIndex(of: "-"), let pid = Int32(rest[..<dash]), pid > 0 else { continue }
            if kill(pid, 0) == 0 || errno == EPERM { continue }   // that helper still runs
            try? fm.removeItem(at: base.appendingPathComponent(name, isDirectory: true))
        }
    }
}

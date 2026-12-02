import Foundation

// `HerdrVoiceHelper --microphone-probe`: a hidden mode that runs the app's own microphone path (`AudioCapture`) a few times
// in one process and writes what came of each recording to a file: counts, levels and timings, never the sound. It is
// launched through the app bundle (`open -n -W <app> --args …`) so the microphone permission is the app's. It makes no
// panel, registers no talk key, starts no voice client, reads and writes no settings and does not connect to herdr.

/// The probe's arguments: `--microphone-probe <device UID | default> [--rounds <n>] [--seconds <s>] [--ask-access] --out <file>`.
/// Without `--ask-access` the probe never asks for microphone access: a build that does not have it stops before opening
/// anything. With it, a build that was never asked shows macOS's question once (for whoever is at the Mac to answer).
public struct MicrophoneProbeArguments: Equatable, Sendable {
    /// The device's CoreAudio UID; nil is the system default.
    public var uid: String?
    public var rounds: Int
    public var seconds: Double
    /// Where the lines go (an absolute path).
    public var out: String
    /// May ask macOS for microphone access when this build was never asked.
    public var askAccess: Bool

    public static let defaultRounds = 3
    public static let defaultSeconds = 2.0
    public static let roundsRange = 1...50
    public static let secondsRange = 0.2...30.0

    public init(uid: String?, rounds: Int = defaultRounds, seconds: Double = defaultSeconds, out: String, askAccess: Bool = false) {
        self.uid = uid; self.rounds = rounds; self.seconds = seconds; self.out = out; self.askAccess = askAccess
    }

    public struct Wrong: Error, Equatable { public var words: String }

    public static func parse(_ args: [String]) -> Result<MicrophoneProbeArguments, Wrong> {
        var uid: String??, rounds = defaultRounds, seconds = defaultSeconds, out: String?, ask = false
        var i = 0
        func value(_ flag: String) -> String? {
            guard i + 1 < args.count, !args[i + 1].hasPrefix("--"), !args[i + 1].isEmpty else { return nil }
            i += 1
            return args[i]
        }
        while i < args.count {
            let flag = args[i]
            switch flag {
            case "--microphone-probe":
                guard uid == nil, let v = value(flag) else { return .failure(Wrong(words: "--microphone-probe needs a device UID or default")) }
                uid = .some(v == "default" ? nil : v)
            case "--rounds":
                guard let v = value(flag), let n = Int(v), roundsRange.contains(n) else {
                    return .failure(Wrong(words: "--rounds needs a whole number from \(roundsRange.lowerBound) to \(roundsRange.upperBound)"))
                }
                rounds = n
            case "--seconds":
                guard let v = value(flag), let s = Double(v), secondsRange.contains(s) else {
                    return .failure(Wrong(words: "--seconds needs a number from \(secondsRange.lowerBound) to \(Int(secondsRange.upperBound))"))
                }
                seconds = s
            case "--ask-access":
                ask = true
            case "--out":
                guard let v = value(flag), v.hasPrefix("/") else { return .failure(Wrong(words: "--out needs an absolute file path")) }
                out = v
            default:
                return .failure(Wrong(words: "unknown argument \(flag)"))
            }
            i += 1
        }
        guard let uid else { return .failure(Wrong(words: "--microphone-probe needs a device UID or default")) }
        guard let out else { return .failure(Wrong(words: "--microphone-probe needs --out <file>")) }
        return .success(MicrophoneProbeArguments(uid: uid, rounds: rounds, seconds: seconds, out: out, askAccess: ask))
    }
}

/// `HerdrVoiceHelper --microphone-hold-call-mode [--seconds <s>] [--ask-access]`: opens the system default input with voice
/// processing on and keeps it open s seconds, throwing the sound away, as another app holding the microphone for a call
/// does. One line on standard output when it is open and one when it closes. Like the probe, it never asks for microphone
/// access unless given `--ask-access`.
public struct MicrophoneHoldArguments: Equatable, Sendable {
    public var seconds: Double
    public var askAccess: Bool

    public static let defaultSeconds = 20.0
    public static let secondsRange = 1.0...600.0

    public init(seconds: Double = defaultSeconds, askAccess: Bool = false) { self.seconds = seconds; self.askAccess = askAccess }

    public static func parse(_ args: [String]) -> Result<MicrophoneHoldArguments, MicrophoneProbeArguments.Wrong> {
        var a = MicrophoneHoldArguments(), seen = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--microphone-hold-call-mode":
                guard !seen else { return .failure(.init(words: "--microphone-hold-call-mode is given twice")) }
                seen = true
            case "--seconds":
                guard i + 1 < args.count, let s = Double(args[i + 1]), secondsRange.contains(s) else {
                    return .failure(.init(words: "--seconds needs a number from \(Int(secondsRange.lowerBound)) to \(Int(secondsRange.upperBound))"))
                }
                a.seconds = s; i += 1
            case "--ask-access":
                a.askAccess = true
            default:
                return .failure(.init(words: "unknown argument \(args[i])"))
            }
            i += 1
        }
        return .success(a)
    }
}

/// What one round of the probe found, as one line of the probe's file.
public struct MicrophoneProbeRound: Equatable, Sendable {
    public var round: Int
    public var of: Int
    /// The device asked for, as the line names it.
    public var device: String
    /// How long `start()` took, in milliseconds.
    public var startMs: Int
    /// `start()` threw: its words.
    public var startError: String?
    /// The recording came from the system default in place of the device asked for.
    public var fellBack: Bool
    /// `samplesSoFar().count` at each look while holding.
    public var soFar: [Int]
    /// Samples `stop()` returned.
    public var kept: Int
    public var held: Double
    /// The largest absolute sample value.
    public var peak: Float

    public init(round: Int, of: Int, device: String, startMs: Int, startError: String? = nil, fellBack: Bool, soFar: [Int],
                kept: Int, held: Double, peak: Float) {
        self.round = round; self.of = of; self.device = device; self.startMs = startMs; self.startError = startError
        self.fellBack = fellBack; self.soFar = soFar; self.kept = kept; self.held = held; self.peak = peak
    }

    public var line: String {
        let start = startError.map { "start failed after \(startMs) ms (\($0))" } ?? "start \(startMs) ms"
        let looks = soFar.isEmpty ? "-" : soFar.map(String.init).joined(separator: "/")
        return "round \(round)/\(of): \(device), \(start), fell back \(fellBack ? "yes" : "no"), so far \(looks), "
            + "kept \(kept) samples (\(String(format: "%.2f", Double(kept) / 16000)) s of \(String(format: "%.2f", held)) s held), "
            + "peak \(String(format: "%.4f", peak))"
    }

    /// The largest absolute value of the samples.
    public static func peak(_ samples: [Float]) -> Float { samples.reduce(0) { max($0, abs($1)) } }
}

/// The lines under a round's line: what the sink was given (the format the device delivered, the buffers, each raw input
/// channel's peak) and how loud the kept samples were. Numbers only, never sound.
public enum MicrophoneProbeFacts {
    public static func lines(_ report: SinkReport?, kept: [Float]) -> [String] {
        guard let report else { return ["  given: nothing (no recording was made)"] }
        var lines = report.formats.map { "  delivered: \($0.words)" }
        if report.formats.isEmpty { lines.append("  delivered: no buffers") }
        lines.append("  buffers: \(report.buffers) received, \(report.gaveNothing) gave nothing")
        lines.append("  kept: \(Loudness(kept).words)")
        let peaks = report.channelPeaks.enumerated().map { "ch\($0.offset + 1) \(Loudness.dBFS($0.element))" }
        lines.append("  raw channel peaks: " + (peaks.isEmpty ? "-" : peaks.joined(separator: ", ") + " dBFS"))
        return lines
    }
}

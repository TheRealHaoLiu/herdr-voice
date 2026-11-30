import Foundation
import HerdrVoiceCore

// The speech worker for the server (`server/`, "The speech worker" in its README): the server's web page and thin clients
// cannot turn sound into words or words into sound, so the server hands those jobs to a worker on the same machine. The
// helper is that worker while it runs. It asks for the next job (a long poll), does it with the models on this Mac and
// posts the result. A job that fails is answered with its reason in words, and the loop goes on.

/// One job from the server.
public struct SpeechJob: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A 16 kHz mono 16-bit WAV clip to turn into words.
        case stt(wav: Data)
        /// Words to voice; `voice` is the voice the server asks for (nil: the worker's default).
        case tts(text: String, voice: String?)
        /// A job with an id that the worker cannot read; it is answered with this reason.
        case unreadable(String)
    }
    public var id: String
    public var kind: Kind
    public init(id: String, kind: Kind) { self.id = id; self.kind = kind }

    /// The server's answer to `GET /api/speech/next`: nil for `{"job": null}`. Throws when the answer is not that shape.
    public static func parse(_ data: Data) throws -> SpeechJob? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any], top.keys.contains("job") else {
            throw SpeechServerError.unreadable
        }
        guard let job = top["job"] as? [String: Any] else { return nil }
        guard let id = job["id"] as? String, !id.isEmpty else { throw SpeechServerError.unreadable }
        switch job["kind"] as? String {
        case "stt":
            guard let b64 = job["wav"] as? String, let wav = Data(base64Encoded: b64) else {
                return SpeechJob(id: id, kind: .unreadable("The job had no clip in it."))
            }
            return SpeechJob(id: id, kind: .stt(wav: wav))
        case "tts":
            let text = (job["text"] as? String) ?? ""
            let voice = (job["voice"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return SpeechJob(id: id, kind: .tts(text: text, voice: voice))
        case let other:
            return SpeechJob(id: id, kind: .unreadable("This Mac does not know the job kind \(other.map { "\"\($0)\"" } ?? "(none)")."))
        }
    }
}

/// What a job came to.
public enum SpeechAnswer: Sendable, Equatable {
    case text(String)
    /// A WAV file.
    case audio(Data)
    case error(String)

    /// The body of `POST /api/speech/done`.
    public func body(id: String) -> Data {
        var o: [String: Any] = ["id": id]
        switch self {
        case .text(let t): o["text"] = t
        case .audio(let a): o["audio"] = a.base64EncodedString()
        case .error(let e): o["error"] = e
        }
        return (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8)
    }
}

/// Why the server could not be asked.
public enum SpeechServerError: Error, Equatable, LocalizedError {
    /// The server's state folder is missing, or has no access key or certificate. The text says which.
    case notSetUp(String)
    /// Nothing answers on the port.
    case unreachable
    /// The server refused the access key.
    case keyRefused
    /// Something answers, but not with the certificate the server's state folder holds.
    case untrusted
    /// Another HTTP status.
    case answered(Int)
    /// An answer that is not the speech worker's.
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .notSetUp(let why): return why
        case .unreachable: return "No server answers."
        case .keyRefused: return "The server refused the access key."
        case .untrusted: return "The server's certificate is not the one in its state folder."
        case .answered(let code): return "The server answered \(code)."
        case .unreadable: return "The server's answer could not be read."
        }
    }
}

/// The server's two speech routes.
public protocol SpeechServer: Sendable {
    /// Waits up to `wait` seconds for a job; nil when none came.
    func next(wait: Int) async throws -> SpeechJob?
    func done(id: String, _ answer: SpeechAnswer) async throws
}

/// Words to sound, on this Mac.
public protocol TextToSpeech: Sendable {
    /// A WAV file of `text` in `voice`.
    func wav(_ text: String, voice: String) async throws -> Data
}

/// Which voice a job is read in: the one asked for when it is on this Mac, else the default, else any voice on this Mac.
/// Nothing is downloaded for a voice that is not here.
public enum VoiceChoice {
    /// The server's default voice (`server/server.ts`, `DEFAULT_VOICE`).
    public static let fallback = "am_echo"

    /// The voice to use, or nil when no voice is on this Mac.
    public static func pick(_ asked: String?, onThisMac: Set<String>, fallback: String = VoiceChoice.fallback) -> String? {
        if let asked, onThisMac.contains(asked) { return asked }
        if onThisMac.contains(fallback) { return fallback }
        return onThisMac.sorted().first
    }
}

/// 16 kHz mono 16-bit WAV, the only clip the server hands out, as samples from -1 to 1.
public enum SpeechClip {
    public struct NotSpeechWav: LocalizedError {
        public var why: String
        public var errorDescription: String? { why }
    }

    public static func samples(_ wav: Data) throws -> [Float] {
        let b = [UInt8](wav)
        func text(_ i: Int) -> String { String(decoding: b[i..<i + 4], as: UTF8.self) }
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count >= 12, text(0) == "RIFF", text(8) == "WAVE" else { throw NotSpeechWav(why: "The clip is not a WAV file.") }
        var i = 12
        var format: (tag: Int, channels: Int, rate: Int, bits: Int)?
        while i + 8 <= b.count {
            let id = text(i), n = u32(i + 4)
            if id == "fmt ", n >= 16, i + 24 <= b.count { format = (u16(i + 8), u16(i + 10), u32(i + 12), u16(i + 22)) }
            if id == "data" {
                guard let f = format, f.tag == 1, f.bits == 16, f.channels == 1, f.rate == 16000 else {
                    throw NotSpeechWav(why: "The clip is not 16 kHz mono 16-bit WAV.")
                }
                let start = i + 8, end = min(b.count, start + n)
                var out = [Float](); out.reserveCapacity((end - start) / 2)
                var k = start
                while k + 1 < end { out.append(Float(Int16(bitPattern: UInt16(b[k]) | UInt16(b[k + 1]) << 8)) / 32768); k += 2 }
                return out
            }
            i += 8 + n + (n & 1)
        }
        throw NotSpeechWav(why: "The clip has no sound in it.")
    }
}

/// One speech model shared by the person's talk key and the server's jobs: one transcription at a time, and the person's
/// own goes before any job that is waiting. A job already running is finished first (it takes a fraction of a second).
public actor SharedTranscriber {
    private let model: Transcriber
    private var busy = false
    private var person: [CheckedContinuation<Void, Never>] = []
    private var jobs: [CheckedContinuation<Void, Never>] = []

    public init(_ model: Transcriber) { self.model = model }

    /// For the talk key.
    public nonisolated var forPerson: Transcriber { Lane(owner: self, person: true) }
    /// For the server's jobs.
    public nonisolated var forJobs: Transcriber { Lane(owner: self, person: false) }

    /// How many are waiting for the model (tests).
    public var waiting: (person: Int, jobs: Int) { (person.count, jobs.count) }

    func transcribe(_ samples: [Float], person isPerson: Bool) async throws -> String {
        if busy {
            await withCheckedContinuation { c in if isPerson { person.append(c) } else { jobs.append(c) } }
        } else {
            busy = true
        }
        defer { handOn() }
        return try await model.transcribe(samples)
    }

    /// The model goes to the person if they wait, else to the next job, else it is free.
    private func handOn() {
        if !person.isEmpty { person.removeFirst().resume() } else if !jobs.isEmpty { jobs.removeFirst().resume() } else { busy = false }
    }

    struct Lane: Transcriber {
        let owner: SharedTranscriber
        let person: Bool
        func transcribe(_ samples: [Float]) async throws -> String { try await owner.transcribe(samples, person: person) }
    }
}

/// Asks the server for jobs and answers them, until its task is cancelled.
public actor SpeechWorker {
    public enum State: Equatable, Sendable {
        case starting
        /// The server answers and the worker takes its jobs.
        case on
        /// No state folder, key or certificate; the text says which.
        case notSetUp(String)
        case noServer
        case keyRefused
        case untrusted
        case problem(String)

        /// For the menu ("Speech for the server: …") and the headless status line.
        public var words: String {
            switch self {
            case .starting: return "starting"
            case .on: return "on"
            case .notSetUp(let why): return "not set up (\(why.hasSuffix(".") ? String(why.dropLast()) : why))"
            case .noServer: return "no server"
            case .keyRefused: return "key refused"
            case .untrusted: return "certificate refused"
            case .problem(let why): return why
            }
        }
    }

    public struct Timing: Sendable {
        /// How long one ask waits for a job (the server waits 30 s at most).
        public var wait: Int
        /// The pause before asking again when no server answers.
        public var retry: Double
        /// The pause when the key is refused or the certificate does not match: these need a person, so less often.
        public var slowRetry: Double
        public init(wait: Int = 25, retry: Double = 12, slowRetry: Double = 30) { self.wait = wait; self.retry = retry; self.slowRetry = slowRetry }
    }

    public private(set) var state: State = .starting
    /// How many jobs were answered, and how many of them with an error.
    public private(set) var answered = 0, failed = 0

    private let server: SpeechServer
    private let transcriber: Transcriber
    private let voice: TextToSpeech
    private let defaultVoice: String
    private let timing: Timing
    private let sleep: @Sendable (Double) async -> Void
    private let onState: @Sendable (State) -> Void

    public init(server: SpeechServer, transcriber: Transcriber, voice: TextToSpeech, defaultVoice: String = VoiceChoice.fallback,
                timing: Timing = Timing(),
                sleep: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) },
                onState: @escaping @Sendable (State) -> Void = { _ in }) {
        self.server = server; self.transcriber = transcriber; self.voice = voice; self.defaultVoice = defaultVoice
        self.timing = timing; self.sleep = sleep; self.onState = onState
    }

    public func run() async {
        while !Task.isCancelled {
            let pause = await step()
            if pause > 0, !Task.isCancelled { await sleep(pause) }
        }
    }

    /// One ask for work, and the answer when a job came. Returns how long to pause before the next ask.
    @discardableResult
    public func step() async -> Double {
        let job: SpeechJob?
        let asked = Date()
        // Until the server has answered, ask without waiting, so the state shows "on" as soon as it does.
        let wait = state == .on ? timing.wait : 0
        do { job = try await server.next(wait: wait) } catch { return trouble(error) }
        set(.on)
        guard let job else {
            // a server that answers at once with no job is not left to spin the loop
            return Date().timeIntervalSince(asked) < 1 ? 1 : 0
        }
        let answer = await self.answer(job)
        answered += 1
        if case .error = answer { failed += 1 }
        do { try await server.done(id: job.id, answer) } catch { return trouble(error) }
        return 0
    }

    /// What a job comes to. Never throws: a failure is an answer in words.
    public func answer(_ job: SpeechJob) async -> SpeechAnswer {
        do {
            switch job.kind {
            case .stt(let wav):
                let samples = try SpeechClip.samples(wav)
                return .text(try await transcriber.transcribe(samples).trimmingCharacters(in: .whitespacesAndNewlines))
            case .tts(let text, let asked):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return .error("There were no words to voice.") }
                let audio = try await voice.wav(words, voice: asked ?? defaultVoice)
                guard !audio.isEmpty else { return .error("The voice made no sound.") }
                return .audio(audio)
            case .unreadable(let why):
                return .error(why)
            }
        } catch {
            return .error(PlainError.sentence(PlainError.message(error)))
        }
    }

    private func trouble(_ error: Error) -> Double {
        switch error as? SpeechServerError {
        case .notSetUp(let why): set(.notSetUp(why)); return timing.retry
        case .unreachable, nil: set(.noServer); return timing.retry
        case .keyRefused: set(.keyRefused); return timing.slowRetry
        case .untrusted: set(.untrusted); return timing.slowRetry
        case .answered(let code): set(.problem("the server answered \(code)")); return timing.retry
        case .unreadable: set(.problem("the server's answer could not be read")); return timing.retry
        }
    }

    private func set(_ s: State) {
        guard s != state else { return }
        state = s
        onState(s)
    }
}

/// The helper's command line. With no `--speech-worker` it is the menu-bar app (any other arguments, such as the ones macOS
/// may add, are ignored). `HerdrVoiceHelper --speech-worker [--server-state <folder>]` runs only the speech worker.
public enum HelperCommandLine: Equatable {
    case app
    case speechWorker(serverState: String?)
    case wrong(String)

    public static let usage = "usage: HerdrVoiceHelper [--speech-worker [--server-state <folder>]]"

    public static func parse(_ args: [String]) -> HelperCommandLine {
        guard args.contains("--speech-worker") else { return .app }
        var state: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--speech-worker": break
            case "--server-state":
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { return .wrong("--server-state needs a folder. " + usage) }
                state = args[i + 1]; i += 1
            default: return .wrong("unknown argument \(args[i]). " + usage)
            }
            i += 1
        }
        return .speechWorker(serverState: state)
    }
}

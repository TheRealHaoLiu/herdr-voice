// The voice for the server's clients: Kokoro 82M (the ANE-v3 build) through FluidAudio, as the earlier Mac app voiced the
// server's lines. It makes WAV files (24 kHz mono 16-bit); it plays nothing on this Mac.
//
// Nothing is downloaded here. Kokoro is loaded only when its files are already in FluidAudio's cache folder
// (~/.cache/fluidaudio/Models), and a job is read only in a voice whose file is there; a voice that is not falls back to
// the server's default voice (VoiceChoice). The talk key does not use Kokoro (this Mac reads aloud in its own voice).
import FluidAudio
import Foundation
import HerdrVoiceHelperKit

actor KokoroVoice: TextToSpeech {
    enum State: Equatable { case notLoaded, loading, ready, failed(String) }
    private(set) var state: State = .notLoaded
    private var manager: KokoroAneManager?
    private var loading: Task<Void, Never>?
    private var substituted: Set<String> = []
    /// Called once for each voice that was asked for and is not on this Mac.
    private let note: @Sendable (String) -> Void

    init(note: @escaping @Sendable (String) -> Void = { _ in }) { self.note = note }

    // FluidAudio 0.18.3's pinned files for ANE-v3 English (KokoroAneV3Assets.revision); the package is pinned exactly.
    static let models = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".cache/fluidaudio/Models")
    static let root = models.appendingPathComponent("kokoro-82m-coreml/ANE-v3/6c0750dd02ef9d981fb82f147d784a3f171755ee/en")
    /// What loading reads. When one is missing FluidAudio would fetch it, so the voice is not loaded at all.
    static let needed = ["manifest.json", "vocab.json", "base-index-v3.json", "base", "fast", "voices/af_heart.bin"].map { root.appendingPathComponent($0) }
        + ["G2PEncoder.mlmodelc", "G2PDecoder.mlmodelc", "g2p_vocab.json", "us_lexicon_cache.json"].map { models.appendingPathComponent("kokoro/" + $0) }

    /// The voices whose files are on this Mac.
    static func voicesOnThisMac() -> Set<String> {
        var out: Set<String> = []
        for dir in [root, root.appendingPathComponent("voices")] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".bin") {
                out.insert(String(f.dropLast(4)))
            }
        }
        return out
    }

    func prepare() async {
        if manager != nil { return }
        if let loading { await loading.value; return }
        state = .loading
        let task = Task { await self.load() }
        loading = task
        await task.value
        loading = nil
    }

    private func load() async {
        let missing = Self.needed.filter { !FileManager.default.fileExists(atPath: $0.path) }
        guard missing.isEmpty else {
            state = .failed("the voice model is not on this Mac, and the helper does not download it")
            return
        }
        guard #available(macOS 15, *) else { state = .failed("the voice needs macOS 15 or later"); return }
        do {
            let k = KokoroAneManager(version: .v3)
            let first = VoiceChoice.pick(VoiceChoice.fallback, onThisMac: Self.voicesOnThisMac())
            try await k.initialize(preloadVoices: first.map { [$0] })
            manager = k
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func wav(_ text: String, voice asked: String) async throws -> Data {
        guard let manager else {
            if case .failed(let why) = state { throw VoiceError(message: "There is no voice on this Mac: \(why).") }
            throw VoiceError(message: "The voice is still loading.")
        }
        guard let voice = VoiceChoice.pick(asked, onThisMac: Self.voicesOnThisMac()) else {
            throw VoiceError(message: "No voice is on this Mac.")
        }
        if voice != asked, !substituted.contains(asked) { substituted.insert(asked); note("the voice \(asked) is not on this Mac; using \(voice)") }
        return try await manager.synthesize(text: text, voice: voice)
    }
}

struct VoiceError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

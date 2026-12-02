// Speech to text on this Mac: Parakeet TDT 0.6B v2 (English) through FluidAudio, as the phone app uses it. The model is
// downloaded the first time it is loaded, into FluidAudio's own cache folder, and then kept loaded. With `download: false`
// (the headless speech worker) a model that is not on this Mac is not fetched: loading fails and says so.
// One instance serves both the talk key and the server's jobs, through `SharedTranscriber`, which lets one run at a time.
import FluidAudio
import Foundation
import HerdrVoiceHelperKit

actor ParakeetTranscriber: Transcriber {
    static let version = AsrModelVersion.v2

    enum State: Equatable { case notLoaded, loading, ready, failed(String) }
    private(set) var state: State = .notLoaded
    private var asr: AsrManager?
    private var loading: Task<Void, Never>?
    private let download: Bool

    init(download: Bool = true) { self.download = download }

    /// Loads the model; a second caller waits for the same load.
    func prepare() async {
        if asr != nil { return }
        if let loading { await loading.value; return }
        state = .loading
        let task = Task { await self.load() }
        loading = task
        await task.value
        loading = nil
    }

    private func load() async {
        do {
            if !download, !AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: Self.version), version: Self.version) {
                state = .failed("the speech model is not on this Mac, and this mode does not download it")
                return
            }
            let models = try await AsrModels.downloadAndLoad(version: Self.version)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            asr = manager
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// For the server's jobs: waits while the model loads (starting the load if nothing has yet), so a clip that comes
    /// early is transcribed once the model is there. A load that failed is not tried again here; the job then fails in words.
    func readyForJobs() async {
        if case .failed = state { return }
        await prepare()
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        guard let asr else { throw SpeechModelError(state: state) }
        var audio = samples
        if audio.count < 16000 { audio += [Float](repeating: 0, count: 16000 - audio.count) }   // the model wants a second at least
        var decoder = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &decoder)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The server's jobs' way to the model: wait for it to be loaded, then take a turn on the shared model.
struct LoadedFirst: Transcriber {
    let model: ParakeetTranscriber
    let lane: Transcriber
    func transcribe(_ samples: [Float]) async throws -> String {
        await model.readyForJobs()
        return try await lane.transcribe(samples)
    }
}

struct SpeechModelError: LocalizedError {
    var state: ParakeetTranscriber.State
    var errorDescription: String? {
        switch state {
        case .failed(let why): return "The speech model could not be loaded: \(why)"
        default: return "The speech model is still loading."
        }
    }
}

// Plays the rendered voice's pieces (`RenderedVoice` in the Kit), one `AVAudioPlayer` per piece, from the WAV in memory.
// The speaker chosen in the settings window is used when it is connected (the player's `currentDevice`, the CoreAudio UID),
// else the system default output; the device is picked once per line, with the same rule and log words as `SystemVoice`.
// `pause()` pauses at once and `resume()` goes on from the same place. If a player stops by itself without reporting its
// end (a device gone in the middle of a piece, for example), a check every half second notices it after two seconds and
// the line goes on with the next piece, so a line never hangs.
import AVFoundation
import HerdrVoiceHelperKit

@MainActor
final class RenderedPiecePlayer: NSObject, PiecePlaying, AVAudioPlayerDelegate {
    var log: (String) -> Void = { _ in }
    private let store: SettingsStore
    private let devices: CoreAudioDevices
    /// The chosen speaker for this line; nil is the system default.
    private var device: AudioDevice?
    private var player: AVAudioPlayer?
    private var done: (@MainActor () -> Void)?
    private var paused = false
    private var check: Timer?
    private var stalls = 0

    init(store: SettingsStore, devices: CoreAudioDevices) {
        self.store = store; self.devices = devices
        super.init()
    }

    func beginLine() -> String {
        device = nil
        let use = AudioDeviceSetting.use(.speaker, store, devices)
        guard case .device(let d) = use else { return use.words.map { ", on \($0)" } ?? "" }
        guard devices.id(uid: d.uid, for: .speaker) != nil else {
            return ", on the system default (\(d.name) is chosen but not connected)"
        }
        device = d
        return ", on \(d.name) (chosen)"
    }

    func play(_ piece: RenderedPiece, done: @escaping @MainActor () -> Void) -> String? {
        stop()
        let p: AVAudioPlayer
        do { p = try AVAudioPlayer(data: piece.sound, fileTypeHint: AVFileType.wav.rawValue) } catch {
            return "the sound could not be opened: \(error.localizedDescription)"
        }
        if let d = device { p.currentDevice = d.uid }   // not read back: not tried with a real chosen speaker
        p.delegate = self
        p.prepareToPlay()
        guard p.play() else { p.delegate = nil; return "the player did not start" }
        player = p; self.done = done; paused = false; stalls = 0
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(t, forMode: .common)   // also while a menu is open
        check = t
        return nil
    }

    func pause() {
        guard let p = player, !paused else { return }
        p.pause()
        paused = true
    }

    func resume() {
        guard let p = player, paused else { return }
        paused = false; stalls = 0
        if !p.play() {
            log("voice: a piece did not go on after a pause; going on with the next piece")
            ended()
        }
    }

    func stop() {
        check?.invalidate(); check = nil
        if let p = player { p.delegate = nil; p.stop() }
        player = nil; done = nil; paused = false; stalls = 0
    }

    var played: Double { player?.currentTime ?? 0 }

    private func ended() {
        let d = done
        stop()
        d?()
    }

    /// A player that is neither paused nor playing for two seconds has stopped without reporting its end.
    private func look() {
        guard let p = player, !paused else { stalls = 0; return }
        if p.isPlaying { stalls = 0; return }
        stalls += 1
        guard stalls >= 4 else { return }
        log("voice: a piece stopped by itself at \(String(format: "%.2f", p.currentTime)) s of "
            + "\(String(format: "%.2f", p.duration)) s; going on with the next piece")
        ended()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(p)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == id else { return }
            if !flag { self.log("voice: a piece did not play to its end (the player said so)") }
            self.ended()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(p)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == id else { return }
            self.log("voice: a piece could not be decoded; going on with the next piece")
            self.ended()
        }
    }
}

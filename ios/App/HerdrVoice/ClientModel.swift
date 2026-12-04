import SwiftUI
import AVFoundation
import HerdrVoiceCore

// The app's second mode: a client of a herdr-voice server (../server), as its web page and the Android app's client
// mode are. The server lists the agents, says which lines this device reads aloud, transcribes what is said and judges
// it; the phone records, plays and shows. It follows the Android app's `ClientModel.kt`. The microphone, the audio
// session (`KeepAlive`) and the hearing model for the words shown while talking are the app's own, shared with the
// standalone mode: only one mode runs at a time.

/// How the app reaches its agents.
enum AppMode: String, CaseIterable, Identifiable {
    /// SSH to each machine, speech on this phone.
    case standalone
    /// Through a herdr-voice server, like its web page.
    case client
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standalone: return "By itself"
        case .client: return "Through a server"
        }
    }
    var detail: String {
        switch self {
        case .standalone: return "SSH to each machine; speech is turned into text on this phone."
        case .client: return "A herdr-voice server lists the agents and hears what you say, like its web page."
        }
    }
}

/// The client mode's settings, on the phone. No secrets: the pairing is in the Keychain (`PairedServerStore`).
enum ClientStore {
    private static let d = UserDefaults.standard
    static var mode: AppMode {
        get { AppMode(rawValue: d.string(forKey: "mode") ?? "") ?? .standalone }
        set { d.set(newValue.rawValue, forKey: "mode") }
    }
    /// Nothing is read aloud; the server is told, so the lines stay unheard.
    static var muted: Bool { get { d.bool(forKey: "clientMuted") } set { d.set(newValue, forKey: "clientMuted") } }
    static var announcements: Bool { get { d.object(forKey: "clientAnnouncements") as? Bool ?? true } set { d.set(newValue, forKey: "clientAnnouncements") } }
    /// The server's voice (when it has a speech worker), else the phone's own.
    static var serverVoice: Bool { get { d.object(forKey: "clientServerVoice") as? Bool ?? true } set { d.set(newValue, forKey: "clientServerVoice") } }
}

/// A line of the open thread, as shown.
struct ClientLine: Identifiable, Equatable {
    var seq: Int64
    var who: String
    var text: String
    var deviceName: String?
    var id: Int64 { seq }
}

enum ClientPhase: Equatable { case idle, recording(locked: Bool), hearing, sending }

enum PairingState: Equatable { case idle, asking, waiting, failed(String) }

/// Plays the server's voice for a line (a WAV), and says how far it got.
private final class ClipPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var finished: () -> Void = {}
    var busy: Bool { player != nil }
    /// How much of the clip was played, 0 to 1.
    var fraction: Double { guard let p = player, p.duration > 0 else { return 0 }; return min(1, p.currentTime / p.duration) }

    func play(_ wav: Data) -> Bool {
        guard let p = try? AVAudioPlayer(data: wav) else { return false }
        p.delegate = self
        player = p
        if !p.play() { player = nil; return false }
        return true
    }

    func stop() {
        guard let p = player else { return }
        player = nil
        p.stop()
        finished()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor in
            guard p === self.player else { return }
            self.player = nil
            self.finished()
        }
    }
}

@MainActor
final class ClientModel: ObservableObject {
    static let shared = ClientModel()

    @Published private(set) var server: String?
    @Published private(set) var status = "Not paired with a server yet."
    @Published private(set) var online = false
    @Published private(set) var sessions: [ServerSession] = []
    @Published private(set) var pinnedHere = false
    @Published private(set) var openThread: String?
    @Published private(set) var lines: [ClientLine] = []
    @Published private(set) var ask: ServerAsk?
    @Published private(set) var speakerInfo: ServerSpeaker?
    @Published private(set) var phase = ClientPhase.idle
    @Published private(set) var liveWords = ""
    /// The line being read: its thread and number.
    @Published private(set) var reading: (address: String, seq: Int64)?
    @Published private(set) var canSendNow: Set<String> = []
    @Published private(set) var notice: String?
    /// An announcement in a thread that is not open.
    @Published var banner: ServerStreamItem?
    @Published private(set) var pairing = PairingState.idle
    @Published var muted = ClientStore.muted
    @Published var announcements = ClientStore.announcements
    @Published var serverVoice = ClientStore.serverVoice
    /// Where the client's screens are (the open thread on top), kept here so a debug script can drive it.
    @Published var path: [String] = []
    @Published var showSettings = false

    private let store = PairedServerStore()
    private var api: VoiceServerAPI?
    private var runTask: Task<Void, Never>?
    private var pairTask: Task<Void, Never>?
    private var started = false
    /// Lines the server handed over to be read aloud, in its order.
    private var waiting: [ServerStreamItem] = []
    private var playing: ServerStreamItem?
    private var again: ServerStreamItem?
    /// The server's voice of lines it sent lately, to play one again; the oldest go when they add up to much.
    private var voices: [(key: String, audio: String)] = []
    private var heardTail: String?
    /// The newest line of each thread handed over to be read here.
    private var handedUpTo: [String: Int64] = [:]
    private var liveTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var readingOff: Task<Void, Never>?
    private let player = ClipPlayer()
    private let speaker = Speaker()

    private var app: AppModel { AppModel.shared }
    private var keepAlive: KeepAlive { app.keepAlive }
    private var recorder: Recorder { app.recorder }

    private init() {
        player.finished = { [weak self] in self?.lineDone() }
        speaker.log = { hvLog($0) }
        speaker.finished = { [weak self] in self?.lineDone() }
    }

    var busy: Bool { phase != .idle || playing != nil || !waiting.isEmpty }

    // MARK: starting and pairing

    func start() {
        guard !started else { return }
        started = true
        if let p = store.load() { connect(p) } else { server = nil; status = "Not paired with a server yet." }
    }

    /// The app leaves this mode: the voice stops and the server is told this device no longer listens there.
    func shutdown() {
        guard started else { return }
        started = false
        runTask?.cancel(); runTask = nil
        pairTask?.cancel(); pairTask = nil
        liveTask?.cancel(); liveTask = nil
        if case .recording = phase { _ = recorder.stop(then: keepAlive.queue); keepAlive.setRecording(false) }
        phase = .idle; liveWords = ""
        hush()
        if let a = api { Task { await a.leave() } }
        api = nil; online = false; sessions = []; openThread = nil; lines = []; ask = nil; banner = nil
        hvLog("client: left the server")
    }

    /// Trades a pairing link's one-time code for this device's key and connects. The Mac asks its person first.
    func pair(_ link: String) {
        pairTask?.cancel()
        pairing = .asking
        pairTask = Task {
            do {
                let p = try await ServerPairing.pair(link, deviceName: app.deviceName) { Task { @MainActor in
                    if self.pairing == .asking { self.pairing = .waiting }
                } }
                try store.save(p)
                hvLog("client: paired with the server")
                pairing = .idle
                connect(p)
            } catch is CancellationError {
                pairing = .idle
            } catch {
                hvLog("client: pairing failed: \(plain(error))")
                pairing = .failed(plain(error))
            }
        }
    }

    func cancelPairing() { pairTask?.cancel(); pairTask = nil; pairing = .idle }

    /// Forgets the server: this device has to pair again.
    func forget() {
        if let a = api { Task { await a.leave() } }
        runTask?.cancel(); runTask = nil
        api = nil; store.forget(); server = nil; online = false; sessions = []; openThread = nil; lines = []; ask = nil
        status = "Not paired with a server yet."
        hush()
    }

    private func connect(_ p: PairedServer) {
        runTask?.cancel()
        // A server that is being replaced by another is told; for the same server the old calls just end.
        if let old = api { if old.server != p.server.trimmingCharacters(in: ["/"]) { Task { await old.leave() } } else { old.close() } }
        server = URL(string: p.server)?.host ?? p.server
        do { api = try VoiceServerAPI(p, deviceId: Store.deviceId, deviceName: app.deviceName) }
        catch { status = plain(error); api = nil; return }
        guard started, let api else { return }
        runTask = Task { await run(api) }
    }

    private func streamOnce(_ api: VoiceServerAPI, after: Int64, wait: Int) async throws -> ServerStream {
        try await api.stream(after: after, waitSeconds: wait, announcements: announcements, audio: serverVoice, muted: muted)
    }

    private func run(_ api: VoiceServerAPI) async {
        let host = server ?? api.server
        var backoff = 2.0
        while !Task.isCancelled {
            online = false
            do {
                status = "Connecting to the voice server at \(host)…"
                try await refreshSessions(api)
                var after = try await streamOnce(api, after: -1, wait: 0).last
                var epoch: Int64 = 0
                online = true
                status = "Connected to the voice server at \(host)."
                hvLog("client: connected to the server")
                backoff = 2
                if let o = openThread { try? await reopen(api, o) }
                let poller = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        try? await self?.refreshSessions(api)
                    }
                }
                defer { poller.cancel() }
                var failures = 0
                while !Task.isCancelled {
                    let r: ServerStream
                    do { r = try await streamOnce(api, after: after, wait: 25) }
                    catch VoiceServerError.unreachable {
                        failures += 1
                        if failures >= 3 || Task.isCancelled { throw VoiceServerError.unreachable }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }
                    failures = 0
                    guard !Task.isCancelled, api === self.api else { return }
                    if epoch != 0 && r.epoch != epoch {
                        // The server was restarted: its numbering began again, and it forgot which thread is open here.
                        hvLog("client: the server restarted")
                        epoch = r.epoch
                        after = try await streamOnce(api, after: -1, wait: 0).last
                        if let o = openThread { try? await reopen(api, o) }
                        continue
                    }
                    epoch = r.epoch
                    for item in r.items { take(item) }
                    after = r.last
                    if !r.items.isEmpty { pump() }
                }
            } catch VoiceServerError.badKey(let said) {
                online = false; status = said; return
            } catch VoiceServerError.certificate {
                online = false; status = VoiceServerError.certificate.localizedDescription; return
            } catch {
                if Task.isCancelled { return }
                hvLog("client: \(plain(error))")
                online = false; status = "\(plain(error)) Trying again…"
            }
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
            backoff = min(backoff * 2, 30)
        }
    }

    private func refreshSessions(_ api: VoiceServerAPI) async throws {
        let list = try await api.sessions()
        sessions = list.sessions
        pinnedHere = list.pin.mine
        canSendNow = canSendNow.filter { w in sessions.contains { $0.address == w && $0.status == "working" && $0.canNow } }
        guard let id = openThread else { return }
        if sessions.first(where: { $0.address == id })?.status == "blocked" {
            if ask == nil { ask = try? await api.screen(id).ask }
        } else { ask = nil }
    }

    /// One thing from the stream: shown when it belongs to the open thread, queued when this device is to read it.
    private func take(_ item: ServerStreamItem) {
        if item.address == openThread { keepLine(ClientLine(seq: item.seq, who: item.who, text: item.text, deviceName: item.deviceName)) }
        if item.kind == "announcement" && item.address != openThread { banner = item }
        if let a = item.audio {
            let k = "\(item.address)#\(item.seq)"
            voices.removeAll { $0.key == k }
            voices.append((k, a))
            while voices.count > 1 && voices.reduce(0, { $0 + $1.audio.count }) > 16_000_000 { voices.removeFirst() }
        }
        // Muted, the line is only shown (the server is told of the mute and sends it with `play` false).
        guard item.play, !muted else { return }
        // A line can come twice: a thread opened again right after a line was handed over (the server's heard mark not yet
        // written) hands it over once more. A line of a thread is read once; hearing it again is the person's tap.
        if item.seq <= handedUpTo[item.address] ?? -1 {
            hvLog("client: line \(item.seq) came again; it was already read")
            return
        }
        handedUpTo[item.address] = item.seq
        waiting.append(item)
        hvLog("client: to read: line \(item.seq)\(item.audio != nil ? " (with the server's voice)" : "")")
    }

    private func keepLine(_ l: ClientLine) {
        if let i = lines.firstIndex(where: { $0.seq == l.seq }) { lines[i] = l; return }
        lines.append(l)
        if let last = lines.dropLast().last, last.seq > l.seq { lines.sort { $0.seq < $1.seq } }
    }

    // MARK: reading aloud

    private func pump() {
        guard phase == .idle, playing == nil else { return }
        let item: ServerStreamItem
        if let a = again { again = nil; item = a } else if !waiting.isEmpty { item = waiting.removeFirst() } else { return }
        playing = item
        reading = (item.address, item.seq)
        readingOff?.cancel()
        keepAlive.engage()
        keepAlive.touch()
        keepAlive.setReading(true) { [weak self] in self?.begin(item) }
    }

    private func begin(_ item: ServerStreamItem) {
        guard let p = playing, p.address == item.address, p.seq == item.seq, p.id == item.id else { return }
        if serverVoice, let a = item.audio, let wav = Data(base64Encoded: a), player.play(wav) { return }
        let words = item.say.isEmpty ? item.text : item.say
        speaker.read(SpeakPart.parts(of: words), line: words)
    }

    private func lineDone() {
        playing = nil; reading = nil
        keepAlive.touch()
        pump()
        if playing == nil {
            readingOff?.cancel()
            readingOff = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard let self, !Task.isCancelled, self.playing == nil else { return }
                self.keepAlive.setReading(false)
            }
        }
    }

    /// What of the line being read has been heard, for the agent: its last words.
    private func heardOfPlaying() -> String? {
        guard let p = playing else { return nil }
        let words = p.say.isEmpty ? p.text : p.say
        if player.busy {
            let all = words.split(whereSeparator: \.isWhitespace)
            let n = Int((Double(all.count) * player.fraction).rounded(.down))
            return Interruption.tail(ofHeard: all.prefix(n).joined(separator: " "))
        }
        return speaker.progress.flatMap { Interruption.tail(ofHeard: $0.heardText) }
    }

    private func stopVoice() {
        if player.busy { player.stop() } else if speaker.busy { speaker.stop() }
    }

    /// The voice stops and what waited is dropped.
    func hush() {
        again = nil; waiting = []
        stopVoice()
    }

    /// The line being read is skipped; the next one follows.
    func skip() { stopVoice() }

    /// A line is heard again: with the server's voice when this phone still has it, else with the phone's own.
    func replay(_ line: ClientLine) {
        guard let id = openThread, phase == .idle else { return }
        let kept = voices.last { $0.key == "\(id)#\(line.seq)" }?.audio
        again = ServerStreamItem(id: -1, kind: "progress", address: id, seq: line.seq, text: line.text, play: true, say: line.text, audio: kept)
        if playing != nil { stopVoice() } else { pump() }
    }

    // MARK: settings

    /// Mute: the voice stops and the server is told at once, so the lines that come next stay unheard. Unmuted, the
    /// open thread is opened again, which reads what waited.
    func setMuted(_ on: Bool) {
        muted = on; ClientStore.muted = on
        if on { hush() }
        guard let a = api else { return }
        Task {
            _ = try? await streamOnce(a, after: -1, wait: 0)
            if !on, let o = openThread { try? await reopen(a, o) }
        }
    }

    func setAnnouncements(_ on: Bool) { announcements = on; ClientStore.announcements = on }
    func setServerVoice(_ on: Bool) { serverVoice = on; ClientStore.serverVoice = on }

    func setPinned(_ on: Bool) {
        guard let a = api else { return tell("Not paired with a server.") }
        Task {
            do { pinnedHere = try await a.pin(on).mine } catch { failed(error, a) }
            if let id = openThread { speakerInfo = try? await a.history(id).speaker }
        }
    }

    // MARK: threads

    func session(_ id: String) -> ServerSession? { sessions.first { $0.address == id } }

    func open(_ id: String) {
        let old = openThread
        openThread = id
        if old != id {
            lines = []; ask = nil; speakerInfo = nil
            // The old thread's voice stops; an announcement that waits is still read.
            waiting.removeAll { $0.address == old && $0.kind == "progress" }
            if let p = playing, p.address == old, p.kind == "progress" { stopVoice() }
        }
        if banner?.address == id { banner = nil }
        guard let a = api else { return }
        Task {
            do { try await reopen(a, id) } catch { failed(error, a) }
            pump()
        }
    }

    /// Tells the server this thread is the open one and takes its record. What this phone is to read now comes on the stream.
    private func reopen(_ api: VoiceServerAPI, _ id: String) async throws {
        let h = try await api.history(id)
        guard openThread == id else { return }
        for i in h.items { keepLine(ClientLine(seq: i.seq, who: i.who, text: i.text, deviceName: i.deviceName)) }
        speakerInfo = h.speaker
        try await refreshSessions(api)
    }

    /// Where the open thread's replies are read.
    var whereRead: String {
        guard openThread != nil, let s = speakerInfo else { return "" }
        if s.mine { return s.pinned ? "Replies are read here (pinned)" : "Replies are read here" }
        if let n = s.name { return "Replies are read on \(n)" + (s.pinned ? " (pinned)" : "") }
        return "Replies are read on the device you next talk from"
    }

    func stopAgent() {
        guard let id = openThread, let a = api else { return tell("Not connected to the server, so nothing was stopped.") }
        Task {
            do { let r = try await a.stop(id); if !r.stopped { tell(r.error ?? "The agent did not stop.") } }
            catch { failed(error, a) }
            try? await refreshSessions(a)
        }
    }

    func sendNow() {
        guard let id = openThread, let a = api else { return tell("Not connected to the server.") }
        Task {
            do { let r = try await a.now(id); if !r.sent { tell(r.error ?? "The agent did not take it.") }; canSendNow.remove(id) }
            catch { failed(error, a) }
        }
    }

    /// Answers the open thread's permission request, naming the request the person was shown.
    func answer(allow: Bool) {
        guard let id = openThread, let asked = ask, let a = api else { return }
        Task {
            do {
                let r = try await a.answer(id, allow: allow, what: asked.what)
                if let e = r.error { tell(e) }
                ask = r.answered ? nil : (r.ask ?? ask)
                try? await refreshSessions(a)
            } catch { failed(error, a) }
        }
    }

    /// What the server gives of the agent's screen: what it wrote since the last message.
    func screen() async throws -> String {
        guard let id = openThread, let a = api else { throw VoiceServerError.said("Not paired with a server.") }
        return try await a.screen(id).screen.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Typed words to the open thread.
    func sendTyped(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let id = openThread, let a = api else { return }
        Task { await deliver(words, spoken: false, to: id, api: a) }
    }

    // MARK: talking

    func talkDown() {
        guard phase == .idle else { return }
        guard openThread != nil else { return tell("Open a thread first: that is who you talk to.") }
        guard api != nil, online else { return tell("Not connected to the server.") }
        switch AVAudioApplication.shared.recordPermission {
        case .granted: beginRecording(locked: false)
        case .undetermined:
            Task { if await AVAudioApplication.requestRecordPermission() { tell("The microphone is on now. Hold the button again to talk.") } else { denied() } }
        default: denied()
        }
    }

    private func denied() { tell("Microphone access is off for Herdr Voice (Settings, Privacy, Microphone).") }

    private func beginRecording(locked: Bool) {
        // Talking over a reply stops it, and the agent is told how far it was heard.
        heardTail = heardOfPlaying()
        if playing != nil { stopVoice() }
        phase = .recording(locked: locked)
        liveWords = ""
        keepAlive.engage()
        recorder.touchedAt = ProcessInfo.processInfo.systemUptime
        let r = recorder
        keepAlive.setRecording(true, onQueue: { try r.start() }) { [weak self] error in
            guard let self else { return }
            if let error {
                self.phase = .idle; self.keepAlive.setRecording(false)
                self.tell(plain(error))
                return
            }
            guard case .recording = self.phase else {   // let go before the microphone was up
                _ = self.recorder.stop(then: self.keepAlive.queue); self.keepAlive.setRecording(false)
                return
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.liveTask = Task { await self.showWordsWhileTalking() }
        }
    }

    /// A short touch: keep recording until Send or Cancel.
    func lock() { if case .recording = phase { phase = .recording(locked: true) } }

    /// The words so far, made on this phone when its hearing model is loaded. Only for showing: what is sent is what the server hears.
    private func showWordsWhileTalking() async {
        guard app.hearing == .ready else { return }
        while !Task.isCancelled, case .recording = phase {
            let seconds = Double(recorder.soFar.count) / Recorder.rate
            try? await Task.sleep(nanoseconds: UInt64(max(0.7, seconds / 5) * 1e9))
            guard !Task.isCancelled, case .recording = phase else { return }
            let clip = recorder.soFar
            guard clip.count > 8000 else { continue }
            if let words = try? await LocalSpeech.shared.transcribe(clip), !Task.isCancelled, case .recording = phase { liveWords = words }
        }
    }

    /// The clip goes to the server, which turns it into words and judges them; the words then go to the open thread.
    func talkUp() {
        guard case .recording = phase else { return }
        let live = liveTask; liveTask = nil; live?.cancel()
        let clip = recorder.stop(then: keepAlive.queue)
        keepAlive.setRecording(false)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let id = openThread, let a = api else { phase = .idle; return tell("Not connected, so nothing was sent.") }
        guard clip.count > Int(0.4 * Recorder.rate) else {
            phase = .idle; liveWords = ""; heardTail = nil; pump()
            return tell("Too short. Hold the button while you talk, or tap it to keep listening.")
        }
        phase = .hearing
        Task {
            await live?.value
            do {
                let heard = try await a.hear(ServerWav.encode(clip), address: id)
                hvLog("client: heard \(String(format: "%.1f", Double(clip.count) / Recorder.rate)) s")
                if heard.error != nil || heard.heard.trimmingCharacters(in: .whitespaces).isEmpty {
                    tell(heard.error ?? "I didn't catch anything.")
                } else {
                    liveWords = heard.heard
                    await deliver(heard.heard, spoken: true, to: id, api: a)
                }
            } catch { failed(error, a) }
            heardTail = nil; liveWords = ""; phase = .idle
            pump()
        }
    }

    private func deliver(_ words: String, spoken: Bool, to id: String, api a: VoiceServerAPI) async {
        phase = .sending
        // Sending drops what still waited of this thread; the line that was cut off is told by its last words.
        waiting.removeAll { $0.address == id }
        do {
            let r = try await a.say(id, text: words, spoken: spoken, interrupted: heardTail)
            if r.steered { canSendNow.insert(id) }
            if let t = r.error ?? r.note { tell(t) }
            if r.ask != nil { ask = r.ask }
            try? await reopen(a, id)
        } catch { failed(error, a) }
        if phase == .sending { phase = .idle }
    }

    func talkCancel() {
        guard case .recording = phase else { return }
        liveTask?.cancel(); liveTask = nil
        _ = recorder.stop(then: keepAlive.queue)
        keepAlive.setRecording(false)
        liveWords = ""; heardTail = nil; phase = .idle
        pump()
    }

    // MARK: the screen

    func tell(_ text: String) {
        hvLog("client: notice: \(text)")
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func dismissNotice() { notice = nil; noticeTask?.cancel() }

    /// A call failed: said on screen, unless the server it went to has been replaced or left meanwhile.
    private func failed(_ error: Error, _ a: VoiceServerAPI) {
        guard a === api else { return }
        tell(plain(error))
    }
}

/// Moving between the two modes: the one in use stops, the other starts.
@MainActor
enum ModeSwitch {
    static func set(_ mode: AppMode) {
        guard mode != AppModel.shared.mode else { return }
        hvLog("mode: \(mode.rawValue)")
        Nav.shared.path = []; ClientModel.shared.path = []
        ClientStore.mode = mode
        AppModel.shared.mode = mode
        switch mode {
        case .client:
            AppModel.shared.suspendMachines()
            ClientModel.shared.start()
        case .standalone:
            ClientModel.shared.shutdown()
            AppModel.shared.resumeMachines()
        }
    }
}

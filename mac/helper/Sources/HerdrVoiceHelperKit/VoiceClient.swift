import Foundation
import HerdrVoiceCore

/// The Mac client's flow: a press of the talk key becomes a message to the agent focused in Herdr, and agent lines become
/// speech. It holds no rules of its own. Which lines are read and in what order, the heard marks, the pin, the note of an
/// interrupted reply, the phantom guard and the two phrases are the Core's (`SpeakingRules`, `SpeechQueue`, `UnheardCount`,
/// `SpeakerRule`, `Interruption`, `VoiceMessageOutcome`); the tag, the notes in it, tidying, the record and the standing
/// instruction are `hear`'s. What is here is the wiring, and the few pieces of glue the phone keeps in its app code
/// (marked "glue" below; README.md lists them as candidates for the shared code).
@MainActor
public final class VoiceClient {
    public struct Settings: Sendable, Equatable {
        /// The phrase for yes (nil: the Core's default). Must be the one the hosts' `config` holds.
        public var yesPhrase: String?
        /// The phrase that stops the agent (nil: the Core's default).
        public var stopPhrase: String?
        /// The phantom guard of "Saying yes".
        public var phantomGuard: Bool
        /// The name other devices see for this one in the note.
        public var deviceName: String
        public init(yesPhrase: String? = nil, stopPhrase: String? = nil, phantomGuard: Bool = true, deviceName: String = "Mac") {
            self.yesPhrase = yesPhrase; self.stopPhrase = stopPhrase; self.phantomGuard = phantomGuard; self.deviceName = deviceName
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle
        /// The key is down; the microphone is being started.
        case starting
        case recording
        /// The recording is being transcribed and acted on.
        case hearing
    }

    /// What became of one press of the talk key.
    public enum TalkResult: Equatable, Sendable {
        /// Nothing to act on (the key went up before anything was recorded, or the press was already dealt with).
        case none
        case noAgent(FocusResult)
        case tooShort
        case nothingHeard
        case dropped(VoiceGuard.Reason)
        /// The stop phrase: the turn was asked to stop and no text was sent.
        case stop(HeadsetOutcome)
        /// `hear` sent the message (or entered it).
        case sent(HearReply)
        /// `hear` refused it; its reply says why.
        case refused(HearReply)
        case failed(String)
    }

    public nonisolated let deviceId: String
    public let settings: Settings
    public private(set) var phase: Phase = .idle
    public private(set) var rules: SpeakingState
    /// The last thing the helper told the person (also shown in its menu).
    public private(set) var lastNotice: String?
    /// Called after anything the menu shows has changed.
    public var onChange: (() -> Void)?

    private let hosts: HostDirectory
    private let focus: FocusSource
    private let mic: Microphone
    private let transcriber: Transcriber
    private let voice: VoiceOutput

    private struct ThreadInfo { var address: TerminalAddress; var name: String? }
    private struct LineMeta { var address: TerminalAddress; var seq: Int; var announcement: Bool }

    private var threads: [String: ThreadInfo] = [:]
    private var records: [String: [RecordLine]] = [:]
    /// The note of each machine as last read or written; "" is this Mac.
    private var notes: [String: VoiceNote] = [:]
    private var queue = SpeechQueue()
    private var playing: SpeechQueue.Item?
    private var meta: [String: LineMeta] = [:]
    private var queuedUpTo: [String: Int] = [:]
    /// Lines of other threads already looked at for announcements.
    private var announcedUpTo: [String: Int] = [:]
    private var notices: [String] = []
    private var noticePlaying = false
    private var suppressPump = false
    private var holding = false
    private var focusTask: Task<FocusResult, Never>?
    private var polling = false
    private var background: [Task<Void, Never>] = []

    public init(deviceId: String, settings: Settings = Settings(), hosts: HostDirectory, focus: FocusSource,
                microphone: Microphone, transcriber: Transcriber, voice: VoiceOutput, muted: Bool = false) {
        self.deviceId = deviceId; self.settings = settings; self.hosts = hosts; self.focus = focus
        self.mic = microphone; self.transcriber = transcriber; self.voice = voice
        self.rules = SpeakingState(muted: muted)
        voice.onFinish = { [weak self] in self?.voiceFinished() }
    }

    // MARK: - state the menu shows

    public var muted: Bool { rules.muted }
    /// This Mac is the pinned device (as this Mac's own note says).
    public var isPinned: Bool { notes[""]?.pin?.device == deviceId }
    public var speakingThread: String? { rules.speakingThread }

    /// How many agent lines of a thread are unheard (the Core's rule), from what the helper last read.
    public func unheardCount(_ address: TerminalAddress) -> Int {
        let key = address.description
        return UnheardCount.count(lines: records[key] ?? [], heard: notes[address.machine ?? ""]?.marks(address.terminal)?.heard)
    }

    /// Waits for the note and host writes started in the background (heard marks). For tests and for quitting.
    public func settle() async {
        while !background.isEmpty {
            let all = background; background = []
            for t in all { await t.value }
        }
    }

    // MARK: - starting, polling

    /// Announces this device in this Mac's note and finds the threads recorded here.
    public func start() async {
        await heartbeat()
        await discoverThreads()
        await refreshNotes()
    }

    /// Keeps this device's `seen` time fresh in the note of every machine it knows, so the speaker rule finds it online.
    public func heartbeat() async {
        let (id, name, now) = (deviceId, settings.deviceName, nowMs())
        for m in knownMachines() {
            if let n = try? await hosts.notes(m).update({ $0.touchDevice(id, name: name, now: now) }) { notes[m ?? ""] = n }
        }
        onChange?()
    }

    /// Threads with a record on this Mac. Their announcements are read even when another thread is speaking.
    public func discoverThreads() async {
        guard let ids = try? await hosts.host(nil).threadIds() else { return }
        for id in ids {
            guard let a = TerminalAddress(machine: nil, terminal: id), threads[a.description] == nil else { continue }
            threads[a.description] = ThreadInfo(address: a, name: nil)
            if let agent = await focus.describe(a) { threads[a.description]?.name = agent.name }
        }
    }

    public func refreshNotes() async {
        for m in knownMachines() {
            if let n = try? await hosts.notes(m).read() { notes[m ?? ""] = n }
        }
        onChange?()
    }

    /// Reads the records (the speaking thread's only, unless `all`) and reads aloud what the rules say to read.
    public func poll(all: Bool = true) async {
        guard !polling else { return }
        polling = true; defer { polling = false }
        let keys = all ? Array(threads.keys) : [rules.speakingThread].compactMap { $0 }
        for k in keys.sorted() { await refreshRecord(k) }
        speakPending()
    }

    private func knownMachines() -> [String?] {
        var out: [String?] = [nil]
        for m in Set(threads.values.compactMap(\.address.machine)).sorted() { out.append(m) }
        return out
    }

    private func refreshRecord(_ key: String) async {
        guard let info = threads[key] else { return }
        guard let fresh = try? await hosts.host(info.address.machine).record(terminal: info.address.terminal, after: 0) else { return }
        let old = records[key]
        records[key] = fresh
        // glue (the phone's AppModel.refreshRecords): what is in a record at first sight is not news, so an old
        // announcement is never read out as if it had just come
        if old == nil { announcedUpTo[key] = max(announcedUpTo[key] ?? 0, fresh.last?.seq ?? 0) }
    }

    private func remember(_ a: FocusedAgent) {
        let key = a.address.description
        if threads[key] == nil { threads[key] = ThreadInfo(address: a.address, name: a.name) }
        else if let n = a.name { threads[key]?.name = n }
    }

    // MARK: - which thread speaks

    /// The thread becomes the speaking thread (talking to an agent does this). The old speaking thread's voice stops at once
    /// and its lines stay unheard; this thread's unheard lines are read.
    public func open(_ address: TerminalAddress) {
        if threads[address.description] == nil { threads[address.description] = ThreadInfo(address: address, name: nil) }
        makeSpeaking(address.description)
        speakPending()
    }

    private func makeSpeaking(_ key: String) {
        let before = rules.speakingThread
        if let old = rules.open(key) {
            queue.stop(thread: old)
            queuedUpTo[old] = nil
            if playing?.thread == old { stopVoice() }
        }
        if before != key { queuedUpTo[key] = nil }
        onChange?()
    }

    public func setMuted(_ on: Bool) {
        guard on != rules.muted else { return }
        let toRead = rules.setMuted(on)
        if on {
            queue.stopAll(); notices.removeAll(); stopVoice()
            queuedUpTo = [:]   // what was waiting stays unheard and is read when mute ends
        } else if toRead != nil {
            speakPending()
        }
        onChange?()
    }

    /// Pins this device (or releases the pin) on every machine it knows. A newer pin wins everywhere (`PinRule`).
    public func setPinned(_ on: Bool) async {
        let pin = Pin(device: on ? deviceId : nil, at: nowMs())
        for m in knownMachines() {
            if let n = try? await hosts.notes(m).update({ $0.pin = pin }) { notes[m ?? ""] = n }
        }
        onChange?()
        speakPending()
    }

    /// glue (the phone's PinSync.reconcile, for one machine): a machine first talked to gets the newest pin this device
    /// knows, so the speaker rule there agrees with the one here.
    private func reconcilePin(_ machine: String) async {
        let access = hosts.notes(machine)
        guard let theirs = try? await access.read() else { return }
        notes[machine] = theirs
        let pins = notes.values.map(\.pin)
        guard let winner = PinRule.newest(pins), winner != theirs.pin else { return }
        if let n = try? await access.update({ $0.pin = winner }) { notes[machine] = n }
    }

    // MARK: - reading aloud

    /// The Core's rules applied to what is in the records: the speaking thread's new lines in order, an announcement in any
    /// thread next, and only when this device is the one that speaks (glue: the loop is the phone's AppModel.speakPending).
    func speakPending() {
        let nowSeconds = Int64(Date().timeIntervalSince1970)
        for key in threads.keys.sorted() {
            guard let info = threads[key] else { continue }
            let note = notes[info.address.machine ?? ""] ?? VoiceNote()
            let isSpeaking = key == rules.speakingThread
            let lines = records[key] ?? []
            let heard = note.marks(info.address.terminal)?.heard ?? 0
            let floor = isSpeaking ? max(heard, queuedUpTo[key] ?? 0) : max(heard, announcedUpTo[key] ?? 0)
            let speaksHere = SpeakerRule.shouldSpeak(me: deviceId, pin: note.pin, marks: note.marks(info.address.terminal),
                                                     devices: note.devices, now: nowMs())
            for l in UnheardCount.unheard(lines: lines, heard: floor) {
                let announce = l.who == .announce
                guard isSpeaking || announce else { continue }
                // an old announcement (the helper was away) is not news
                if !isSpeaking && nowSeconds - l.at > 120 { announcedUpTo[key] = l.seq; continue }
                let arriving = ArrivingLine(thread: key, isAnnouncement: announce, fromTerminal: l.fromTerminal)
                let decision = SpeakingRules.decide(arriving, state: rules)
                if decision == .leaveUnheard {
                    if isSpeaking { break }                 // muted: the rest waits, read when mute ends
                    announcedUpTo[key] = l.seq; continue    // another thread: it waits as unheard
                }
                if !isSpeaking { announcedUpTo[key] = l.seq }
                guard speaksHere else { if isSpeaking { break } else { continue } }
                let fromName = l.fromTerminal.flatMap { from in
                    threads[TerminalAddress(machine: info.address.machine, terminal: from)?.description ?? ""]?.name
                }
                let text = SpeakingRules.spokenText(words: l.words, line: arriving, decision: decision,
                                                    sessionName: info.name ?? info.address.terminal, fromName: fromName)
                meta[metaKey(key, l.seq)] = LineMeta(address: info.address, seq: l.seq, announcement: announce)
                queue.add(SpeechQueue.Item(thread: key, seq: l.seq, text: text), decision)
                if isSpeaking { queuedUpTo[key] = l.seq }
            }
        }
        pump()
    }

    private func metaKey(_ thread: String, _ seq: Int) -> String { "\(thread)|\(seq)" }

    /// Something the helper itself says (a refusal, a problem): read before the next agent line, never while muted.
    private func tell(_ text: String) {
        lastNotice = text
        onChange?()
        guard !rules.muted else { return }
        notices.append(text)
        pump()
    }

    private func pump() {
        guard !suppressPump, phase == .idle, playing == nil, !noticePlaying, !voice.isBusy else { return }
        if !notices.isEmpty {
            noticePlaying = true
            voice.speak(notices.removeFirst())
            return
        }
        guard let item = queue.advance() else { return }
        guard let m = meta[metaKey(item.thread, item.seq)] else { return pump() }
        playing = item
        // A line counts as heard when it starts playing. A line of another thread is marked only when no earlier line of
        // that thread is still unheard: the mark is one number and would hide those lines (glue: AppModel.pump).
        if !hasEarlierUnheard(item.thread, m) { markHeard(m.address, seq: item.seq) }
        voice.speak(item.text)
    }

    private func hasEarlierUnheard(_ thread: String, _ m: LineMeta) -> Bool {
        let heard = notes[m.address.machine ?? ""]?.marks(m.address.terminal)?.heard
        let waiting = Set(queue.pending.filter { $0.thread == thread }.map(\.seq))
        return UnheardCount.unheard(lines: records[thread] ?? [], heard: heard).contains { $0.seq < m.seq && !waiting.contains($0.seq) }
    }

    private func markHeard(_ a: TerminalAddress, seq: Int) {
        let mk = a.machine ?? "", t = a.terminal
        var n = notes[mk] ?? VoiceNote(); n.markHeard(t, seq: seq); notes[mk] = n
        let access = hosts.notes(a.machine), host = hosts.host(a.machine)
        background.append(Task {
            _ = try? await access.update { $0.markHeard(t, seq: seq) }
            try? await host.markHeardOnHost(terminal: t, seq: seq)
        })
    }

    private func voiceFinished() {
        playing = nil; noticePlaying = false
        pump()
    }

    private func stopVoice() {
        suppressPump = true
        voice.stop()
        suppressPump = false
        playing = nil; noticePlaying = false
    }

    /// After a press that sent nothing (or whose thread kept its voice): a paused line carries on, and what waits is read.
    private func carryOn() {
        if voice.isPaused { voice.resume() }
        pump()
    }

    // MARK: - talking

    /// The talk key went down: the voice pauses, the microphone opens, and the focused agent is looked up. If nobody can
    /// hear the person, the recording is dropped at once and the reason is said.
    public func talkBegan() async {
        guard phase == .idle else { return }
        holding = true
        phase = .starting
        voice.pause()
        let focus = self.focus
        focusTask = Task { await focus.focusedAgent() }
        onChange?()
        guard await mic.requestAccess() else {
            phase = .idle; holding = false; focusTask = nil
            tell("Microphone access is off for the helper. Turn it on in System Settings, Privacy and Security, Microphone.")
            carryOn(); return
        }
        guard holding, phase == .starting else { if phase == .starting { phase = .idle; carryOn() }; return }
        do { try mic.start() } catch {
            phase = .idle; holding = false; focusTask = nil
            tell("The microphone could not be started.")
            carryOn(); return
        }
        phase = .recording
        onChange?()
        guard let task = focusTask else { return }
        let found = await task.value
        if found.agent == nil, phase == .recording, holding, focusTask == task {
            mic.cancel()
            phase = .idle; holding = false; focusTask = nil
            tell(found.problem ?? "Nothing was sent.")
            carryOn()
        }
    }

    /// The talk key went up: what was said is judged by the Core and sent, dropped, or taken as the stop phrase.
    @discardableResult
    public func talkEnded() async -> TalkResult {
        holding = false
        guard phase == .recording, let task = focusTask else {
            if phase == .starting { phase = .idle; focusTask = nil; carryOn() }   // let go before the microphone was up
            return .none
        }
        let samples = mic.stop()
        phase = .hearing
        focusTask = nil
        onChange?()
        let found = await task.value
        guard let agent = found.agent else { return finish(.noAgent(found), say: found.problem) }
        guard samples.count > Int(0.4 * 16000) else { return finish(.tooShort, say: words(.tooShort)) }
        let said: String
        do { said = try await transcriber.transcribe(samples).trimmingCharacters(in: .whitespacesAndNewlines) } catch {
            return finish(.failed(error.localizedDescription), say: "Could not hear that. \(PlainError.message(error))")
        }
        guard !said.isEmpty else { return finish(.nothingHeard, say: words(.nothingHeard)) }
        let outcome = VoiceMessageOutcome(heard: said, samples: samples, guardOn: settings.phantomGuard, phrase: settings.yesPhrase,
                                          stopPhrase: StopPhrase.inUse(stop: settings.stopPhrase, yes: settings.yesPhrase))
        switch outcome {
        case .tooShort: return finish(.tooShort, say: words(.tooShort))
        case .nothingHeard: return finish(.nothingHeard, say: words(.nothingHeard))
        case .dropped(_, let reason): return finish(.dropped(reason), say: words(.phantom))
        case .stopAgent: return await stopAgent(agent)
        case .send(let w): return await deliver(w, to: agent)
        }
    }

    /// Another key was pressed with the talk key, or the person cancelled: the recording is thrown away.
    public func talkCancelled() {
        holding = false
        guard phase == .starting || phase == .recording else { return }
        if phase == .recording { mic.cancel() }
        phase = .idle; focusTask = nil
        onChange?()
        carryOn()
    }

    private func words(_ o: HeadsetOutcome) -> String? { HeadsetCues.plan(o, muted: false).words }

    private func finish(_ r: TalkResult, say text: String?) -> TalkResult {
        phase = .idle
        if let text { tell(text) }
        carryOn()
        return r
    }

    /// The whole message was the phrase that stops the agent: the turn is stopped and no text is sent. A waiting permission
    /// request is answered Deny first, as a spoken message would (glue: AppModel.stopByPhrase).
    private func stopAgent(_ a: FocusedAgent) async -> TalkResult {
        remember(a)
        if let m = a.address.machine { await reconcilePin(m) }
        makeSpeaking(a.address.description)
        phase = .idle
        carryOn()
        let host = hosts.host(a.address.machine)
        if a.blockedOnPermission { _ = try? await host.hear(.answer(terminal: a.address.terminal, allow: false, shown: nil)) }
        let reply = try? await host.hear(.stop(terminal: a.address.terminal))
        let outcome = StopReport.outcome(reply)
        if let w = words(outcome) { tell(w) }
        return .stop(outcome)
    }

    /// Hands the words to the machine's `hear`, which tags, tidies, records and types them in (and answers a waiting
    /// permission request with Deny first). The reply being read in this thread is dropped and its note goes with the words.
    private func deliver(_ words: String, to a: FocusedAgent) async -> TalkResult {
        remember(a)
        if let m = a.address.machine { await reconcilePin(m) }
        let key = a.address.description
        let interruption = takeInterruption(for: key)
        makeSpeaking(key)
        phase = .idle
        let host = hosts.host(a.address.machine), access = hosts.notes(a.address.machine)
        let before = try? await access.read()
        if let before { notes[a.address.machine ?? ""] = before }
        let heard = before?.marks(a.address.terminal)?.heard
        let result: TalkResult
        do {
            let reply = try await host.hear(.message(terminal: a.address.terminal, device: deviceId, words: words, typed: false,
                                                     interruption: interruption))
            if reply.sent || reply.entered {
                await markDelivered(a.address, host: host, notes: access, heard: heard)
                result = .sent(reply)
            } else {
                tell(reply.refusal ?? "The machine did not send it.")
                result = .refused(reply)
            }
        } catch {
            tell("Could not send. \(PlainError.message(error))")
            result = .failed(PlainError.message(error))
        }
        await refreshRecord(key)
        carryOn()
        speakPending()
        return result
    }

    /// glue (the phone's Interruption use in AppModel.takeInterruption): what the person did not hear of this thread's reply
    /// when they talked over it. The rest of that reply is dropped.
    private func takeInterruption(for key: String) -> Interruption? {
        var reading: PlayingLine?
        if let p = voice.progress, let item = playing, item.thread == key {
            reading = PlayingLine(text: p.text, heardText: p.heardText, firstReading: true)
        }
        let queued = queue.pending.filter { $0.thread == key }.count
        let note = Interruption.forTalkingOver(playing: reading, queuedLines: queued)
        queue.stop(thread: key)
        if playing?.thread == key { stopVoice() }
        return note
    }

    /// glue (the phone's VoiceMachine.markDelivered): every line before the message counts as heard on every device, and
    /// this device is the one the thread last heard from.
    private func markDelivered(_ a: TerminalAddress, host: VoiceHostAccess, notes access: NoteAccess, heard: Int?) async {
        let t = a.terminal, dev = deviceId, name = settings.deviceName, now = nowMs(), mk = a.machine ?? ""
        if let lines = try? await host.record(terminal: t, after: heard ?? 0),
           let mine = lines.last(where: { $0.who == .me && $0.device == dev }),
           let seq = UnheardCount.markOnSending(lines: lines, messageSeq: mine.seq, heard: heard) {
            if let n = try? await access.update({ $0.markHeard(t, seq: seq) }) { notes[mk] = n }
            try? await host.markHeardOnHost(terminal: t, seq: seq)
        }
        if let n = try? await access.update({ $0.markFrom(t, device: dev, at: now); $0.touchDevice(dev, name: name, now: now) }) {
            notes[mk] = n
        }
    }
}

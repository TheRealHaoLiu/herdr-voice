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
    public private(set) var phase: Phase = .idle {
        didSet {
            guard phase != oldValue else { return }
            if oldValue == .recording { endLiveWords() }
            if phase == .idle { talkingTo = nil }
            onChange?()
        }
    }
    public private(set) var rules: SpeakingState
    /// The last thing the helper told the person (also shown in its menu).
    public private(set) var lastNotice: String?
    /// When `lastNotice` was told (the indicator shows it for a few seconds; the same words twice are two notices).
    public private(set) var lastNoticeAt: Date?
    /// How long the indicator shows `lastNotice` (a skip shows briefly).
    public private(set) var lastNoticeLasts: TimeInterval = IndicatorState.noticeSeconds
    /// The agent being talked to ("space · session"), once the focus lookup of this press has answered; nil when idle.
    public private(set) var talkingTo: AgentLabel?
    /// The focus in the Herdr window as last seen: followed every second while idle (`followFocus`), and by each press's
    /// own lookup. nil before the first look. It moves nothing about the reading: only the panel follows it.
    public private(set) var focusNow: FocusResult?
    /// What was said so far while the key is held, for display only: never sent, judged or written anywhere. What is sent
    /// is the one transcription of the whole recording after release. Empty when not recording.
    public private(set) var liveWords = ""
    /// Whether herdr-core on this Mac answers, from the regular reads of this Mac's note (`HerdrReach`).
    public private(set) var herdr = HerdrReach()
    /// Herdr is not running (or not installed) on this Mac, as far as the regular calls tell.
    public var herdrNotRunning: Bool { herdr.notRunning }
    /// Called after anything the menu or the indicator shows has changed.
    public var onChange: (() -> Void)?
    /// Looks after the host files and the voice hook of each agent the person talks to (nil: nobody does).
    public var upkeep: HostUpkeep?
    /// One line per event, for the app's `EventLog`. Never the person's words, live words or an agent line's text: only
    /// counts, addresses, names, and the helper's own notices.
    public var log: (String) -> Void = { _ in }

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
    private var playing: SpeechQueue.Item? {
        didSet { if oldValue?.thread != playing?.thread { onChange?() } }
    }
    private let liveSleep: @Sendable (Double) async -> Void
    private var liveTask: Task<Void, Never>?
    /// The live pass loop of the recording that just ended: the final transcription waits for a pass already running.
    private var endedLive: Task<Void, Never>?
    private var meta: [String: LineMeta] = [:]
    private var queuedUpTo: [String: Int] = [:]
    /// Lines of other threads already looked at for announcements.
    private var announcedUpTo: [String: Int] = [:]
    private var notices: [String] = []
    private var noticePlaying = false
    private var suppressPump = false
    private var holding = false
    private var focusTask: Task<FocusResult, Never>?
    /// What the talk key paused in this press: an agent line with what had been heard of it at that moment (for the note),
    /// or the helper's own notice.
    private struct Held { var item: SpeechQueue.Item?; var heard: PlayingLine?; var notice: Bool }
    private var held: Held?
    /// What the person did not hear of a thread whose line was cut when the reading moved away, until the next message to
    /// it (`keepCut`); and the seq of the cut line whose words are kept. In memory only: lost when the helper restarts.
    private var kept = SilencedReplies()
    private var keptCut: [String: KeptCut] = [:]
    /// The cut line kept for a thread: its seq, and whether its words were kept (else it counts as one line not heard).
    private struct KeptCut { var seq: Int; var tail: Bool }
    /// Lines read (started) here but not marked heard (an announcement while earlier lines of its thread were unheard): they
    /// were read, so a message does not count them as never read.
    private var readUnmarked: Set<String> = []
    /// Lines done with here though not marked heard (an announcement read while earlier lines of its thread were unheard):
    /// skipped (`skip`), or read to the end. They are never queued again, the panel's count leaves them out, and the heard
    /// mark steps over them once the lines before them are heard. In memory only.
    private var done: Set<String> = []
    /// Threads with a message being delivered: from the moment `deliver` takes the words until the outcome is known, no line
    /// of such a thread is queued or started (the message may mark them all heard). Released in every outcome.
    private var sendHold: Set<String> = []
    /// How a press ended, for what becomes of what it paused.
    private enum PressEnd {
        /// Another key: the line or notice goes on from where it was.
        case cancelled
        /// A quick press with nothing said: the line is skipped (the next one is read), a notice is dropped.
        case quick
        /// Anything else (no agent, the microphone, a failed transcription, a phantom, a send, the stop phrase): a paused
        /// line goes on, as it always has; a notice is dropped.
        case other
    }
    /// Live passes of this recording: started, and how many showed words (for the log).
    private var livePasses = 0, liveShown = 0
    /// A message this helper sent while its agent was working: it waits for the agent's current step to end. The thread it
    /// went to and the agent's turn count then. Send now (a double tap of the talk key) is for it. One at a time: the newest.
    private struct Waiting { var address: TerminalAddress; var turn: Int? }
    private var waiting: Waiting?
    private let tapSleep: @Sendable (Double) async -> Void
    /// The press being ended may be the first tap of a double tap that could mean something.
    private var pressMayBeFirstTap = false
    /// What a quick press that may be a first tap came to, held back for the double-tap window (`quickPressEnds`).
    private var deferred: (token: Int, apply: () -> Void)?
    private var deferTokens = 0
    /// The end of the double-tap window of `deferred` (for the tests).
    var deferredWindow: Task<Void, Never>?
    /// Presses whose end (transcription, `hear`) is still running, and what waits for them.
    private var pressesEnding = 0
    private var afterPresses: [CheckedContinuation<Void, Never>] = []
    /// Threads with new lines that another device speaks for, and the newest such line already logged.
    private var quietLogged: [String: Int] = [:]
    private var polling = false
    private var background: [Task<Void, Never>] = []
    /// The focus follower: the last glance (`herdr-app status`), when the rest was last looked up, and a look running.
    private var lastGlance: FocusGlance?
    private var lookedAt: Date?
    private var following = false
    /// How often the follower looks up the focused agent's place and name again when the focus has not moved.
    public static let focusRefreshSeconds: TimeInterval = 5
    /// `focusRefreshSeconds`, shorter in the tests.
    var focusRefresh = VoiceClient.focusRefreshSeconds

    public init(deviceId: String, settings: Settings = Settings(), hosts: HostDirectory, focus: FocusSource,
                microphone: Microphone, transcriber: Transcriber, voice: VoiceOutput, muted: Bool = false,
                liveSleep: @escaping @Sendable (Double) async -> Void = VoiceClient.sleep,
                tapSleep: @escaping @Sendable (Double) async -> Void = VoiceClient.sleep) {
        self.deviceId = deviceId; self.settings = settings; self.hosts = hosts; self.focus = focus
        self.mic = microphone; self.transcriber = transcriber; self.voice = voice; self.liveSleep = liveSleep
        self.tapSleep = tapSleep
        self.rules = SpeakingState(muted: muted)
        voice.onFinish = { [weak self] in self?.voiceFinished() }
    }

    /// The real wait, in seconds.
    public nonisolated static let sleep: @Sendable (Double) async -> Void = { s in try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    // MARK: - state the menu shows

    public var muted: Bool { rules.muted }
    /// This Mac is the pinned device (as this Mac's own note says).
    public var isPinned: Bool { notes[""]?.pin?.device == deviceId }
    public var speakingThread: String? { rules.speakingThread }
    /// The thread of the message this helper sent while its agent was working, which send now is for; nil when none is
    /// known to wait. A double tap of the talk key means something only while this is set.
    public var waitingThread: String? { waiting?.address.description }
    /// The thread whose agent line is being read aloud now (not the helper's own notices); nil when none is.
    public var readingThread: String? { playing?.thread }
    /// The agent whose pane has the focus in the Herdr window, as last seen; nil when none (or not an agent).
    public var focusedAgent: FocusedAgent? { focusNow?.agent }
    /// Its thread.
    public var focusedThread: String? { focusedAgent?.address.description }

    /// The name a thread is known by (its agent's name, else its terminal), as its announcements say it; nil when unknown.
    public func threadName(_ key: String) -> String? {
        threads[key].map { $0.name ?? $0.address.terminal }
    }

    /// How many agent lines of a thread are unheard (the Core's rule), from what the helper last read.
    public func unheardCount(_ address: TerminalAddress) -> Int {
        let key = address.description
        return UnheardCount.count(lines: records[key] ?? [], heard: notes[address.machine ?? ""]?.marks(address.terminal)?.heard)
    }

    /// The panel's count for a thread: the lines a click on it would still read here. Its unheard lines without those done
    /// with here (`done`: an announcement already read to its end or skipped), and the line of it being read here (marked
    /// heard when it started, so `unheardCount` leaves it out), so a click on the count can skip that line too.
    public func linesLeft(_ address: TerminalAddress) -> Int {
        let key = address.description
        let heard = notes[address.machine ?? ""]?.marks(address.terminal)?.heard
        let n = UnheardCount.unheard(lines: records[key] ?? [], heard: heard).filter { !done.contains(metaKey(key, $0.seq)) }.count
        guard let p = playing, p.thread == key, let heard, p.seq <= heard else { return n }
        return n + 1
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
            do {
                let n = try await hosts.notes(m).update({ $0.touchDevice(id, name: name, now: now) })
                notes[m ?? ""] = n
                if m == nil { sawHerdr(nil) }
            } catch {
                if m == nil { sawHerdr(error) }
            }
        }
        onChange?()
    }

    /// What one call to this Mac's herdr-core says about it running (nil: it worked). Only the note calls this Mac makes
    /// anyway (every five seconds, and the heartbeat) are used: no call is added for it.
    private func sawHerdr(_ error: Error?) {
        guard let sign = HerdrReach.sign(of: error), herdr.see(sign) else { return }
        log(herdr.notRunning ? "herdr-core: not reachable (\(sign == .notInstalled ? "hc not found" : "no answer")); "
                               + "\"Herdr is not running\" shown"
                             : "herdr-core: answers again")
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
            do {
                let n = try await hosts.notes(m).read()
                notes[m ?? ""] = n
                if m == nil { sawHerdr(nil) }
            } catch {
                if m == nil { sawHerdr(error) }
            }
        }
        onChange?()
    }

    /// Reads the records (the speaking thread's and the focused thread's only, unless `all`) and reads aloud what the rules
    /// say to read.
    public func poll(all: Bool = true) async {
        guard !polling else { return }
        polling = true; defer { polling = false }
        let keys = all ? Array(threads.keys) : Array(Set([rules.speakingThread, focusedThread].compactMap { $0 }))
        for k in keys.sorted() { await refreshRecord(k) }
        speakPending("poll")
        countMayHaveChanged()
    }

    /// The focused agent's count of unheard lines as last shown: the panel is refreshed when it changes.
    private var shownCount: (thread: String?, count: Int) = (nil, 0)

    private func countMayHaveChanged() {
        let now = (focusedThread, focusedAgent.map { linesLeft($0.address) } ?? 0)
        guard now != shownCount else { return }
        shownCount = now
        onChange?()
    }

    // MARK: - following the focus

    /// Follows the focus in the Herdr window for the panel: `herdr-app status` each call (the app calls this every second),
    /// and the rest of the lookup (`herdr-app ls`, `hc get`) only when the focused pane changed or every
    /// `focusRefreshSeconds` for a new name. Every command only reads; none runs on the main thread. It moves nothing about
    /// the reading. The event log gets a line when the focus changes, never for each look.
    public func followFocus() async {
        guard !following else { return }
        following = true; defer { following = false }
        let g = await focus.glance()
        let due = lookedAt.map { Date().timeIntervalSince($0) >= focusRefresh } ?? true
        guard g != lastGlance || due else { return }
        lastGlance = g
        let found = await focus.look(g)
        lookedAt = Date()
        let moved = found.agent?.address != focusNow?.agent?.address
        see(found)
        // a newly focused agent's count is shown at once, not at the next poll
        if moved, let key = found.agent?.address.description { await refreshRecord(key) }
        countMayHaveChanged()
    }

    /// What a look at the focus found (the follower's, or a press's own lookup). A focused agent becomes a known thread, so
    /// its record is read and its name kept fresh.
    private func see(_ found: FocusResult) {
        let before = focusNow
        focusNow = found
        if let a = found.agent { remember(a) }
        if Self.focusWords(before) != Self.focusWords(found) { log("focus: \(Self.focusWords(found))") }
        if before != found { onChange?() }
    }

    /// The focus as the log says it.
    private static func focusWords(_ f: FocusResult?) -> String {
        switch f {
        case nil: return "not looked at"
        case .agent(let a)?: return "\(a.address) (\(a.label.text))"
        case .herdrNotRunning?: return "none (Herdr is not running)"
        case .noFocus?: return "none (no pane)"
        case .notAgent(let t)?: return "\(t), not an agent"
        }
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

    /// The thread becomes the speaking thread (talking to an agent, a quick press in another agent's pane, or a click on the
    /// panel's count does this). The old speaking thread's voice stops at once and its queued lines stay unheard (the line
    /// being read was marked heard when it started, as every line is); this thread's unheard lines are read, oldest first.
    public func open(_ address: TerminalAddress) {
        if threads[address.description] == nil { threads[address.description] = ThreadInfo(address: address, name: nil) }
        makeSpeaking(address.description)
        speakPending("open")
    }

    private func makeSpeaking(_ key: String) {
        let before = rules.speakingThread
        if before != key { log("speaking thread: \(before ?? "none") -> \(key)") }
        if let old = rules.open(key) {
            log("read: queue stopped for \(old) (speaking thread changed)")
            queue.stop(thread: old)
            queuedUpTo[old] = nil
            if let p = playing, p.thread == old {
                keepCut(p)
                stopVoice("speaking thread changed")
            }
        }
        if before != key { queuedUpTo[key] = nil }
        onChange?()
    }

    // MARK: - what the person did not hear, kept for the next message

    /// A line the helper stopped part way because the reading moved away (a signal, or talking to another agent): how far it
    /// was heard is kept for that thread (`kept`, the Core's `SilencedReplies`, the phone's way after a silenced reading)
    /// until the next message to it. Only the cut line: lines that only waited are counted when the message goes
    /// (`neverRead`), so none is counted twice. In memory only.
    private func keepCut(_ item: SpeechQueue.Item) {
        var line: PlayingLine?
        if let h = held, h.item == item { line = h.heard }   // what had been heard when the talk key paused it
        else if playing == item, let p = voice.progress { line = PlayingLine(text: p.text, heardText: p.heardText, firstReading: true) }
        guard let added = kept.silence(thread: item.thread, playing: line, queuedLines: 0) else { return }
        keptCut[item.thread] = KeptCut(seq: item.seq, tail: added.heardTail != nil)
        let heard = line.map { "heard words \($0.heardText.split(whereSeparator: \.isWhitespace).count) of \($0.text.split(whereSeparator: \.isWhitespace).count)" } ?? "no words known"
        log("read: cut \(item.thread) seq \(item.seq), \(heard); kept for the next message to it: "
            + Self.noteWords(kept.pending[item.thread]))
    }

    /// A line was read to its end: when it is the cut line kept for its thread, the words kept from it say nothing any more.
    private func readToTheEnd(_ item: SpeechQueue.Item) {
        guard let c = keptCut[item.thread], c.seq == item.seq, let k = kept.take(thread: item.thread) else { return }
        keptCut[item.thread] = nil
        // without its words it was counted as one line not heard
        keepAgain(Interruption(heardTail: c.tail ? nil : k.heardTail, unheardLines: c.tail ? k.unheardLines : max(0, k.unheardLines - 1)),
                  for: item.thread)
        log("read: the cut line \(item.thread) seq \(item.seq) was read to its end; its words are no longer kept")
    }

    /// Puts a note taken from `kept` back, for the next message (nothing when it is empty). `SilencedReplies` is given notes
    /// as a cut line and a count; a line whose heard words are the kept tail and that goes on past them gives that tail back
    /// unchanged (`Interruption.forTalkingOver` keeps the last eight words, and a kept tail has no more).
    private func keepAgain(_ i: Interruption, for thread: String) {
        guard !i.isEmpty else { return }
        let line = i.heardTail.map { PlayingLine(text: $0 + " …", heardText: $0, firstReading: true) }
        kept.silence(thread: thread, playing: line, queuedLines: i.unheardLines)
    }

    /// A note as the log says it: counts only.
    static func noteWords(_ i: Interruption?) -> String {
        i.map { "tail \($0.heardTail == nil ? "absent" : "present"), unheard \($0.unheardLines)" } ?? "none"
    }

    public func setMuted(_ on: Bool) {
        guard on != rules.muted else { return }
        log("mute: \(on ? "on" : "off")")
        let toRead = rules.setMuted(on)
        if on {
            log("read: queue stopped for every thread (mute)")
            queue.stopAll(); notices.removeAll(); stopVoice("mute")
            queuedUpTo = [:]   // what was waiting stays unheard and is read when mute ends
        } else if toRead != nil {
            speakPending("mute off")
        }
        onChange?()
    }

    /// Pins this device (or releases the pin) on every machine it knows. A newer pin wins everywhere (`PinRule`).
    public func setPinned(_ on: Bool) async {
        log("pin: \(on ? "this device" : "released")")
        let pin = Pin(device: on ? deviceId : nil, at: nowMs())
        for m in knownMachines() {
            if let n = try? await hosts.notes(m).update({ $0.pin = pin }) { notes[m ?? ""] = n }
        }
        onChange?()
        speakPending("pin")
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
    func speakPending(_ why: String = "poll") {
        let nowSeconds = Int64(Date().timeIntervalSince1970)
        for key in threads.keys.sorted() {
            guard let info = threads[key], !sendHold.contains(key) else { continue }
            let note = notes[info.address.machine ?? ""] ?? VoiceNote()
            let isSpeaking = key == rules.speakingThread
            let lines = records[key] ?? []
            let heard = note.marks(info.address.terminal)?.heard ?? 0
            let floor = isSpeaking ? max(heard, queuedUpTo[key] ?? 0) : max(heard, announcedUpTo[key] ?? 0)
            let speaksHere = SpeakerRule.shouldSpeak(me: deviceId, pin: note.pin, marks: note.marks(info.address.terminal),
                                                     devices: note.devices, now: nowMs())
            if speaksHere { quietLogged[key] = nil }
            for l in UnheardCount.unheard(lines: lines, heard: floor) where !done.contains(metaKey(key, l.seq)) {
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
                guard speaksHere else {
                    if quietLogged[key] != l.seq {   // once for each change, not every second
                        quietLogged[key] = l.seq
                        let m = note.marks(info.address.terminal)
                        log("read: another device speaks for \(key), line \(l.seq) left (pin \(note.pin?.device ?? "none"), "
                            + "last heard from \(m?.from ?? "none"))")
                    }
                    if isSpeaking { break } else { continue }
                }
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
        pump(why)
    }

    private func metaKey(_ thread: String, _ seq: Int) -> String { "\(thread)|\(seq)" }

    /// A notice from elsewhere in the app (the voice hook's Fix window): said and shown as the helper's own notices are.
    public func notify(_ text: String) { tell(text) }

    /// Something the helper itself says (a refusal, a problem): read before the next agent line, never while muted.
    /// `logged`: what the log says instead of the text, when the text carries words from elsewhere (an error a host printed).
    private func tell(_ text: String, logged: String? = nil) {
        lastNotice = text
        lastNoticeAt = Date()
        lastNoticeLasts = IndicatorState.noticeSeconds
        log("notice: \(logged ?? text)\(rules.muted ? " (muted: not read)" : "")")
        onChange?()
        guard !rules.muted else { return }
        notices.append(text)
        pump("notice")
    }

    /// Starts the next notice or line when nothing is being read. `why` says what called it, for the log.
    private func pump(_ why: String) {
        guard !suppressPump, phase == .idle, playing == nil, !noticePlaying, !voice.isBusy else { return }
        if !notices.isEmpty {
            noticePlaying = true
            log("read: notice starts (\(why))")
            voice.speak(notices.removeFirst())
            return
        }
        guard let item = queue.advance() else { return }
        guard let m = meta[metaKey(item.thread, item.seq)] else { return pump(why) }
        playing = item
        // this client never replays a line, so every line read is a first reading
        log("read: line starts \(item.thread) seq \(item.seq), first reading\(m.announcement ? ", announcement" : ""), "
            + "\(EventLog.size(item.text)) (\(why))")
        // A line counts as heard when it starts playing. A line of another thread is marked only when no earlier line of
        // that thread is still unheard: the mark is one number and would hide those lines (glue: AppModel.pump).
        if !hasEarlierUnheard(item.thread, m) { markHeard(m.address, seq: pastSkipped(item.thread, m, item.seq)) }
        else {
            readUnmarked.insert(metaKey(item.thread, item.seq))
            log("read: not marked heard \(item.thread) seq \(item.seq) (earlier lines still unheard)")
        }
        voice.speak(item.text)
    }

    /// The heard mark for a line that starts: its seq, or the seq of the lines right after it that are done with here
    /// (`done`: a line that could not be marked when it was read is heard once the lines before it are).
    private func pastSkipped(_ thread: String, _ m: LineMeta, _ seq: Int) -> Int {
        let heard = notes[m.address.machine ?? ""]?.marks(m.address.terminal)?.heard
        var upTo = seq
        for l in UnheardCount.unheard(lines: records[thread] ?? [], heard: heard) where l.seq > seq {
            guard done.contains(metaKey(thread, l.seq)) else { break }
            upTo = l.seq
        }
        return upTo
    }

    private func hasEarlierUnheard(_ thread: String, _ m: LineMeta) -> Bool {
        let heard = notes[m.address.machine ?? ""]?.marks(m.address.terminal)?.heard
        let waiting = Set(queue.pending.filter { $0.thread == thread }.map(\.seq))
        return UnheardCount.unheard(lines: records[thread] ?? [], heard: heard).contains {
            $0.seq < m.seq && !waiting.contains($0.seq) && !done.contains(metaKey(thread, $0.seq))
        }
    }

    private func markHeard(_ a: TerminalAddress, seq: Int) {
        log("read: marked heard \(a) seq \(seq)")
        let mk = a.machine ?? "", t = a.terminal
        var n = notes[mk] ?? VoiceNote(); n.markHeard(t, seq: seq); notes[mk] = n
        countMayHaveChanged()
        let access = hosts.notes(a.machine), host = hosts.host(a.machine)
        background.append(Task {
            _ = try? await access.update { $0.markHeard(t, seq: seq) }
            try? await host.markHeardOnHost(terminal: t, seq: seq)
        })
    }

    private func voiceFinished() {
        if !suppressPump {
            log("read: voice finished \(reading())")
            if let p = playing {   // a stop is not an end: `stopVoice` holds the pump back
                readToTheEnd(p)
                // read to its end without a heard mark: it is not read again when its thread's lines are read
                if let m = meta[metaKey(p.thread, p.seq)],
                   p.seq > notes[m.address.machine ?? ""]?.marks(m.address.terminal)?.heard ?? 0,
                   done.insert(metaKey(p.thread, p.seq)).inserted {
                    log("read: \(p.thread) seq \(p.seq) was read to its end without a heard mark; it is not read again")
                }
            }
        }
        playing = nil; noticePlaying = false
        pump("after finish")
        countMayHaveChanged()
    }

    private func stopVoice(_ why: String) {
        log("read: stop the voice (\(why)), was \(reading())")
        suppressPump = true
        voice.stop()
        suppressPump = false
        playing = nil; noticePlaying = false
    }

    /// What is being read, for the log.
    private func reading() -> String {
        if let p = playing { return "\(p.thread) seq \(p.seq)" }
        return noticePlaying ? "a notice" : "nothing"
    }

    /// After a press: what the key paused goes on, is skipped or is dropped (`PressEnd`), and what waits is read.
    private func carryOn(_ why: String, _ end: PressEnd = .other) {
        let h = held
        held = nil
        if h?.notice == true, end != .cancelled, noticePlaying {
            stopVoice("the paused notice is dropped")
        } else if end == .quick, let item = h?.item, playing?.thread == item.thread, playing?.seq == item.seq {
            stopVoice("skipped")
            skip(item)
        } else if voice.isPaused {
            log("read: resume \(reading()) (\(why))")
            voice.resume()
        }
        pump(why)
    }

    // MARK: - talking

    /// The talk key went down: the line being read pauses and what had been heard of it is kept for the note, the
    /// microphone opens, and the focused agent is looked up. If nobody can hear the person, the recording is dropped at once
    /// and the reason is said. How the press ends decides what becomes of the paused line: another key resumes it, a quick
    /// press with nothing said skips it, a message to its thread drops it with the interrupted note (`carryOn`, `PressEnd`).
    public func talkBegan() async {
        log("talk: key down (phase \(phase), voice \(voice.isBusy ? "reading \(reading())" : "quiet"))")
        guard phase == .idle else { return }
        if deferred != nil {
            // a press within the double-tap window takes over: the tap before it is not acted on by itself
            deferred = nil
            log("talk: a press within the double-tap window")
        }
        holding = true
        phase = .starting
        held = nil
        if voice.isBusy {
            var heard: PlayingLine?
            if playing != nil, let p = voice.progress { heard = PlayingLine(text: p.text, heardText: p.heardText, firstReading: true) }
            held = Held(item: playing, heard: heard, notice: noticePlaying)
            log("read: pause \(reading()) (talk key)")
            voice.pause()
        }
        let focus = self.focus
        let asked = Date()
        focusTask = Task { [weak self] in
            let found = await focus.focusedAgent()
            self?.logFocus(found, since: asked)
            self?.see(found)   // the freshest look at the focus: the panel and a quick press go by it
            if let a = found.agent { self?.upkeep?.talkedTo(a.address) }   // in the background, when due
            return found
        }
        onChange?()
        guard await mic.requestAccess() else {
            log("talk: microphone refused (no access)")
            phase = .idle; holding = false; focusTask = nil
            tell("Microphone access is off for the helper. Turn it on in System Settings, Privacy and Security, Microphone.")
            carryOn("after a press"); return
        }
        guard holding, phase == .starting else {
            if phase == .starting {
                log("talk: let go before the microphone was up")
                phase = .idle
                quickPress(say: nil)
            }
            return
        }
        do { try mic.start() } catch {
            log("talk: microphone could not be started")
            phase = .idle; holding = false; focusTask = nil
            tell("The microphone could not be started.")
            carryOn("after a press"); return
        }
        log("talk: microphone started")
        phase = .recording
        startLiveWords()
        onChange?()
        guard let task = focusTask else { return }
        let found = await task.value
        guard phase == .recording, holding, focusTask == task else { return }
        if let a = found.agent {
            talkingTo = a.label
            onChange?()
        } else {
            log("talk: recording dropped (nobody to hear it)")
            mic.cancel()
            phase = .idle; holding = false; focusTask = nil
            tell(found.problem ?? "Nothing was sent.")
            carryOn("after a press")
        }
    }

    private func logFocus(_ found: FocusResult, since: Date) {
        let ms = Int(Date().timeIntervalSince(since) * 1000)
        switch found {
        case .agent(let a): log("talk: focus \(a.address) (\(a.name ?? "no name"))\(a.blockedOnPermission ? ", waiting on a permission" : "") in \(ms) ms")
        default: log("talk: focus: \(found.problem ?? "none") (\(ms) ms)")
        }
    }

    /// The talk key went up: what was said is judged by the Core and sent, dropped, or taken as the stop phrase.
    /// `mayBeFirstTap`: the press was a tap of a key combination, which may be the first of a double tap
    /// (`DoubleTapRecognizer`). While a message waits for its agent (`waitingThread`), what such a quick press comes to (a
    /// skip, or its words) waits for the double-tap window: a second tap drops it (`doubleTapped`), otherwise it happens
    /// then. With nothing waiting it happens at once, as for any press.
    @discardableResult
    public func talkEnded(mayBeFirstTap: Bool = false) async -> TalkResult {
        pressesEnding += 1
        pressMayBeFirstTap = mayBeFirstTap && waiting != nil
        let r = await endTalk()
        pressMayBeFirstTap = false
        log("talk: outcome \(Self.kind(r))")
        pressesEnding -= 1
        if pressesEnding == 0 {
            let waiters = afterPresses; afterPresses = []
            for w in waiters { w.resume() }
        }
        return r
    }

    /// A result as the log says it: its kind and the host's status words, never what was said.
    static func kind(_ r: TalkResult) -> String {
        switch r {
        case .none: return "none"
        case .noAgent(let f): return "no agent (\(f.problem ?? "none"))"
        case .tooShort: return "too short"
        case .nothingHeard: return "nothing heard"
        case .dropped(let why): return "dropped (\(why))"
        case .stop(let o): return "stop (\(o))"
        case .sent(let h): return "sent (\(reply(h)))"
        case .refused(let h): return "refused (\(reply(h)))"
        case .failed: return "failed"
        }
    }

    /// `hear`'s status words ("sent, instruction").
    static func reply(_ h: HearReply) -> String { h.detail.isEmpty ? h.status : "\(h.status), \(h.detail)" }

    private func endTalk() async -> TalkResult {
        holding = false
        guard phase == .recording, let task = focusTask else {
            log("talk: key up (phase \(phase))")
            if phase == .starting {   // let go before the microphone was up: a quick press
                phase = .idle; focusTask = nil
                quickPressEnds { [weak self] in self?.quickPress(say: nil) }
            }
            return .none
        }
        let samples = mic.stop()
        log(String(format: "talk: key up, %.1f s recorded", Double(samples.count) / LiveWordsPace.rate))
        phase = .hearing   // the live words stop here, at once
        let live = endedLive; endedLive = nil
        focusTask = nil
        onChange?()
        let found = await task.value
        guard let agent = found.agent else { return finish(.noAgent(found), say: found.problem) }
        if talkingTo == nil { talkingTo = agent.label; onChange?() }
        guard samples.count > Int(0.4 * 16000) else { return finish(.tooShort, say: words(.tooShort)) }
        await live?.value   // a live pass already running is let finish: never two transcriptions at once (as the phone)
        let said: String
        do { said = try await transcriber.transcribe(samples).trimmingCharacters(in: .whitespacesAndNewlines) } catch {
            let why = PlainError.message(error)
            return finish(.failed(error.localizedDescription), say: "Could not hear that. \(why)",
                          logged: "Could not hear that. (an error of \(EventLog.size(why)))")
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
        log("talk: cancel (phase \(phase))")
        guard phase == .starting || phase == .recording else { return }
        if phase == .recording { mic.cancel() }
        phase = .idle; focusTask = nil
        onChange?()
        carryOn("after cancel", .cancelled)
    }

    // MARK: - words while talking

    /// While recording, what was said so far is transcribed again from time to time, with the same transcriber, and shown.
    /// A failed pass changes nothing and is not reported; a pass that ends after the recording is thrown away.
    private func startLiveWords() {
        liveTask?.cancel()
        livePasses = 0; liveShown = 0
        let sleep = liveSleep, transcriber = self.transcriber
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let seconds = self?.secondsSoFar() else { return }
                await sleep(LiveWordsPace.pause(afterSeconds: seconds))
                guard !Task.isCancelled, let clip = self?.clipSoFar() else { return }
                guard clip.count >= LiveWordsPace.shortest else { continue }
                self?.livePasses += 1
                let words = try? await transcriber.transcribe(clip)
                guard !Task.isCancelled, let words else { continue }
                self?.showLive(words)
            }
        }
    }

    private func secondsSoFar() -> Double? {
        phase == .recording ? Double(mic.samplesSoFar().count) / LiveWordsPace.rate : nil
    }

    private func clipSoFar() -> [Float]? { phase == .recording ? mic.samplesSoFar() : nil }

    private func showLive(_ words: String) {
        let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .recording else { return }
        liveShown += 1
        guard w != liveWords else { return }
        liveWords = w
        onChange?()
    }

    /// The recording ended (sent, cancelled or dropped): no pass starts again and the words go.
    private func endLiveWords() {
        log("talk: live words: \(livePasses) passes, \(liveShown) showed words")
        liveTask?.cancel()
        endedLive = liveTask
        liveTask = nil
        liveWords = ""
    }

    private func words(_ o: HeadsetOutcome) -> String? { HeadsetCues.plan(o, muted: false).words }

    private func finish(_ r: TalkResult, say text: String?, logged: String? = nil) -> TalkResult {
        phase = .idle
        let quick = r == .tooShort || r == .nothingHeard
        let act = { [weak self] in
            guard let self else { return }
            if quick { self.quickPress(say: text, logged: logged); return }
            if let text { self.tell(text, logged: logged) }
            self.carryOn("after a press")
        }
        // a tap ends as too short, or with no agent when the focus lookup found none: either may be a first tap
        if case .noAgent = r { quickPressEnds(act) } else if quick { quickPressEnds(act) } else { act() }
        return r
    }

    /// A quick press with nothing said (too short, nothing heard, or let go before the microphone was up), once any
    /// double-tap window has closed. In the pane of an agent that is not the speaking thread it is a signal: the reading
    /// moves there (`moveReading`), with no words. In the speaking thread's pane it is as it always was: a line being read
    /// is skipped, without words; with no line, unheard lines of the speaking thread that nothing will read are read
    /// (`requeueStranded`), else it says what it always said (`text`). A signal makes this Mac the device that speaks for
    /// that agent (`speakFromHere`), unless another device is pinned: then nothing moves, the paused line goes on, and the
    /// panel says which device is pinned.
    private func quickPress(say text: String?, logged: String? = nil) {
        if let a = focusedAgent, a.address.description != rules.speakingThread {
            if let other = pinnedElsewhere(a.address) {
                showPinned(other, "a quick press in the pane of \(a.address)")
                carryOn("after a press", .cancelled)
                return
            }
            speakFromHere(a.address)
            moveReading(to: a.address, "a quick press in its pane")
            return
        }
        if held?.item == nil, requeueStranded() {
            carryOn("after a press", .quick)
            return
        }
        // a quick press over a line skips it, without spoken words; with no line held it says what it always said
        if let text, held?.item == nil { tell(text, logged: logged) }
        carryOn("after a press", .quick)
    }

    /// A click on the panel's count. While a line of the focused agent is read here, it skips that line, as a quick press
    /// in its pane does: the line stays heard and reading goes on with the next one. Otherwise the focused agent becomes
    /// the speaking thread and its unheard lines are read. When it is the speaking thread already, its lines are being
    /// read, or are read now if nothing would read them.
    public func countClicked() {
        guard phase == .idle, let a = focusedAgent else {
            log("panel: count clicked, nothing to do (phase \(phase), focus \(Self.focusWords(focusNow)))")
            return
        }
        log("panel: count clicked for \(a.address)")
        if let item = playing, item.thread == a.address.description {
            stopVoice("skipped")
            skip(item)
            // An announcement of the focused agent, read while another thread is the speaking thread: the click is a signal
            // too, so the agent's own lines come next, not the other thread's.
            if item.thread != rules.speakingThread {
                if let other = pinnedElsewhere(a.address) { showPinned(other, "the count of \(a.address) was clicked") }
                else {
                    speakFromHere(a.address)
                    moveReading(to: a.address, "the count was clicked over its line")
                    return
                }
            }
            pump("count clicked")
            return
        }
        if let other = pinnedElsewhere(a.address) {
            showPinned(other, "the count of \(a.address) was clicked")
            return
        }
        speakFromHere(a.address)
        if a.address.description == rules.speakingThread {
            // its lines are read now if another device spoke for it until now, or nothing else would read them
            if !requeueStranded() { speakPending("count clicked") }
            pump("count clicked")
            return
        }
        moveReading(to: a.address, "the count was clicked")
    }

    /// The device pinned on the thread's machine when it is not this Mac (its name); nil when nothing or this Mac is pinned.
    /// From the note as last read (every five seconds, and at each write).
    private func pinnedElsewhere(_ a: TerminalAddress) -> String? {
        let note = notes[a.machine ?? ""]
        guard let d = note?.pin?.device, d != deviceId else { return nil }
        return note?.devices[d]?.name ?? d
    }

    /// Another device is pinned, so a signal moves nothing: a short notice on the panel, never spoken.
    private func showPinned(_ name: String, _ why: String) {
        lastNotice = "Pinned to \(name). Nothing moved."
        lastNoticeAt = Date()
        lastNoticeLasts = IndicatorState.noticeSeconds
        log("read: \(why): \(name) is pinned, so nothing moves (notice shown, not read)")
        onChange?()
    }

    /// A signal makes this Mac the device that speaks for the thread, through the same note writes as a message sent from
    /// here (`markDelivered`): this device is the one the thread last heard from, and its `seen` time is fresh. The note
    /// held here is changed at once, so the reading that follows already goes by it.
    private func speakFromHere(_ a: TerminalAddress) {
        let t = a.terminal, dev = deviceId, name = settings.deviceName, now = nowMs(), mk = a.machine ?? ""
        guard notes[mk]?.marks(t)?.from != dev else { return }
        var n = notes[mk] ?? VoiceNote()
        n.markFrom(t, device: dev, at: now); n.touchDevice(dev, name: name, now: now)
        notes[mk] = n
        log("read: this Mac speaks for \(a) from now on (a signal)")
        let access = hosts.notes(a.machine)
        background.append(Task { [weak self] in
            if let n = try? await access.update({ $0.markFrom(t, device: dev, at: now); $0.touchDevice(dev, name: name, now: now) }) {
                self?.notes[mk] = n
            }
        })
    }

    /// A signal moved the reading to another agent: it becomes the speaking thread (`open`) and its unheard lines are read,
    /// oldest first. The old speaking thread's line stops and its queue is dropped; nothing is skipped and nothing is said.
    /// What a press paused: the old thread's line stops; a line of the thread the reading moves to stops too (it is read
    /// again in its place when it is still unheard); an announcement of a third thread goes on; a notice is dropped.
    private func moveReading(to a: TerminalAddress, _ why: String) {
        let h = held
        log("read: reading moves to \(a) (\(why)), was \(rules.speakingThread ?? "none")")
        if h?.notice == true, noticePlaying {
            stopVoice("the paused notice is dropped")
        } else if let item = h?.item, item.thread == a.description, playing?.thread == item.thread, playing?.seq == item.seq {
            keepCut(item)
            stopVoice("reading moves to its thread")
            queue.stop(thread: item.thread)   // so `open` queues it again in its place while it is unheard
        }
        open(a)   // the old speaking thread's line is cut there (`makeSpeaking`), while `held` still knows what was heard
        held = nil
        if voice.isPaused {
            log("read: resume \(reading()) (reading moved)")
            voice.resume()
        }
        pump("reading moved")
    }

    /// Unheard lines of the speaking thread that are neither queued nor being read: a message to it that was refused or
    /// failed dropped its queue without marking them heard. They are queued again; true when any was.
    private func requeueStranded() -> Bool {
        guard let key = rules.speakingThread, !rules.muted, let info = threads[key], let upTo = queuedUpTo[key] else { return false }
        let heard = notes[info.address.machine ?? ""]?.marks(info.address.terminal)?.heard
        let pending = Set(queue.pending.filter { $0.thread == key }.map(\.seq))
        // lines above `upTo` are queued by the next look anyway
        let stranded = UnheardCount.unheard(lines: records[key] ?? [], heard: heard).filter {
            $0.seq <= upTo && !pending.contains($0.seq) && !(playing?.thread == key && playing?.seq == $0.seq)
        }
        guard !stranded.isEmpty else { return false }
        queuedUpTo[key] = nil
        speakPending("stranded lines")
        let queued = queuedUpTo[key] != nil
        if queued { log("read: \(stranded.count) unheard lines of \(key) were neither queued nor read; queued again") }
        return queued
    }

    /// What a quick press comes to (`act`). When the press may be the first tap of a double tap that could mean something,
    /// it waits for the double-tap window: the paused line stays paused, and a second tap drops it (`doubleTapped`); with no
    /// second tap it happens when the window closes, as it would have at once.
    private func quickPressEnds(_ act: @escaping () -> Void) {
        guard pressMayBeFirstTap else { act(); return }
        deferTokens += 1
        let token = deferTokens
        deferred = (token, act)
        log("talk: a tap; waiting \(TalkKeyTiming.doubleTapGap) s for a second one")
        let sleep = tapSleep
        deferredWindow = Task { [weak self] in
            await sleep(TalkKeyTiming.doubleTapGap)
            self?.doubleTapWindowClosed(token)
        }
    }

    private func doubleTapWindowClosed(_ token: Int) {
        guard let d = deferred, d.token == token else { return }
        deferred = nil
        log("talk: no second tap; the quick press goes ahead")
        d.apply()
    }

    // MARK: - send now

    /// A double tap of the talk key (`DoubleTapRecognizer`): send now, for the message this helper sent while its agent was
    /// working (`waitingThread`), whatever is in focus now. The agent takes it at once (`hear --now`); the outcome is told
    /// like any notice. With nothing waiting, nothing is done or said. A double tap never sends, keeps or cancels a recording:
    /// `endingPress` (a key combination, whose second press opened the microphone like any press) throws that press away
    /// without a word and lets the line it paused go on; with nothing waiting that press ends as any quick press would.
    public func doubleTapped(endingPress: Bool) async {
        // a press still being ended may be the message that waits (or the first tap, still being judged)
        while pressesEnding > 0 { await withCheckedContinuation { afterPresses.append($0) } }
        guard let w = waiting else {
            log("send now: double tap, nothing waiting")
            if endingPress { await talkEnded() }
            return
        }
        var resume = false
        if endingPress, phase == .starting || phase == .recording {
            holding = false
            if phase == .recording { mic.cancel() }
            phase = .idle; focusTask = nil
            onChange?()
            resume = true
        }
        if deferred != nil { deferred = nil; resume = true }
        if resume { carryOn("after a double tap", .cancelled) }
        await sendNow(w)
    }

    /// `hear --now` for the waiting message's thread, once herdr-core shows its agent still working in the turn the message
    /// went in. One line in the log; the outcome is told (and only shown while muted).
    private func sendNow(_ w: Waiting) async {
        let key = w.address.description
        let now = await focus.describe(w.address)
        guard let now, now.working, !Self.turnMoved(from: w.turn, to: now.turn) else {
            waiting = nil
            let why = now == nil ? "not found" : now?.working == false ? "not working" : "a later turn"
            log("send now: double tap, nothing waiting any more on \(key) (\(why))")
            return
        }
        let asked = Date()
        func took() -> Int { Int(Date().timeIntervalSince(asked) * 1000) }
        do {
            let reply = try await hosts.host(w.address.machine).hear(.now(terminal: w.address.terminal))
            log("send now: hear \(Self.reply(reply)) for \(key) in \(took()) ms")
            if reply.status == "now" {
                waiting = nil
                tell("Sent now.")
            } else {
                if reply.detail == "not-working" { waiting = nil }
                tell("Not sent now. " + (reply.refusal ?? "The machine did not do it (\(reply.status))."))
            }
        } catch {
            log("send now: hear failed for \(key) in \(took()) ms")
            let why = PlainError.message(error)
            tell("Could not send it now. \(why)", logged: "Could not send it now. (an error of \(EventLog.size(why)))")
        }
    }

    /// herdr-core counts finished turns: a higher count means the turn the message waited for is over.
    static func turnMoved(from sent: Int?, to now: Int?) -> Bool {
        guard let sent, let now else { return false }
        return now > sent
    }

    /// After a message went to an agent: it waits when the agent was working (the Core's `Delivery`), and a message that went
    /// in while the agent was not working means nothing waits there any more.
    private func noteWaiting(_ a: FocusedAgent, sent: Bool) {
        if sent, a.working {
            waiting = Waiting(address: a.address, turn: a.turn)
            log("send: \(a.address) was working; the message waits for its step to end (send now: double tap)")
        } else if waiting?.address == a.address {
            waiting = nil
        }
    }

    /// A quick press over a line: the line stays heard and is not read again; reading goes on with the next one.
    private func skip(_ item: SpeechQueue.Item) {
        log("talk: skipped a line \(item.thread) seq \(item.seq)")
        done.insert(metaKey(item.thread, item.seq))
        lastNotice = "Skipped"
        lastNoticeAt = Date()
        lastNoticeLasts = 2
        onChange?()
    }

    /// The whole message was the phrase that stops the agent: the turn is stopped and no text is sent. A waiting permission
    /// request is answered Deny first, as a spoken message would (glue: AppModel.stopByPhrase).
    private func stopAgent(_ a: FocusedAgent) async -> TalkResult {
        remember(a)
        if let m = a.address.machine { await reconcilePin(m) }
        makeSpeaking(a.address.description)
        phase = .idle
        carryOn("after stop")
        let host = hosts.host(a.address.machine)
        if a.blockedOnPermission { _ = try? await host.hear(.answer(terminal: a.address.terminal, allow: false, shown: nil)) }
        let asked = Date()
        let reply = try? await host.hear(.stop(terminal: a.address.terminal))
        log("stop: hear \(reply.map(Self.reply) ?? "failed") in \(Int(Date().timeIntervalSince(asked) * 1000)) ms")
        // a stopped turn hands a waiting message back to the program's input box: nothing waits to be sent now
        if waiting?.address == a.address { waiting = nil }
        let outcome = StopReport.outcome(reply)
        if let w = words(outcome) { tell(w) }
        return .stop(outcome)
    }

    /// Hands the words to the machine's `hear`, which tags, tidies, records and types them in (and answers a waiting
    /// permission request with Deny first). The reply being read in this thread is dropped and its note goes with the words.
    private func deliver(_ words: String, to a: FocusedAgent) async -> TalkResult {
        remember(a)
        let key = a.address.description
        sendHold.insert(key)
        if let m = a.address.machine { await reconcilePin(m) }
        let talkOver = takeInterruption(for: key)
        let earlier = kept.take(thread: key), earlierCut = keptCut.removeValue(forKey: key)
        makeSpeaking(key)
        phase = .idle
        let host = hosts.host(a.address.machine), access = hosts.notes(a.address.machine)
        let localHeard = notes[a.address.machine ?? ""]?.marks(a.address.terminal)?.heard
        let before = try? await access.read()
        if let before { notes[a.address.machine ?? ""] = before }
        let heard = before?.marks(a.address.terminal)?.heard
        // the lines this message marks heard that were never read: counted now, from the record as it is now
        await refreshRecord(key)
        let never = neverRead(key, heard: max(heard ?? 0, localHeard ?? 0), counted: talkOver.counted)
        let interruption = Interruption.combine(Interruption.combine(earlier, talkOver.note),
                                                never > 0 ? Interruption(unheardLines: never) : nil)
        log("send: not heard before this message: kept from a cut \(Self.noteWords(earlier)); never read \(never); "
            + "note \(Self.noteWords(interruption))")
        let result: TalkResult
        var messageSeq: Int?
        var delivered = false
        let asked = Date()
        func took() -> Int { Int(Date().timeIntervalSince(asked) * 1000) }
        do {
            let reply = try await host.hear(.message(terminal: a.address.terminal, device: deviceId, words: words, typed: false,
                                                     interruption: interruption))
            let how = reply.sent ? "sent" : reply.entered ? "entered" : "refused"
            log("send: hear \(how) (\(Self.reply(reply))) to \(a.address), \(EventLog.size(words)), in \(took()) ms")
            if reply.sent || reply.entered {
                noteWaiting(a, sent: reply.sent)
                messageSeq = await markDelivered(a.address, host: host, notes: access, heard: heard)
                delivered = true
                result = .sent(reply)
            } else {
                keepAgain(key, earlier: earlier, earlierCut: earlierCut, talkOver: talkOver)
                tell(reply.refusal ?? "The machine did not send it.")
                result = .refused(reply)
            }
        } catch {
            keepAgain(key, earlier: earlier, earlierCut: earlierCut, talkOver: talkOver)
            log("send: hear failed to \(a.address) in \(took()) ms")
            let why = PlainError.message(error)
            tell("Could not send. \(why)", logged: "Could not send. (an error of \(EventLog.size(why)))")
            result = .failed(PlainError.message(error))
        }
        await refreshRecord(key)
        if delivered { dropBeforeMessage(key, a.address, messageSeq: messageSeq) }
        sendHold.remove(key)
        carryOn("after send")
        speakPending("after send")
        return result
    }

    /// Lines of the thread that are unheard (after `heard` and the person's latest message) and were never read: not
    /// counted already (`counted`: queued or being read when the person talked) and not read here without a heard mark.
    private func neverRead(_ key: String, heard: Int, counted: Set<Int>) -> Int {
        UnheardCount.unheard(lines: records[key] ?? [], heard: heard).filter {
            !counted.contains($0.seq) && !readUnmarked.contains(metaKey(key, $0.seq))
        }.count
    }

    /// A message that did not go keeps what it would have carried about cut lines for the next one. Lines that only waited
    /// are not kept: they are still unheard, and are counted again when a message goes (or read before it).
    private func keepAgain(_ key: String, earlier: Interruption?, earlierCut: KeptCut?, talkOver: TalkOver) {
        guard let back = Interruption.combine(earlier, talkOver.line) else { return }
        keepAgain(back, for: key)
        keptCut[key] = talkOver.line?.heardTail != nil ? talkOver.cut : earlierCut
        log("send: not sent; kept for the next message to \(key): \(Self.noteWords(kept.pending[key]))")
    }

    /// What talking over a reply of the thread came to: the note (the line being read and the waiting lines), the part of
    /// it about the line alone, that line, and the seqs it counted.
    private struct TalkOver {
        var note: Interruption?
        var line: Interruption?
        var cut: KeptCut?
        var counted: Set<Int>
    }

    /// glue (the phone's Interruption use in AppModel.takeInterruption): what the person did not hear of this thread's reply
    /// when they talked over it. The rest of that reply is dropped.
    private func takeInterruption(for key: String) -> TalkOver {
        var reading: PlayingLine?
        let progress = voice.progress
        let line = held?.item ?? playing
        if let h = held, let item = h.item, item.thread == key {
            reading = h.heard   // what had been heard when the talk key paused it
        } else if let p = progress, let item = playing, item.thread == key {
            reading = PlayingLine(text: p.text, heardText: p.heardText, firstReading: true)
        }
        let waiting = queue.pending.filter { $0.thread == key }
        let queued = waiting.count
        let note = Interruption.forTalkingOver(playing: reading, queuedLines: queued)
        log("send: talked over: \(Self.describe(reading: reading, line: line, key: key, hasProgress: progress != nil)), "
            + "queued \(queued), note \(Self.noteWords(note))")
        var counted = Set(waiting.map(\.seq))
        var cut: KeptCut?
        if let item = held?.item ?? playing, item.thread == key {
            counted.insert(item.seq)
            cut = KeptCut(seq: item.seq, tail: note?.heardTail != nil)
        }
        if queued > 0 || playing?.thread == key { log("read: queue stopped for \(key) (talked over and sent)") }
        queue.stop(thread: key)
        if playing?.thread == key { stopVoice("talked over and sent") }
        return TalkOver(note: note, line: Interruption.forTalkingOver(playing: reading, queuedLines: 0), cut: cut, counted: counted)
    }

    /// What was being read when the person sent, as counts only.
    private static func describe(reading: PlayingLine?, line: SpeechQueue.Item?, key: String, hasProgress: Bool) -> String {
        if let r = reading {
            let heard = r.heardText.split(whereSeparator: \.isWhitespace).count
            let all = r.text.split(whereSeparator: \.isWhitespace).count
            return "reading this thread's line \(line.map { "seq \($0.seq)" } ?? ""), heard words \(heard) of \(all)"
        }
        if let p = line {
            return p.thread == key ? "reading this thread's line seq \(p.seq) but the voice reports nothing (not busy)"
                                   : "reading a line of \(p.thread) seq \(p.seq), not this thread"
        }
        return hasProgress ? "reading a notice" : "reading nothing"
    }

    /// glue (the phone's VoiceMachine.markDelivered): every line before the message counts as heard on every device, and
    /// this device is the one the thread last heard from.
    /// Returns the seq of this device's latest message in the thread, when the record showed it.
    private func markDelivered(_ a: TerminalAddress, host: VoiceHostAccess, notes access: NoteAccess, heard: Int?) async -> Int? {
        var messageSeq: Int?
        let t = a.terminal, dev = deviceId, name = settings.deviceName, now = nowMs(), mk = a.machine ?? ""
        if let lines = try? await host.record(terminal: t, after: heard ?? 0),
           let mine = lines.last(where: { $0.who == .me && $0.device == dev }) {
            messageSeq = mine.seq
            if let seq = UnheardCount.markOnSending(lines: lines, messageSeq: mine.seq, heard: heard) {
                if let n = try? await access.update({ $0.markHeard(t, seq: seq) }) { notes[mk] = n }
                try? await host.markHeardOnHost(terminal: t, seq: seq)
            }
        }
        if let n = try? await access.update({ $0.markFrom(t, device: dev, at: now); $0.touchDevice(dev, name: name, now: now) }) {
            notes[mk] = n
        }
        return messageSeq
    }

    /// The message went in: every line of the thread before it counts as heard here at once, a line of it still queued is
    /// removed and one being read is stopped. Lines that came after the message are not touched (they were held, not
    /// dropped, and are read next). Nothing here changes the note the message carried.
    private func dropBeforeMessage(_ key: String, _ a: TerminalAddress, messageSeq: Int?) {
        let lines = records[key] ?? []
        guard let cut = messageSeq ?? lines.last(where: { $0.who == .me && $0.device == deviceId })?.seq else { return }
        let mk = a.machine ?? ""
        if let seq = UnheardCount.markOnSending(lines: lines, messageSeq: cut, heard: notes[mk]?.marks(a.terminal)?.heard) {
            var n = notes[mk] ?? VoiceNote(); n.markHeard(a.terminal, seq: seq); notes[mk] = n
        }
        var removed = queue.pending.contains { $0.thread == key && $0.seq < cut }
        if let p = playing, p.thread == key, p.seq < cut { stopVoice("a message to its thread went in"); removed = true }
        if removed {
            let later = queue.pending.filter { $0.thread == key && $0.seq > cut }
            queue.stop(thread: key)
            for item in later { queue.add(item, .speak) }
            log("read: lines of \(key) before the message were removed from the queue")
        }
        countMayHaveChanged()
    }
}

/// How often the words while talking are made: the phone's pacing (AppModel.showWordsWhileTalking).
public enum LiveWordsPace {
    public static let rate = 16000.0
    /// Clips shorter than half a second are not transcribed.
    public static let shortest = 8000
    /// The wait before the next pass: a fifth of what was recorded, 0.7 seconds at least.
    public static func pause(afterSeconds seconds: Double) -> Double { max(0.7, seconds / 5) }
}

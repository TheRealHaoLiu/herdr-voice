import AVFoundation
import Combine
import CryptoKit
import HerdrVoiceCore
import SwiftUI
import UserNotifications
import UIKit

/// A line in the system log; in debug builds also appended to the file named by `-hv-log <file>`
/// (the simulator shares the Mac's filesystem, so a script can read it) and, with no argument at all, to a rolling
/// file in the app's own container (`EventLogFile`) that can be copied off a phone afterwards. Never carries secrets.
func hvLog(_ text: String) {
    NSLog("HV %@", text)
    #if DEBUG
    EventLogFile.shared.append(text)
    guard let path = ProcessInfo.processInfo.arguments.firstIndex(of: "-hv-log").map({ ProcessInfo.processInfo.arguments[$0 + 1] }) else { return }
    let line = String(format: "%.1f %@\n", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100000), text)
    if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? line.write(toFile: path, atomically: false, encoding: .utf8) }
    #endif
}

#if DEBUG
/// Debug builds keep the event log in a rolling file in the app's own container, from launch, with no launch argument:
/// `Documents/herdr-voice-events.log` and, once that is half a megabyte, the older half as `herdr-voice-events.log.1`
/// (a megabyte at most in all). It holds no spoken or typed words and not the names given to machines and sessions
/// (`LogScrub`). The two files can be copied off a phone with `devicectl`.
final class EventLogFile: @unchecked Sendable {
    static let shared = EventLogFile()
    static let fileName = "herdr-voice-events.log"
    private let log: RollingLog
    private let lock = NSLock()
    private var hidden: [String] = []
    private let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; f.timeZone = .current; return f
    }()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        log = RollingLog(directory: docs, name: Self.fileName, limit: 1_000_000)
    }

    var url: URL { log.current }

    /// Names the person gave (machines, sessions, this device) that the file must not hold.
    func hide(_ names: [String]) { lock.lock(); hidden = Array(Set(names.filter { $0.count >= 3 })); lock.unlock() }

    func append(_ text: String) {
        lock.lock(); let names = hidden; lock.unlock()
        log.append(stamp.string(from: Date()) + " " + LogScrub.forFile(text, hide: names))
    }
}
#endif

// MARK: - Small types the screens share

enum LinkStatus: Equatable {
    case connecting
    case online
    /// The machine did not accept this phone's key.
    case refused
    /// The machine presented a host key other than the pinned one.
    case hostKeyChanged(fingerprint: String, line: String)
    /// The first connection failed the way it does while iOS has not allowed local network access.
    case localNetwork
    case failed(String)

    var isOnline: Bool { self == .online }
}

/// What became of one of the person's own messages, as this device knows it (not written
/// to the record). A delivered message is later matched to its line in the record by `recordSeq`.
struct SentItem: Identifiable, Equatable {
    enum State: Equatable {
        case sending
        /// The machine typed and submitted the text.
        case delivered
        /// The same, while the agent was busy: the text waits for the agent.
        case waiting
        /// A typed slash command was entered as a command.
        case entered
        /// The machine refused it, in plain words (a command while the agent works, nothing left once tidied, ...).
        case notSent(String)
        /// The text sits in the session's input box, typed but not submitted (after a stop, say).
        case unsent
        case failed(String)
        /// A long silence ended the recording and the setting says not to send: what was heard waits for the person's tap.
        case held
    }
    let id = UUID()
    var thread: String
    var machineId: String
    var terminal: String
    /// What the bubble shows and the record holds (`(photo)` for a photo with no words).
    var words: String
    var spoken: Bool
    var interruption: Interruption?
    /// The picture's path on the machine, once it is handed to herdr-core.
    var image: String?
    /// A photo that is not handed to herdr-core yet (kept so that Retry can do it again).
    var photo: Data?
    var state = State.sending
    /// A waiting permission request was answered Deny before the message.
    var deniedFirst = false
    /// The record's last `seq` when it was sent: its line has a larger one.
    var seqBefore: Int
    var recordSeq: Int?
    /// herdr-core's turn counter when the text went in (a waiting mark clears once the counter has moved on).
    var turn: Int?
    var isPhoto: Bool { image != nil || photo != nil }
}

/// A word shown on a permission card while the card shows `request`.
struct CardNote: Equatable {
    var request: String
    var text: String
}

/// A picture shown full screen.
struct ViewedPicture: Identifiable {
    let id = UUID()
    var image: UIImage
    var name: String
}

enum Loading: Equatable { case no, loading, ready, failed(String) }

enum TalkPhase: Equatable {
    case idle
    /// Recording; `locked` after a tap, until Send or Cancel.
    case recording(locked: Bool)
    case hearing
}

enum ThreadSection: Int, CaseIterable {
    case needsYou, starting, done, working, idle
    var title: String {
        switch self {
        case .needsYou: return "Needs you"
        case .starting: return "Starting"
        case .done: return "Done"
        case .working: return "Working"
        case .idle: return "Idle"
        }
    }
}

/// One thread as a list shows it.
struct ThreadRow: Identifiable, Equatable {
    var id: String                 // core id + "/" + terminal id
    var machineId: String
    var machineName: String
    var terminal: String
    var name: String
    var state: String
    var app: String?
    var lastLine: RecordLine?
    var unheard: Int
    /// Milliseconds.
    var lastAt: Int64
    var space: String?
    var tab: String?
    var order: Int
    var section: ThreadSection

    var stateText: String {
        switch state {
        case "blocked": return "needs you"
        case "done": return "done"
        default: return state
        }
    }
}

/// An announcement that arrived: shown as a banner that opens its thread.
struct AnnouncementBanner: Equatable, Identifiable {
    var id: String { thread + "#" + String(seq) }
    var thread: String
    var seq: Int
    var name: String
    var text: String
}

/// What the person sees while adding the other machines through the first one.
struct HandoffItem: Identifiable, Equatable {
    var id: String { view.name }
    var view: MachineView
    var discovery: KeyHandoff.Discovery?
    var problem: String?
    var selected = true
}

func plain(_ error: Error) -> String {
    if let e = error as? SpeechError { return e.message }
    return PlainError.message(error)
}

// MARK: - The model

/// Everything the screens need. One instance for the whole app.
///
/// Note: the open thread (`openThread`), the speaker and its queue (`speaker`, `queue`,
/// `current`) and the talk state (`phase`) all live here. `AudioSession.configure()` (Speech.swift)
/// sets the session once at launch.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // The key. Only the public half is ever read out of Core.
    @Published private(set) var publicKeyLine = ""
    @Published private(set) var fingerprint = ""
    @Published private(set) var keyProblem: String?
    private var identity: SSHIdentity?

    // Machines and what they hold
    @Published private(set) var machines: [SavedMachine] = Store.machines
    @Published private(set) var status: [String: LinkStatus] = [:]
    @Published private(set) var threadsByMachine: [String: [AgentThread]] = [:]
    @Published private(set) var records: [String: [RecordLine]] = [:]
    @Published private(set) var notes: [String: VoiceNote] = [:]
    @Published private(set) var layouts: [String: HerdrLayout] = [:]

    // What is open and what is being said
    @Published var openThread: String?
    @Published private(set) var phase = TalkPhase.idle {
        didSet {
            // the microphone's audio state ends with the recording, whichever way it ended
            if case .recording = oldValue { if case .recording = phase {} else { keepAlive.setRecording(false) } }
        }
    }
    @Published private(set) var liveWords = ""
    @Published private(set) var hearing = Loading.no
    @Published private(set) var speaking = false
    @Published private(set) var spokenSeq: Int?
    /// The thread the line being read belongs to.
    @Published private(set) var spokenThread: String?
    @Published private(set) var banner: String?
    /// A message about what happened to the person's last spoken message, shown above the talk bar
    /// (not sent, too short, recording stopped). Stays until dismissed, the next touch, or `noticeSeconds`.
    @Published private(set) var notice: String?
    @Published private(set) var announcement: AnnouncementBanner?
    @Published private(set) var sending = false
    /// The person's own messages and what became of them, newest last.
    @Published private(set) var outbox: [SentItem] = []
    /// One lane per thread: its messages are sent one at a time, in order.
    private let lanes = SerialLanes()
    /// What the agent wrote during a turn: thread id, then the `seq` of the turn's last spoken line (C2).
    @Published private(set) var turnTexts: [String: [Int: String]] = [:]
    /// Threads whose turn is being stopped.
    @Published private(set) var stopping: Set<String> = []
    /// Threads whose Allow or Deny is on its way: their buttons are disabled meanwhile.
    @Published private(set) var answeringCard: Set<String> = []
    /// The request the lock-screen card shows with Allow, exactly as herdr-core gave it: what the card's Allow names.
    private var activityRequest: String?
    /// A word on a thread's permission card: Allow found another request on screen, and nothing was answered.
    @Published var cardNotes: [String: CardNote] = [:]
    /// The picture on screen full screen (C1).
    @Published var viewing: ViewedPicture?
    /// What a session that has not reported yet shows on its screen: a question with choices, or text as it is.
    @Published private(set) var startScreens: [String: StartScreen] = [:]
    /// What became of the last tap on such a question (a failed check), per thread.
    @Published private(set) var startNotes: [String: String] = [:]
    /// Threads whose question is being answered now.
    @Published private(set) var answering: Set<String> = []
    /// The first message of a session started from the app, sent once the program has reported.
    private var firstMessages: [String: String] = Store.firstMessages { didSet { Store.firstMessages = firstMessages } }
    private var firstMessageAges: [String: Date] = [:]
    /// What was typed in each thread and not sent, kept on the phone (`Drafts` in Core). Not published: the thread's field shows
    /// the text and hands every change here, and publishing each keystroke would redraw everything that watches the model.
    private var drafts = Store.drafts
    /// The pasteboard holds an image, so the chat offers a paste button (C1).
    @Published private(set) var pasteboardHasImage = false
    /// The speaking rules (Core): the speaking thread, mute and the announcements switch.
    @Published private(set) var rules = SpeakingState(speakingThread: nil, muted: Store.muted, announcements: Store.announcements)
    var speakingThread: String? { rules.speakingThread }
    var muted: Bool { rules.muted }

    // Settings
    /// The phone's voice for Chinese in a line (nil = the best Mandarin voice installed).
    @Published var chineseVoiceId: String? = Store.chineseVoiceId { didSet { Store.chineseVoiceId = chineseVoiceId; speaker.chineseId = chineseVoiceId } }
    /// The voice that reads Chinese now: the chosen one while it is installed, else the best Mandarin voice installed.
    var effectiveChineseVoice: VoiceOption? { ChineseVoices.resolve(chosen: chineseVoiceId, in: Speaker.installedVoices()) }
    @Published var listMode = Store.listMode { didSet { Store.listMode = listMode } }
    @Published var deviceName = Store.deviceName { didSet { Store.deviceName = deviceName } }
    /// The Hierarchy view's folded nodes (C4).
    @Published private(set) var folded = Store.folded
    @Published var keep = Store.keep { didSet { Store.keep = keep; Task { await applyConfig() } } }
    @Published var days = Store.days { didSet { Store.days = days; Task { await applyConfig() } } }
    @Published var quietMinutes = Store.quietMinutes { didSet { Store.quietMinutes = quietMinutes } }
    /// Read announcements aloud in any thread.
    @Published var announcements = Store.announcements { didSet { Store.announcements = announcements; rules.announcements = announcements } }
    /// Keep phantom voice messages from being sent.
    @Published var phantomGuard = Store.phantomGuard { didSet { Store.phantomGuard = phantomGuard } }
    /// The phrase for yes, as typed in Settings (empty means the default). Use `yesPhraseInUse` for what counts.
    @Published var yesPhrase = Store.yesPhrase { didSet { Store.yesPhrase = yesPhrase; if yesPhrase != oldValue { Task { await applyConfig() } } } }
    var yesPhraseInUse: String { VoiceGuard.resolvePhrase(yesPhrase) }
    /// The phrase that stops the agent, as typed in Settings (empty means "Sierra Tango"). It is never in use while it clashes with
    /// the phrase for yes (`stopPhraseInUse` is then nil); Settings says so.
    @Published var stopPhrase = Store.stopPhrase { didSet { Store.stopPhrase = stopPhrase } }
    var stopPhraseInUse: String? { StopPhrase.inUse(stop: stopPhrase, yes: yesPhrase) }
    var stopPhraseConflict: StopPhrase.Conflict? { StopPhrase.conflict(yes: yesPhrase, stop: stopPhrase) }
    /// Sets the phrase for yes unless it clashes with the phrase that stops the agent; the reason as a sentence when it does.
    func trySetYesPhrase(_ new: String) -> String? {
        if let c = StopPhrase.conflict(yes: new, stop: stopPhrase) { return c.message(yes: VoiceGuard.resolvePhrase(new), stop: StopPhrase.resolve(stopPhrase), forStop: false) }
        if yesPhrase != new { yesPhrase = new }
        return nil
    }
    func trySetStopPhrase(_ new: String) -> String? {
        if let c = StopPhrase.conflict(yes: yesPhrase, stop: new) { return c.message(yes: VoiceGuard.resolvePhrase(yesPhrase), stop: StopPhrase.resolve(new), forStop: true) }
        if stopPhrase != new { stopPhrase = new }
        return nil
    }
    /// Talk from the headset button. Off at first: turning it on stops other apps' audio.
    @Published var headsetButton = Store.headsetButton {
        didSet { Store.headsetButton = headsetButton; hvLog("setting: headset button \(headsetButton ? "on" : "off")"); syncHeadset() }
    }
    /// Keep idle silence off the headset: with the headset button wanted, the silent keep-alive loop plays through the phone's
    /// speaker while the app only waits (a headset connected to two devices answered it with play and pause by itself). On unless
    /// the person turned it off; the session's own copy is `AudioSessionState.idleSilenceOnSpeaker`.
    @Published var idleSilenceOnSpeaker = Store.idleSilenceOnSpeaker {
        didSet {
            Store.idleSilenceOnSpeaker = idleSilenceOnSpeaker
            hvLog("idle silence on the phone's speaker: \(idleSilenceOnSpeaker ? "on" : "off")")
            keepAlive.setIdleSilenceOnSpeaker(idleSilenceOnSpeaker)
        }
    }
    /// One press of the headset button starts a recording (`HeadsetButtonRules`). Off at first.
    @Published var onePressStarts = Store.onePressStarts {
        didSet {
            Store.onePressStarts = onePressStarts
            hvLog("one press starts a recording: \(onePressStarts ? "on" : "off")")
        }
    }
    /// Say the thread's name at a press. On at first; off: the tone alone.
    @Published var headsetName = Store.headsetName { didSet { Store.headsetName = headsetName; hvLog("setting: headset button says the name \(headsetName ? "on" : "off")") } }
    /// How long a recording the headset button started may be silent before it ends by itself (seconds; 0 = never), and what then
    /// becomes of it.
    @Published var silenceSeconds = Store.silenceSeconds { didSet { Store.silenceSeconds = silenceSeconds; hvLog("setting: long silence \(silenceSeconds == 0 ? "never" : "\(silenceSeconds) s")") } }
    @Published var silenceSends = Store.silenceSends { didSet { Store.silenceSends = silenceSends; hvLog("setting: after a long silence the message is \(silenceSends ? "sent" : "kept, not sent")") } }
    /// Favourite threads in the order in which they were starred.
    @Published private(set) var favourites = Store.favourites
    func isFavourite(_ id: String) -> Bool { favourites.contains(id) }
    func toggleFavourite(_ id: String) {
        favourites = FavouriteRound.toggled(favourites, id: id)
        Store.favourites = favourites
        hvLog("favourites: a star \(favourites.contains(id) ? "set" : "taken off"); \(favourites.count) in all")
    }
    /// One switch per kind of notification.
    @Published var notifyPermission = Store.notifyPermission { didSet { Store.notifyPermission = notifyPermission } }
    @Published var notifyAnnouncement = Store.notifyAnnouncement { didSet { Store.notifyAnnouncement = notifyAnnouncement } }
    /// Shows the explanation before the system asks for permission to notify.
    @Published var askNotifications = false
    @Published var notificationStatus: UNAuthorizationStatus = .notDetermined
    /// The app is holding its background session (a thread is open and the quiet time has not run out).
    @Published private(set) var awake = false

    let deviceId = Store.deviceId

    /// Shared with the client mode (`ClientModel`): one microphone, whichever mode is in use.
    let recorder = Recorder()
    private let speaker = Speaker()
    private let headset = HeadsetButton()
    private let cueVoice = CueVoice()
    private var headsetRules = HeadsetButtonRules()
    /// How the recording that is running (or starting) began; a finger on the app's own button is the only start the screen may end.
    private var recordingOrigin = RecordingOrigin.finger
    // the flow between a press and the first sound kept, and the call framework behind it
    private let flowBridge = FlowEffectsBridge()
    private var stubCall: StubCallFramework?
    private lazy var headsetRunner: HeadsetFlowRunner = {
        let framework: CallFramework
        if SpeechStub.on && ProcessInfo.processInfo.environment["HV_REAL_CALL"] != "1" {
            let c = StubCallFramework(); c.log = { hvLog($0) }; stubCall = c; framework = c
        } else {
            let c = CallKitFramework(); c.log = { hvLog($0) }
            let q = keepAlive.queue
            c.configureAudio = { q.configureForCall() }
            framework = c
        }
        flowBridge.handler = { [weak self] step in MainActor.assumeIsolated { self?.flowPerform(step) } }
        let r = HeadsetFlowRunner(effects: flowBridge, call: framework)
        r.trace = { hvLog($0) }
        runnerMade = true
        return r
    }()
    /// The runner above exists (looking at it must not make it, and its call framework, early).
    private var runnerMade = false
    private var flowTimers: [HeadsetFlowTimer: Task<Void, Never>] = [:]
    /// `systemUptime` at the press that started the flow, for the log.
    private var pressUptime: TimeInterval?
    /// Debug steps: which stretch of a line is being read.
    var speakingStretch: Int { speaker.stretchNumber }
    let keepAlive = KeepAlive()
    private let liveActivity = LiveActivityController()
    private var activityWatch: AnyCancellable?
    private var firstAudioKept = false
    private var recordingProblem: String?
    #if DEBUG
    /// Debug only: a content state pushed to the activity as it is (to photograph each set of buttons).
    var debugActivity: ThreadActivityAttributes.ContentState?
    #endif
    // notification bookkeeping (Notifications.swift)
    var ledger = EventLedger()
    var notifyBase: Set<String> = []
    var announceNotified: [String: Int] = [:]
    var permActive: [String: String] = [:]
    /// The screen the app is on has gone away (home screen or locked). Speech then needs the keep-alive.
    private(set) var inBackground = false
    private var runtimes: [String: Runtime] = [:]
    private var machineOfThread: [String: String] = [:]
    /// What waits to be read, in order (Core). `playing` is the line being read now.
    private var speech = SpeechQueue()
    private var playing: SpeechQueue.Item?
    private var meta: [String: Utterance] = [:]
    private var queuedUpTo: [String: Int] = [:]
    /// Announcements seen so far per thread, so each one is read once.
    private var announcedUpTo: [String: Int] = [:]
    private var readingOff: Task<Void, Never>?
    private var holdPending = false
    private var lockWanted = false
    /// The line a recording paused, with how far it had been heard at that moment (`pauseForTalking`); nil when the recording began
    /// with nothing being read. When the recording ends, `TalkOverRule` decides what becomes of it (`endTalkOver`).
    private struct PausedReply { var item: SpeechQueue.Item; var terminal: String; var line: PlayingLine }
    private var talkOver: PausedReply?
    /// What a headset silence cut or dropped, per thread, until the next message to that thread (Core, `SilencedReplies`).
    private var silenced = SilencedReplies()
    /// How a recording that was asked for ended before its recorder was up (a release, a Cancel); read when the recorder answers.
    private var endedBeforeStart: TalkOverEnding?
    /// A long silence (or the cap) ended the headset button's recording with nothing said: its drop is a skip, not a cancel.
    private var silenceEndedWithNothing = false
    /// The recording that just ended skipped the paused line: the headset's tone for it comes without words.
    private var skippedLine = false
    /// The headset's move says the new speaking thread's name first: nothing is read until it is said.
    private var holdReading = false
    /// Counts the headset's moves: only the latest move lets the lines be read (an earlier one that ends late changes nothing).
    private var moveCount = 0
    /// A finger is on the talk button (set by the button; a hold can only exist while it is true).
    private(set) var fingerDown = false
    /// Counts touches of the talk button (the button uses it to tell one touch from the next).
    private(set) var touchCount = 0
    private var touchedAt = Date()
    private var watchdog: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var announcementTask: Task<Void, Never>?
    private var shownBanners: Set<String> = []
    private var started = false
    private var suppressPump = false
    private var scheduled: Set<String> = []
    private var pictureCache: [String: UIImage] = [:]

    /// What is known about a line that waits or is being read, beside what `SpeechQueue` keeps.
    private struct Utterance: Equatable {
        var threadId: String
        var machineId: String
        var terminal: String
        var seq: Int
        /// The line as recorded.
        var words: String
        /// The person asked for it again (a replay of a line already heard).
        var replay = false
        var announcement = false
    }
    private func key(_ thread: String, _ seq: Int) -> String { "\(thread)|\(seq)" }

    private final class Runtime {
        var task: Task<Void, Never>?
        var link: MachineLink?
        var vm: VoiceMachine?
    }

    private init() {
        keepAlive.quietSeconds = { [weak self] in
            #if DEBUG
            if let s = DebugScript.value("-hv-quiet-seconds").flatMap(Double.init) { return s }
            #endif
            return Double((self?.quietMinutes ?? 30) * 60)
        }
        keepAlive.isBusy = { [weak self] in
            guard let self else { return false }
            return self.speaker.busy || self.phase != .idle || !self.speech.pending.isEmpty || self.sending
        }
        keepAlive.onInterruptionBegan = { [weak self] in self?.endHoldWithoutFinger("another app or the system took the audio", event: .systemInterruption) }
        keepAlive.onInterruptionEnded = { [weak self] in
            self?.reclaimButton("an interruption ended")
        }
        headset.log = { hvLog($0) }
        headset.onCommand = { [weak self] in self?.headsetCommand($0) }
        cueVoice.log = { hvLog($0) }
        recorder.log = { hvLog($0) }
        recorder.audioQueue = keepAlive.queue
        recorder.onLost = { [weak self] why in Task { @MainActor in self?.recordingLost(why) } }
        recorder.onFirstAudio = { [weak self] in Task { @MainActor in
            self?.firstAudioKept = true
            if let self, self.recordingOrigin == .headset { hvLog("headset: the first sound was kept \(self.sincePress()) after the press") }
        } }
        keepAlive.onChange = { [weak self] in
            guard let self else { return }
            self.awake = self.keepAlive.engaged
            self.syncActivity()
            self.syncHeadset()
        }
        keepAlive.log = { hvLog($0) }
        keepAlive.setIdleSilenceOnSpeaker(Store.idleSilenceOnSpeaker)   // the setting is known from the start
        hvLog("idle silence on the phone's speaker: \(Store.idleSilenceOnSpeaker ? "on" : "off")")
        hvLog("one press starts a recording: \(Store.onePressStarts ? "on" : "off")")
        liveActivity.log = { hvLog($0) }
        Notifier.shared.install { [weak self] id in self?.openFromOutside(id) }
        ActivityBridge.handler = { [weak self] in self?.activityAction($0) }
        speaker.log = { hvLog($0) }
        speaker.chineseId = chineseVoiceId
        let english = EnglishVoices.list(Speaker.installedVoices())
        let siri = english.filter { $0.id.lowercased().contains("siri") }
        hvLog("voices offered by iOS: \(english.count) English, \(siri.count) with \"siri\" in the identifier")
        for v in siri { hvLog("voice offered by iOS: \(v.name) | \(v.language) | \(v.qualityName)") }
        speaker.finished = { [weak self] in
            guard let self else { return }
            self.keepAlive.touch()
            self.playing = nil; self.speaking = false; self.spokenSeq = nil; self.spokenThread = nil
            if !self.suppressPump { self.pump() }
            self.scheduleReadingOff()
        }
    }

    // MARK: start

    func start() {
        guard !started else { return }
        started = true
        AudioSession.configure()
        warmVoice("launch")
        keepAlive.onEngaged = { [weak self] in self?.warmRecorder() }
        liveActivity.endStrays()
        let dropped = drafts.prune(now: Date())
        if dropped > 0 { Store.drafts = drafts }
        hvLog("drafts: \(drafts.count) kept, \(dropped) older than \(Drafts.keepDays) days dropped")
        activityWatch = objectWillChange
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncActivity(); self?.syncHeadset(); self?.notifyScan() }
        Task { await refreshNotificationStatus() }
        do {
            let id = try defaultKeyStore(comment: "herdr-voice-ios").loadOrCreate()
            identity = id; publicKeyLine = id.publicKeyLine; fingerprint = id.fingerprint
        } catch {
            keyProblem = "This phone could not make its key: \(plain(error))"
        }
        NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshPasteboard() }
        }
        refreshPasteboard()
        Task { await loadHearing() }
        if mode == .standalone { for m in machines { startMachine(m) } } else { ClientModel.shared.start() }
    }

    /// Which mode the app is in (`ModeSwitch` changes it).
    @Published var mode = ClientStore.mode

    /// The client mode takes over: every machine's connection is closed and the voice stops. What was shown stays.
    func suspendMachines() {
        hush()
        for (id, rt) in runtimes {
            rt.task?.cancel()
            if let l = rt.link { Task { await l.close() } }
            status[id] = nil
        }
        runtimes = [:]
        openThread = nil
        hvLog("machines: let go for the client mode")
    }

    /// Back from the client mode: every machine is connected again.
    func resumeMachines() {
        guard started else { return }
        for m in machines { startMachine(m) }
    }

    /// The screen the app is on came or went. Coming back counts as the person being here: a held session
    /// that was let go is taken up again for the open thread, and lines that waited are read.
    func sceneChanged(background: Bool) {
        inBackground = background
        hvLog("scene \(background ? "background" : "active")")
        if background { endHoldWithoutFinger("the app left the screen"); return }
        Task { await refreshNotificationStatus() }
        // before any line is read below, while nothing is spoken: the system may have unloaded the voice meanwhile
        warmVoice("the app came to the front")
        wake()
        refreshPasteboard()
        if rules.speakingThread != nil {
            keepAlive.engage()
            reclaimButton("the app came to the front")
            speakPending()
        }
    }

    /// The app is no longer the active one but is still on screen (a banner, the control centre, a call).
    func sceneInactive() {
        hvLog("scene inactive")
        endHoldWithoutFinger("something else took the screen")
    }

    private var voiceWarmUp = VoiceWarmUp()

    /// Loads the voice again (`SpeechVoice.warmUp`, silent, no audio session) when `VoiceWarmUp` allows it: never while a line
    /// is being spoken, waits to be, or the headset flow is about to say a name, and at most once a minute.
    private func warmVoice(_ why: String) {
        let busy = speaking || speaker.busy || !speech.pending.isEmpty || cueVoice.isSpeaking || (runnerMade && headsetRunner.isActive)
        guard voiceWarmUp.shouldWarm(now: ProcessInfo.processInfo.systemUptime, busy: busy) else { return }
        hvLog("voice: warmed (\(why))")
        SpeechVoice.warmUp { hvLog($0) }
    }

    /// Brings back any machine whose link dropped while the app was away.
    func wake() {
        for m in machines {
            let s = status[m.id]
            // coming back to the front tries again at once: a machine that waited for local network access may be
            // reachable now, and one that was backing off should not make the person wait
            if runtimes[m.id]?.task == nil || s == nil || s == .localNetwork || { if case .failed = s! { return true }; return false }() {
                hvLog("wake: trying \(m.name) again (\(s.map { "\($0)" } ?? "no status"))")
                startMachine(m)
            }
        }
    }

    // MARK: derived views

    var onlineMachines: [VoiceMachine] { runtimes.values.compactMap { $0.vm } }

    func machine(_ id: String) -> SavedMachine? { machines.first { $0.id == id } }
    func machineName(_ id: String) -> String { machine(id)?.name ?? "machine" }

    func lines(_ threadId: String) -> [RecordLine] { records[threadId] ?? [] }

    func thread(_ id: String) -> (machineId: String, thread: AgentThread)? {
        guard let mid = machineOfThread[id], let t = threadsByMachine[mid]?.first(where: { $0.id == id }) else { return nil }
        return (mid, t)
    }

    func heardMark(machineId: String, terminal: String) -> Int { notes[machineId]?.marks(terminal)?.heard ?? 0 }

    /// How many agent lines of a thread are still unheard: Core's rule (`UnheardCount`), the lines still in the
    /// record above the heard mark, so a record trimmed on the machine counts only what is left.
    func unheardCount(_ id: String) -> Int {
        guard let (mid, t) = thread(id) else { return 0 }
        return UnheardCount.count(lines: lines(id), heard: notes[mid]?.marks(t.terminal)?.heard)
    }

    var rows: [ThreadRow] {
        var out: [ThreadRow] = []
        for (mid, threads) in threadsByMachine {
            let layout = layouts[mid]
            for t in threads {
                let ls = lines(t.id)
                let last = ls.last
                let unheard = unheardCount(t.id)
                let place = layout?.places[t.terminal]
                let section: ThreadSection
                // the section is herdr-core's state as reported, never the unheard count (that is the row's badge)
                switch t.state {
                case "starting": section = .starting
                case "blocked", "error": section = .needsYou
                case "working": section = .working
                case "done": section = .done
                default: section = .idle
                }
                out.append(ThreadRow(
                    id: t.id, machineId: mid, machineName: machineName(mid), terminal: t.terminal, name: t.name,
                    state: t.state, app: t.app, lastLine: last, unheard: unheard,
                    lastAt: max((last?.at ?? 0) * 1000, t.statusMs ?? 0),
                    space: place?.space, tab: place?.tab, order: place?.order ?? Int.max, section: section))
            }
        }
        return out.sorted { $0.lastAt > $1.lastAt }
    }

    /// Who reads this thread's new lines aloud right now (a device id), if anyone.
    func speakingDevice(_ id: String) -> String? {
        guard let (mid, t) = thread(id), let note = notes[mid] else { return nil }
        return SpeakerRule.speakingDevice(pin: note.pin, marks: note.marks(t.terminal), devices: note.devices, now: nowMs())
    }

    /// The name of the session with this terminal id on the thread's machine; empty when it cannot be found.
    func sessionName(_ terminal: String, thread id: String) -> String {
        guard let mid = machineOfThread[id] else { return "" }
        return threadsByMachine[mid]?.first { $0.terminal == terminal }?.name ?? ""
    }

    func pin(_ id: String) -> Pin? { thread(id).flatMap { notes[$0.machineId]?.pin } }
    func deviceName(_ deviceId: String, thread id: String) -> String {
        if deviceId == self.deviceId { return "this iPhone" }
        return thread(id).flatMap { notes[$0.machineId]?.devices[deviceId]?.name } ?? "another device"
    }

    /// One short line for the voice control in a thread.
    func voiceSummary(_ id: String) -> String {
        let p = pin(id)
        if let s = speakingDevice(id) {
            return (s == deviceId ? "This iPhone speaks" : "\(deviceName(s, thread: id)) speaks") + (p?.device == s ? " (pinned)" : "")
        }
        if let d = p?.device { return "\(deviceName(d, thread: id)) is pinned but offline" }
        return "Nobody speaks yet: send a message from here"
    }

    // MARK: banner

    func flash(_ text: String, seconds: Double = 4) {
        banner = text
        bannerTask?.cancel()
        bannerTask = Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); if !Task.isCancelled { banner = nil } }
    }

    // MARK: machines

    func saveMachines() { Store.machines = machines }

    func addMachine(_ m: SavedMachine) {
        if let i = machines.firstIndex(where: { $0.id == m.id }) { machines[i] = m } else { machines.append(m) }
        saveMachines()
        startMachine(m)
    }

    func updateMachine(_ id: String, _ change: (inout SavedMachine) -> Void) {
        guard let i = machines.firstIndex(where: { $0.id == id }) else { return }
        change(&machines[i]); saveMachines()
    }

    func removeMachine(_ id: String) {
        runtimes[id]?.task?.cancel()
        if let l = runtimes[id]?.link { Task { await l.close() } }
        runtimes[id] = nil
        machines.removeAll { $0.id == id }; saveMachines()
        status[id] = nil; notes[id] = nil; layouts[id] = nil
        for t in threadsByMachine[id] ?? [] { records[t.id] = nil; machineOfThread[t.id] = nil }
        threadsByMachine[id] = nil
        if let o = openThread, machineOfThread[o] == nil { openThread = nil }
    }

    /// The person accepts the host key a machine now presents, after reading the explanation.
    func acceptNewHostKey(_ id: String) {
        guard case .hostKeyChanged(_, let line) = status[id] ?? .connecting else { return }
        updateMachine(id) { $0.hostKeys = [line] }
        if let m = machine(id) { startMachine(m) }
    }

    func retry(_ id: String) { if let m = machine(id) { startMachine(m) } }

    /// Reads a machine's host key without trusting it (for the accept-once screen).
    func probeHostKey(_ endpoint: SSHEndpoint) async throws -> HostKeyInfo {
        #if DEBUG
        if DebugScript.fakeLocalNetwork { throw SSHError.connectFailed("No route to host (errno: 65)") }
        #endif
        return try await SSHConnection.probeHostKey(of: endpoint, timeout: 10)
    }

    /// Signs in once with the pinned key to prove the account accepts this phone's key.
    func testConnection(_ endpoint: SSHEndpoint, hostKey: String) async throws -> HelloInfo {
        guard let identity else { throw SSHError.authenticationFailed }
        let link = try await MachineLink.connect(endpoint: endpoint, identity: identity, hostKeys: [hostKey], timeout: 10)
        let hello = link.hello
        await link.close()
        return hello
    }

    private func setStatus(_ id: String, _ s: LinkStatus) { if machine(id) != nil { status[id] = s } }

    private func startMachine(_ m: SavedMachine) {
        runtimes[m.id]?.task?.cancel()
        let rt = Runtime()
        runtimes[m.id] = rt
        rt.task = Task { [weak self] in await self?.run(m.id, rt) }
    }

    private func connectAny(_ saved: SavedMachine, _ identity: SSHIdentity) async throws -> MachineLink {
        #if DEBUG
        if DebugScript.fakeLocalNetwork { throw SSHError.connectFailed("No route to host (errno: 65)") }   // what iOS gives without local network access
        #endif
        var lastError: Error = SSHError.closed
        for ep in saved.endpoints {
            do {
                let link = try await MachineLink.connect(endpoint: ep, identity: identity, hostKeys: saved.hostKeys, timeout: 8)
                if ep.host != saved.host { updateMachine(saved.id) { m in m.altHosts = ([m.host] + m.altHosts).filter { $0 != ep.host }; m.host = ep.host } }
                return link
            } catch let e as SSHError {
                switch e {
                case .hostKeyMismatch, .authenticationFailed: throw e // another address will not change that
                default: lastError = e
                }
            }
        }
        throw lastError
    }

    private func run(_ id: String, _ rt: Runtime) async {
        var backoff = 2.0
        while !Task.isCancelled {
            guard let saved = machine(id), let identity else { return }
            setStatus(id, .connecting)
            do {
                let link = try await connectAny(saved, identity)
                let vm = VoiceMachine(link: link, deviceId: deviceId, deviceName: deviceName)
                rt.link = link; rt.vm = vm
                if saved.coreId != link.coreId { updateMachine(id) { $0.coreId = link.coreId } }
                try await vm.prepare(retention: Retention(keep: keep, days: days), yes: yesPhrase)
                let (_, events) = try await link.subscribe()
                await refreshNote(id)
                await refreshLayout(id)
                await refreshThreads(id)
                await refreshRecords(id, all: true)
                setStatus(id, .online)
                Store.reached.insert(id)
                backoff = 2
                _ = try? await PinSync.reconcile(onlineMachines)
                await refreshNote(id)
                speakPending()
                let poller = Task { [weak self] in await self?.poll(id) }
                for await ev in events { handle(ev, id) }
                poller.cancel()
                await link.close()
                rt.link = nil; rt.vm = nil
                if Task.isCancelled { return }
                setStatus(id, .failed("The connection to the machine was lost. Reconnecting…"))
            } catch SSHError.hostKeyMismatch(let fp, let line) {
                setStatus(id, .hostKeyChanged(fingerprint: fp, line: line)); return
            } catch SSHError.authenticationFailed {
                setStatus(id, .refused); return
            } catch {
                if Task.isCancelled { return }
                if !Store.reached.contains(id), LocalNetwork.looksBlocked(error, host: saved.host) {
                    hvLog("machine \(saved.name): the first connection failed like a missing local network permission (\(plain(error)))")
                    setStatus(id, .localNetwork)
                } else {
                    setStatus(id, .failed(Unreachable.reason(error, host: saved.host)))
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
            backoff = min(backoff * 2, 30)
        }
    }

    private func handle(_ ev: HerdrEvent, _ id: String) {
        switch ev {
        case .turn(let terminal, _, _):
            scheduleRefresh(id)
            Task { await captureTurn(machineId: id, terminal: terminal) }
        case .status, .terminal: scheduleRefresh(id)
        case .doc(let name, _):
            if name == VoiceNote.noteName { Task { await refreshNote(id); speakPending() } }
            else if name == "herdr-app" { Task { await refreshLayout(id) } }
        case .missed: Task { await refreshThreads(id); await refreshRecords(id, all: true); await refreshNote(id) }
        case .heartbeat: break
        }
    }

    private func scheduleRefresh(_ id: String) {
        guard !scheduled.contains(id) else { return }
        scheduled.insert(id)
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            scheduled.remove(id)
            await refreshThreads(id)
            await refreshRecords(id, all: true) // an announcement can come in any thread
        }
    }

    private func poll(_ id: String) async {
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if Task.isCancelled { return }
            tick += 1
            guard let vm = runtimes[id]?.vm else { return }
            if tick % 40 == 0 { try? await vm.heartbeat() }
            await refreshStarting(id)
            await refreshRecords(id, all: tick % 4 == 0)
            if tick % 4 == 0 { await refreshNote(id); speakPending() }
        }
    }

    // MARK: refreshing

    func refreshNote(_ id: String) async {
        guard let vm = runtimes[id]?.vm, let r = try? await vm.notes.read() else { return }
        if notes[id] != r.note { notes[id] = r.note }
    }

    func refreshLayout(_ id: String) async {
        guard let api = runtimes[id]?.link?.api, let d = try? await api.docGet("herdr-app") else { return }
        let l = HerdrLayout(note: d.value)
        if layouts[id] != l { layouts[id] = l }
    }

    func refreshThreads(_ id: String) async {
        guard let vm = runtimes[id]?.vm, let ts = try? await vm.threads() else { return }
        if threadsByMachine[id] != ts { threadsByMachine[id] = ts }
        for t in ts { machineOfThread[t.id] = id }
        clearWaitingMarks(ts)
        // a first message kept for a session that no longer exists on this machine is let go
        let prefix = vm.coreId + "/"
        for k in firstMessages.keys where k.hasPrefix(prefix) && !ts.contains(where: { $0.id == k }) {
            // the session may not be listed yet in the first moments after it was started: only let go of an old entry
            if firstMessageAges[k].map({ Date().timeIntervalSince($0) > 120 }) ?? true { firstMessages[k] = nil; hvLog("first message of a session that is gone was dropped") }
        }
        startedSessionsReady(ts)
    }

    /// Reads the records of this machine's threads: the open one always, the rest when `all`.
    func refreshRecords(_ id: String, all: Bool) async {
        guard let vm = runtimes[id]?.vm else { return }
        let threads = threadsByMachine[id] ?? []
        for t in threads where all || t.id == openThread || t.id == rules.speakingThread {
            guard var fresh = try? await vm.readRecord(t.terminal) else { continue }
            let old = records[t.id]
            // With None for messages kept a heard line is removed from the machine at once. The thread that is open keeps
            // showing what it has already loaded; after it is left and opened again only unheard lines are there.
            if Retention(keep: keep, days: days).keepsNone, t.id == openThread, let old, !old.isEmpty {
                let have = Set(fresh.map(\.seq))
                let gone = old.filter { !have.contains($0.seq) && $0.seq < (fresh.first?.seq ?? Int.max) }
                if !gone.isEmpty { fresh = gone + fresh }
            }
            if old == fresh { continue }
            records[t.id] = fresh
            if let old {
                let before = old.last?.seq ?? 0
                let arrived = fresh.filter { $0.seq > before && $0.isAgent }
                // Lines for a thread other than the speaking one are unheard, with a tap on the phone.
                if !arrived.isEmpty && t.id != rules.speakingThread { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            } else {
                // First sight of this thread's record: what is in it already is not new, so an old announcement
                // is never read out as if it had just come.
                let now = Int64(Date().timeIntervalSince1970)
                announcedUpTo[t.id] = max(announcedUpTo[t.id] ?? 0, fresh.last(where: { now - $0.at > 20 })?.seq ?? 0)
            }
            speakPending()
        }
        for t in threads { reconcileOutbox(t.id) }
    }

    /// Writes the settings every machine keeps in its `config` (retention and the phrase for yes) to every connected machine.
    private func applyConfig() async {
        let r = Retention(keep: keep, days: days)
        for vm in onlineMachines { _ = try? await vm.host.install(retention: r, yes: yesPhrase) }
    }

    // MARK: opening a thread

    /// The person opens a thread. It becomes the speaking thread: the old speaking
    /// thread's voice stops at once, and this thread's unheard lines are read.
    func open(_ id: String) {
        openThread = id
        makeSpeaking(id, readNow: true)
    }

    /// The thread becomes the speaking thread (the rules of opening it; the screen is another matter). `readNow: false`: its unheard
    /// lines are not read yet (the headset's move says the thread's name first and then calls `speakPending`).
    private func makeSpeaking(_ id: String, readNow: Bool) {
        let before = rules.speakingThread
        if let old = rules.open(id) {
            hvLog("speaking thread moves from \(terminalName(old)) to \(terminalName(id))")
            speech.stop(thread: old)
            queuedUpTo[old] = nil
            if playing?.thread == old { stopSpeaking() }
        }
        if before != id { queuedUpTo[id] = nil }   // a thread that was already speaking keeps what it queued
        syncHeadset()   // before the session is taken, so that it is taken without mixing when the button is wanted
        keepAlive.engage()
        if readNow { speakPending() }
        explainNotificationsIfNeeded()
        Task {
            if let mid = machineOfThread[id] { await refreshRecords(mid, all: false); await refreshNote(mid); speakPending() }
        }
    }

    /// The thread's screen went away (back to the list, or the view was torn down). The speaking thread does
    /// not change: its voice carries on, and it is still kept alive. Only a recording is thrown away.
    func close(_ id: String) {
        guard openThread == id else { return }
        openThread = nil
        if recordingOrigin == .finger { cancelRecording(ending: .leftThread) }   // only a recording the screen's own button began goes with the screen
        if Retention(keep: keep, days: days).keepsNone, let (mid, t) = thread(id) {
            // what the thread showed only because it was open is let go now
            let ls = lines(id)
            let floor = UnheardCount.floor(lines: ls, heard: heardMark(machineId: mid, terminal: t.terminal))
            records[id] = ls.filter { $0.seq > floor }
        }
        hvLog("thread screen closed; speaking thread stays \(rules.speakingThread.map(terminalName) ?? "none")")
    }

    private func terminalName(_ id: String) -> String { thread(id)?.thread.terminal ?? id }

    // MARK: speaking

    /// Gets the recorder ready, with the microphone closed, once the session is held.
    private func warmRecorder() {
        let r = recorder
        keepAlive.runOnAudioQueue { r.prepare() }
    }

    /// The rules for who speaks and for announcements, applied to what is in the records. The
    /// speaking thread's new lines are read in order; an announcement in any thread is read next, with its
    /// session's name first. Whether a line is read at all is `SpeakingRules.decide` (mute, the switch, the
    /// thread) and whether this device is the one that speaks is `SpeakerRule.shouldSpeak`.
    func speakPending() {
        guard canSpeak else { return }
        let nowSeconds = Int64(Date().timeIntervalSince1970)
        for (mid, threads) in threadsByMachine {
            guard let note = notes[mid] else { continue }
            for t in threads {
                let id = t.id
                let isSpeaking = id == rules.speakingThread
                let allLines = lines(id)
                let heard = heardMark(machineId: mid, terminal: t.terminal)
                let floor = isSpeaking ? max(heard, queuedUpTo[id] ?? 0) : max(heard, announcedUpTo[id] ?? 0)
                // the person's own latest message ends what came before it: those lines are never unheard
                let toRead = UnheardCount.unheard(lines: allLines, heard: floor)
                let speaksHere = SpeakerRule.shouldSpeak(me: deviceId, pin: note.pin, marks: note.marks(t.terminal), devices: note.devices, now: nowMs())
                for l in toRead {
                    let announce = l.who == .announce
                    guard isSpeaking || announce else { continue }
                    // an old announcement (the app was away) is not news
                    if !isSpeaking && nowSeconds - l.at > 120 { announcedUpTo[id] = l.seq; continue }
                    let arriving = ArrivingLine(thread: id, isAnnouncement: announce, fromTerminal: l.fromTerminal)
                    let decision = SpeakingRules.decide(arriving, state: rules)
                    if announce && announcements && id != openThread && nowSeconds - l.at <= 120 { showAnnouncement(thread: id, name: t.name, line: l) }
                    guard decision != .leaveUnheard else {
                        if !isSpeaking { announcedUpTo[id] = l.seq }   // seen; it waits as unheard
                        else { break }                                  // muted: leave the rest, read them on unmute
                        continue
                    }
                    if !isSpeaking { announcedUpTo[id] = l.seq }
                    guard speaksHere else { if isSpeaking { break } else { continue } }
                    enqueue(l, thread: t, machineId: mid, decision: decision, replay: false)
                    if isSpeaking { queuedUpTo[id] = l.seq }
                }
            }
        }
        pump()
    }

    private func enqueue(_ l: RecordLine, thread t: AgentThread, machineId mid: String, decision: SpeakingDecision, replay: Bool) {
        let arriving = ArrivingLine(thread: t.id, isAnnouncement: l.who == .announce, fromTerminal: l.fromTerminal)
        let fromName = l.fromTerminal.flatMap { from in threadsByMachine[mid]?.first { $0.terminal == from }?.name }
        let text = SpeakingRules.spokenText(words: l.words, line: arriving, decision: decision, sessionName: t.name, fromName: fromName)
        meta[key(t.id, l.seq)] = Utterance(threadId: t.id, machineId: mid, terminal: t.terminal, seq: l.seq, words: l.words,
                                           replay: replay, announcement: l.who == .announce)
        speech.add(SpeechQueue.Item(thread: t.id, seq: l.seq, text: text), decision)
    }

    /// An announcement arrived: a banner that opens its thread.
    private func showAnnouncement(thread id: String, name: String, line l: RecordLine) {
        let b = AnnouncementBanner(thread: id, seq: l.seq, name: name, text: l.words)
        guard shownBanners.insert(b.id).inserted else { return }
        announcement = b
        hvLog("banner: announcement in \(terminalName(id)) seq \(l.seq)")
        announcementTask?.cancel()
        announcementTask = Task { try? await Task.sleep(nanoseconds: 8_000_000_000); if !Task.isCancelled, announcement == b { announcement = nil } }
    }

    /// The person taps the announcement banner: its thread opens.
    func openAnnouncement() {
        guard let b = announcement else { return }
        announcement = nil
        hvLog("banner tapped: opens \(terminalName(b.thread))")
        Nav.shared.sheet = nil
        Nav.shared.path = [b.thread]
    }

    func dismissAnnouncement() { announcement = nil }

    /// With the screen gone, the app speaks only while it holds its background session. After the quiet
    /// time lines wait as unheard, and are read when the person comes back.
    private var canSpeak: Bool { !inBackground || keepAlive.engaged }

    private func pump() {
        guard canSpeak, phase == .idle, !speaker.busy, playing == nil, !holdReading else { return }
        guard let item = speech.advance() else { return }
        guard let m = meta[key(item.thread, item.seq)] else { return pump() }
        readingOff?.cancel()
        playing = item; speaking = true; spokenSeq = item.seq; spokenThread = item.thread
        keepAlive.touch()
        hvLog("speak thread=\(m.terminal) seq=\(item.seq) kind=\(m.announcement ? "announce" : "line") replay=\(m.replay ? 1 : 0) scene=\(inBackground ? "background" : "active") keepalive=\(keepAlive.engaged) text=\"\(item.text.prefix(60))\"")
        // A line counts as heard when it starts playing. An announcement in another thread is marked only when
        // no earlier line of that thread is still unheard: the mark is one number and would hide those lines.
        if !m.replay, !hasEarlierUnheard(thread: item.thread, machineId: m.machineId, terminal: m.terminal, seq: item.seq) {
            notes[m.machineId]?.markHeard(m.terminal, seq: item.seq)
            if let vm = runtimes[m.machineId]?.vm { Task { try? await vm.markHeard(m.terminal, seq: item.seq) } }
        }
        keepAlive.engage()
        reclaimButton("a line is read aloud")
        // other apps are paused before the first word
        keepAlive.setReading(true) { [weak self] in self?.begin(item) }
    }

    /// Lines of the thread above the heard mark and below `seq` that are neither waiting in the queue (they will
    /// be read soon) nor being read: they would be hidden by a mark at `seq`.
    private func hasEarlierUnheard(thread id: String, machineId: String, terminal: String, seq: Int) -> Bool {
        let heard = heardMark(machineId: machineId, terminal: terminal)
        let waiting = Set(speech.pending.filter { $0.thread == id }.map(\.seq))
        return UnheardCount.unheard(lines: lines(id), heard: heard).contains { $0.seq < seq && !waiting.contains($0.seq) }
    }

    private func begin(_ item: SpeechQueue.Item) {
        guard playing == item, !speaker.busy else { return }   // stopped while the session was changing
        // The line is read stretch by stretch, each in a voice of its language: the phone's voice for English, the phone's
        // Chinese voice for Chinese.
        speaker.read(SpeakPart.parts(of: item.text), line: item.text)
    }

    /// Nothing is being read and nothing waits: the other apps may resume. A short wait first, so that the next
    /// line (or a replay) does not let them go for a moment and pause them again.
    private func scheduleReadingOff() {
        readingOff?.cancel()
        readingOff = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled, self.playing == nil, !self.speaker.busy else { return }
            self.keepAlive.setReading(false)
        }
    }

    /// Stops the voice and drops what was waiting.
    func hush() {
        speech.stopAll()
        stopSpeaking()
    }

    private func stopSpeaking() {
        suppressPump = true
        speaker.stop()
        suppressPump = false
        playing = nil; speaking = false; spokenSeq = nil; spokenThread = nil
        scheduleReadingOff()
    }

    // MARK: mute

    /// Mute for the whole app: nothing is read aloud; lines that arrive stay unheard.
    /// Turning it off reads the speaking thread's unheard lines.
    func setMuted(_ on: Bool) {
        guard on != rules.muted else { return }
        let toRead = rules.setMuted(on)
        Store.muted = on
        hvLog("mute \(on ? "on" : "off")")
        if on {
            speech.stopAll()
            stopSpeaking()
            queuedUpTo = [:]        // what was waiting stays unheard and is read again when mute ends
        } else if toRead != nil {
            speakPending()
        }
    }

    // MARK: replay

    /// Tapping a line plays it again, in this thread. Tapping the line that is being read stops it.
    func replay(_ line: RecordLine, in id: String) {
        guard phase == .idle, let (mid, t) = thread(id) else { return }
        if speaking, spokenThread == id, spokenSeq == line.seq {
            hvLog("tap: stopped the line being read seq \(line.seq)")
            speech.stop(thread: id)
            stopSpeaking()
            return
        }
        speech.stopAll()
        stopSpeaking()
        hvLog("tap: plays seq \(line.seq) again")
        enqueue(line, thread: t, machineId: mid, decision: .speakNext, replay: true)
        pump()
    }

    /// Marks everything in a thread as heard without playing it.
    func markAllHeard(_ id: String) {
        guard let (mid, t) = thread(id), let last = lines(id).last(where: { $0.isAgent }) else { return }
        notes[mid]?.markHeard(t.terminal, seq: last.seq)
        if let vm = runtimes[mid]?.vm { Task { try? await vm.markHeard(t.terminal, seq: last.seq) } }
    }

    /// What the person did not hear, when they talk over a reply; drops the rest of that reply. A replay of a
    /// line that was already heard adds no note about being cut off.
    private func takeInterruption(for id: String) -> Interruption? {
        var reading: PlayingLine?
        if let t = talkOver {
            // a recording paused the line: what had been heard when it started, whatever the voice did afterwards
            if t.item.thread == id { reading = t.line }
            hvLog("talk over: the message is sent; the paused line is dropped thread=\(t.terminal) seq=\(t.item.seq)")
        } else if let p = speaker.progress, let item = playing, item.thread == id {
            reading = PlayingLine(text: p.text, heardText: p.heardText, firstReading: !(meta[key(item.thread, item.seq)]?.replay ?? false))
        }
        talkOver = nil
        let queued = speech.pending.filter { $0.thread == id }.count
        let now = Interruption.forTalkingOver(playing: reading, queuedLines: queued)
        speech.stop(thread: id)
        stopSpeaking()
        let earlier = silenced.take(thread: id)
        if let e = earlier { hvLog("send: the notes kept from a silence go with this message (\(e.heardTail == nil ? "no" : "a") cut line, \(e.unheardLines) not heard)") }
        return Interruption.combine(earlier, now)
    }

    /// A recording is starting: the line being read pauses, and how far the person had heard it is kept now, so the note a sent
    /// message carries is right whatever happens to the voice afterwards. Called at each pause of one recording (the headset's call
    /// way pauses more than once): the line already kept stays kept.
    private func pauseForTalking() {
        if speaker.busy, let item = playing {
            if talkOver?.item != item, let p = speaker.progress {
                let m = meta[key(item.thread, item.seq)]
                talkOver = PausedReply(item: item, terminal: m?.terminal ?? item.thread,
                                       line: PlayingLine(text: p.text, heardText: p.heardText, firstReading: !(m?.replay ?? false)))
                hvLog("talk over: a recording pauses the line thread=\(m?.terminal ?? item.thread) seq=\(item.seq)")
            }
        } else {
            talkOver = nil   // nothing is being read: the recording pauses nothing
        }
        skippedLine = false
        speaker.pause()
    }

    /// A recording has ended in a way other than a send (a send drops the line in `takeInterruption`): the line it paused resumes or
    /// is skipped, as `TalkOverRule` says; this is the one place the app carries that out. With no line paused by the recording, the
    /// voice is resumed as it always was (a no-op unless something paused it). The caller reads on with `pump()`. `why`: for the log,
    /// when the ending's own name would say less.
    @discardableResult
    private func endTalkOver(_ ending: TalkOverEnding, why: String? = nil) -> TalkOverAnswer? {
        let paused = talkOver
        talkOver = nil
        let answer = TalkOverRule.answer(ending, replyPaused: paused != nil)
        guard let p = paused else { speaker.resume(); return nil }
        let still = speaker.busy && playing == p.item   // the paused line is still the one the voice holds
        switch answer {
        case .skip?:
            skippedLine = true
            if still {
                hvLog("skipped a line: thread=\(p.terminal) seq=\(p.item.seq) (\(why ?? ending.rawValue))")
                stopSpeaking()   // it counted as heard when it began; what waits is read next
            } else {
                hvLog("talk over: \(why ?? ending.rawValue): the paused line had already stopped thread=\(p.terminal) seq=\(p.item.seq)")
                speaker.resume()
            }
        default:
            hvLog("talk over: \(why ?? ending.rawValue): the line \(still ? "resumes" : "had already stopped") thread=\(p.terminal) seq=\(p.item.seq)")
            speaker.resume()
        }
        return answer
    }

    // MARK: notices

    /// A message about the person's last spoken message, above the talk bar. It stays for a while, or until the
    /// person dismisses it or touches the talk button again.
    func showNotice(_ text: String, seconds: Double = 12) {
        notice = text
        hvLog("notice: \(text)")
        UIAccessibility.post(notification: .announcement, argument: text)
        noticeTask?.cancel()
        noticeTask = Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); if !Task.isCancelled { notice = nil } }
    }

    func dismissNotice() { notice = nil; noticeTask?.cancel() }

    // MARK: talking

    func loadHearing() async {
        if hearing == .loading || hearing == .ready { return }
        hearing = .loading
        hearingDownloads = !LocalSpeech.hearingModelIsOnThePhone
        if hearingDownloads { hvLog("speech model: downloading the English-only model (first launch after the update)") }
        do { try await LocalSpeech.shared.prepareHearing(); hearing = .ready; hvLog("speech model: ready") }
        catch { hearing = .failed(plain(error)) }
    }

    /// The model is being downloaded, not just loaded (the first launch after the model changed). The screens say so.
    @Published private(set) var hearingDownloads = false
    /// What the screens say while the speech model is not ready, or nil.
    var hearingNotice: String? {
        switch hearing {
        case .loading:
            return hearingDownloads ? "The speech model has changed to an English-only one. Downloading it now; this happens once."
                                    : "Loading the speech model…"
        case .failed(let why): return "The speech model could not load. \(why)"
        default: return nil
        }
    }

    private func microphoneState() -> AVAudioApplication.recordPermission {
        SpeechStub.on ? .granted : AVAudioApplication.shared.recordPermission
    }

    // The talk button reports its touch to the model; the model decides everything else, so that a hold can
    // end in every way a touch can end (see `endHoldWithoutFinger`).

    /// The thread a recording goes to: the open one, or, with the list showing (a recording started from the headset),
    /// the speaking thread.
    var talkTarget: String? { openThread ?? rules.speakingThread }

    /// The finger went down on the talk button.
    func talkTouchBegan() {
        if headsetRunner.isActive && !headsetRunner.flow.isRecording {
            hvLog("talk: touch ignored: a headset message is starting")
            return
        }
        if phase == .idle && !holdPending { recordingOrigin = .finger }   // a recording the screen's own button begins is a hold
        fingerDown = true
        touchCount += 1
        touchedAt = Date()
        hvLog("talk: touch began")
        holdBegan()
    }

    /// The finger was lifted (the system did not cancel the touch). `distance` is how far it moved from where it began.
    func talkTouchEnded(distance: CGFloat) {
        fingerDown = false
        let held = Date().timeIntervalSince(touchedAt)
        hvLog("talk: touch ended after \(Int(held * 1000)) ms, moved \(Int(distance)) pt")
        if distance > TalkButton.cancelDistance { cancelRecording() }
        else if held < TalkButton.tapSeconds { lockRecording() }
        else { finishRecording() }
    }

    /// The touch ended without the app being told it was lifted: the system cancelled it (a banner, the
    /// control centre, a gesture that took it) or the button went away.
    func talkTouchLost(_ reason: String) {
        hvLog("talk: touch lost (\(reason))")
        fingerDown = false
        endHoldWithoutFinger(reason)
    }

    /// A hold has no finger on the button any more, whatever the reason: the recording is cancelled, not sent,
    /// and the person is told in a line. A locked-on recording is not a hold and is not touched. This is the
    /// one place every way out of a hold leads to (touch cancelled, app left the front, audio taken by a call,
    /// the watchdog that checks no recording runs without a finger).
    ///
    /// which recordings this ends is `RecordingGuard` in Core. A recording that began without a finger on the
    /// app's own button (the headset) is not ended by the screen changing or by the check for
    /// a stuck hold, only by the system taking the audio away (`event: .systemInterruption`), and then nothing is sent.
    func endHoldWithoutFinger(_ reason: String, event: RecordingEvent = .sceneChange) {
        var locked: Bool?     // nil: no recording is running or starting
        if case .recording(let l) = phase { locked = l } else if holdPending { locked = lockWanted }
        guard let locked else { return }
        let origin = recordingOrigin
        guard RecordingGuard.ends(origin: origin, locked: locked, event: event) else {
            hvLog("talk: \(reason): the recording (origin \(origin.rawValue)\(locked ? ", locked on" : "")) is not ended by that")
            return
        }
        hvLog("talk: recording ended without a finger: \(reason) (\(origin.rawValue), \(event.rawValue)); the recording is cancelled")
        showNotice("Recording stopped: \(reason). Nothing was sent.")
        if origin == .headset && headsetRunner.isActive { headsetRunner.send(.interrupted); return }
        let ending: TalkOverEnding = event == .noFinger ? .noFinger : (event == .systemInterruption ? .interrupted : .leftForeground)
        cancelRecording(cue: false, ending: ending, why: reason)
    }

    /// The recorder lost the microphone in the middle of a recording and could not go on.
    private func recordingLost(_ why: String) {
        guard case .recording = phase else { return }
        let origin = recordingOrigin
        hvLog("talk: the recording was lost (\(why)); nothing is sent")
        showNotice("\(why) Nothing was sent.")
        if origin == .headset && headsetRunner.isActive { headsetRunner.send(.interrupted); return }
        cancelRecording(cue: false, ending: .interrupted, why: "the recording was lost")
    }

    /// The finger went down on the talk button.
    func holdBegan() {
        guard phase == .idle, !holdPending, talkTarget != nil else { return }
        guard hearing == .ready else {
            recordingProblem = hearing == .loading ? "The speech model is still loading." : "The speech model is not loaded."
            flash(hearing == .loading ? "The speech model is still loading." : "The speech model is not loaded.")
            if case .failed = hearing { Task { await loadHearing() } }
            return
        }
        dismissNotice()
        holdPending = true
        endedBeforeStart = nil
        keepAlive.touch()
        pauseForTalking() // talking pauses the voice
        switch microphoneState() {
        case .granted: beginRecording()
        case .undetermined:
            Task {
                guard await AVAudioApplication.requestRecordPermission() else { denyMicrophone(); return }
                // the system's question took the moment: the line goes on, however the press ended meanwhile
                guard holdPending else { endTalkOver(.couldNotStart, why: "ended while the system asked for the microphone"); endedBeforeStart = nil; return }
                beginRecording()
            }
        default: denyMicrophone()
        }
    }

    private func denyMicrophone() {
        holdPending = false; endTalkOver(.couldNotStart, why: "no microphone access")
        recordingProblem = "Microphone access is off for Herdr Voice."
        flash("Microphone access is off for Herdr Voice (Settings, Privacy, Microphone).", seconds: 8)
    }

    /// Puts the audio session in its recording state and starts the microphone in the same step on the audio
    /// queue, so the touch is followed by one switch, not a chain of them.
    private func beginRecording() {
        keepAlive.engage()
        recorder.touchedAt = ProcessInfo.processInfo.systemUptime - Date().timeIntervalSince(touchedAt)
        let recorder = self.recorder
        keepAlive.setRecording(true, onQueue: { try recorder.start() }) { [weak self] error in
            guard let self else { return }
            if let error {
                self.holdPending = false; self.keepAlive.setRecording(false); self.endTalkOver(.couldNotStart, why: "the microphone could not be started")
                self.endedBeforeStart = nil
                self.recordingProblem = plain(error)
                self.flash(plain(error))
                // a plain sentence for the person (above); and, for the headset button, the third tone and the same sentence aloud
                let origin = self.recordingOrigin; self.lockWanted = false
                hvLog("talk: the microphone could not be started: \(Recorder.describe(error))")
                if origin == .headset && self.headsetRunner.isActive { self.headsetRunner.send(.failed(.couldNotStart(plain(error)))) }
                else { self.recordingOrigin = .finger }
                return
            }
            guard self.holdPending else {   // let go (or cancelled) before the recorder could start
                _ = self.recorder.stop(then: self.keepAlive.queue); self.keepAlive.setRecording(false)
                let ending = self.endedBeforeStart ?? .tooShort; self.endedBeforeStart = nil
                let answer = self.endTalkOver(ending, why: "\(ending.rawValue) before the recorder was up"); self.pump()
                if answer == .skip { self.showSkipped() }
                else if self.notice == nil { self.showNotice("Too short. Hold the button while you talk, or tap it to keep listening.") }
                return
            }
            self.phase = .recording(locked: self.lockWanted); self.liveWords = ""
            // Locked before the recorder was up (a tap, or a start with no finger): nothing is held any more. Leaving
            // `holdPending` set made the recording look like a hold to the guards, and a scene change then cancelled it
            // ("something else took the screen" from the Dynamic Island).
            if self.lockWanted { self.holdPending = false }
            self.lockWanted = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            hvLog("talk: recording started (\(self.phase == .recording(locked: true) ? "locked" : "hold"))")
            self.liveTask = Task { await self.showWordsWhileTalking() }
            if case .recording(locked: false) = self.phase { self.startWatchdog() }
        }
    }

    /// A recording in hold mode cannot go on without a finger on the button: this checks, twice a second.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                guard case .recording(locked: false) = self.phase else { return }
                if !self.fingerDown { self.endHoldWithoutFinger("no finger was on the button", event: .noFinger); return }
            }
        }
    }

    private func showWordsWhileTalking() async {
        while !Task.isCancelled, case .recording = phase {
            let seconds = Double(recorder.soFar.count) / Recorder.rate
            try? await Task.sleep(nanoseconds: UInt64(max(0.7, seconds / 5) * 1e9))
            guard !Task.isCancelled, case .recording = phase else { return }
            let clip = recorder.soFar
            guard clip.count > 8000 else { continue }
            if let words = try? await LocalSpeech.shared.transcribe(clip), !Task.isCancelled, case .recording = phase { liveWords = words }
        }
    }

    /// A short touch: keep recording until Send or Cancel.
    func lockRecording() {
        guard case .recording = phase else { if holdPending { lockWanted = true }; return } // tapped before the recorder was up
        holdPending = false
        phase = .recording(locked: true)
        hvLog("talk: locked on")
    }

    /// How a finished recording goes on.
    enum FinishMode {
        /// Sent as soon as its text is ready.
        case send
        /// The call way: the text is made while the message waits its two seconds; the flow says when it is sent or thrown away.
        case hold
        /// A long silence ended it and the setting says not to send: what was heard is kept in the thread.
        case keep
    }

    /// A message waiting its two seconds after a call: the thread it is for, and what became of it once its text was made.
    private struct HeldVoice { var thread: String; var outcome: VoiceMessageOutcome?; var discarded = false; var heardFailed = false }
    private var heldVoice: HeldVoice?

    /// Release after a hold, or Send while locked.
    func finishRecording(viaFlow: Bool = false, mode: FinishMode = .send) {
        if !viaFlow, recordingOrigin == .headset, headsetRunner.isActive {   // the screen's own Send during a headset message: the flow does it (the call way ends its call first)
            if headsetRunner.flow.isRecording { headsetRunner.send(.sendPressed) }
            return
        }
        if holdPending, phase == .idle { endedBeforeStart = .tooShort }   // let go before the recorder was up: too short to count
        holdPending = false
        guard case .recording = phase, let id = talkTarget else { return }
        let origin = recordingOrigin; recordingOrigin = .finger
        let byHeadset = origin == .headset
        stopSilenceWatch()
        let clip = recorder.stop(then: keepAlive.queue)
        let live = liveTask; liveTask = nil; live?.cancel()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if byHeadset { cueVoice.stop() }   // the name said over the call may still be going on
        if mode == .hold { heldVoice = HeldVoice(thread: id) }
        guard clip.count > Int(0.4 * Recorder.rate) else {
            phase = .idle; liveWords = ""
            finished(.tooShort, thread: id, byHeadset: byHeadset, mode: mode)
            return
        }
        phase = .hearing
        Task {
            await live?.value // never two transcriptions at once
            let said = try? await LocalSpeech.shared.transcribeMessage(clip)
            phase = .idle; liveWords = ""
            guard let said, !said.isEmpty else {
                // nil: the model failed on it, which is not the same as hearing nothing (for a line it paused)
                finished(.nothingHeard, thread: id, byHeadset: byHeadset, mode: mode, heardFailed: said == nil)
                return
            }
            // The rules of "Saying yes" judge what was heard, and so does the phrase that stops the agent.
            let outcome = VoiceMessageOutcome(heard: said, samples: clip, guardOn: phantomGuard, phrase: yesPhrase,
                                              stopPhrase: stopPhraseInUse)
            finished(outcome, thread: id, byHeadset: byHeadset, mode: mode)
        }
    }

    /// A finished voice message has its outcome. While it is held (the two seconds after a call) it waits for the flow; else it is acted on now.
    private func finished(_ outcome: VoiceMessageOutcome, thread id: String, byHeadset: Bool, mode: FinishMode, heardFailed: Bool = false) {
        hvLog("voice: the message is \(outcome.logName)\(heardFailed ? " (the speech model failed)" : "")\(mode == .hold ? "; it waits for the two seconds" : (mode == .keep ? "; it is kept, not sent" : ""))")
        if mode == .hold {
            if heldVoice?.discarded == true {
                heldVoice = nil
                hvLog("headset: the message was cancelled before its text was made; the text is thrown away")
                endTalkOver(.cancelled, why: "a press in the two seconds"); pump()
            } else {
                heldVoice?.outcome = outcome
                heldVoice?.heardFailed = heardFailed
            }
            headsetRunner.send(.textReady)
            return
        }
        Task { await act(outcome, thread: id, byHeadset: byHeadset, mode: mode, heardFailed: heardFailed) }
    }

    /// What becomes of a finished voice message: dropped with its notice, sent, kept as not sent, or the agent stopped. A line the
    /// recording paused resumes, is skipped (`endTalkOver`) or is dropped by the send (`takeInterruption`).
    private func act(_ outcome: VoiceMessageOutcome, thread id: String, byHeadset: Bool, mode: FinishMode, heardFailed: Bool = false) async {
        switch outcome {
        case .tooShort:
            if endTalkOver(.tooShort) == .skip {
                pump(); showSkipped()
                if byHeadset { headsetCue(.tooShort, words: false) }
                break
            }
            pump()
            showNotice("Too short. Hold the button while you talk, or tap it to keep listening.")
            if byHeadset { headsetCue(.tooShort) }
        case .nothingHeard:
            if endTalkOver(heardFailed ? .transcriptionFailed : .nothingHeard) == .skip {
                pump(); showSkipped()
                if byHeadset { headsetCue(.nothingHeard, words: false) }
                break
            }
            pump(); showNotice("I didn't catch anything.")
            if byHeadset { headsetCue(.nothingHeard) }
        case .dropped(let heard, let reason):
            // Like a hold that was too short: the paused voice carries on.
            endTalkOver(.phantom); pump()
            showNotice(VoiceGuard.droppedNotice(heard: heard, reason: reason, phrase: yesPhrase))
            if byHeadset { headsetCue(.phantom) }
        case .stopAgent:
            endTalkOver(.stopPhrase); pump()
            if mode == .keep {
                // said after a long silence with the setting "not sent": nothing is stopped and nothing is kept
                hvLog("stop phrase: heard at the end of a long silence; nothing is stopped, nothing is kept")
                showNotice("The phrase that stops the agent was heard after a long silence. Nothing was stopped or sent.")
                if byHeadset { headsetCue(.cancelled) }
            } else {
                await stopByPhrase(id, byHeadset: byHeadset)
            }
        case .send(let words):
            if mode == .keep {
                endTalkOver(.keptNotSent); pump()
                holdUnsent(words, in: id)
                if byHeadset { headsetCue(.keptNotSent) }
            } else if let queued = queueSend(words, spoken: true, in: id) {
                // queued: `takeInterruption` has dropped the paused line, with its note (what `send` does, here so that a message
                // that could not even be queued is told apart below)
                await queued.task.value
                let result = outbox.first { $0.id == queued.id }?.state
                if byHeadset {
                    switch result { case .failed?, .notSent?: headsetCue(.deliveryFailed); default: headsetCue(.sent) }
                }
            } else {
                // the machine is not there: nothing was sent, and the paused line goes on
                endTalkOver(.sendFailed, why: "the machine is not connected"); pump()
                if byHeadset { headsetCue(.deliveryFailed) }
            }
        }
    }

    /// The phrase that stops the agent was the whole message: the thread's turn is stopped and no text is sent. A waiting
    /// permission card is answered Deny first, as any spoken message does. `hear --stop` is always asked, whatever the app
    /// thinks the agent is doing, and what it answered is said (not while muted) and shown; the headset's recordings also get
    /// a tone.
    private func stopByPhrase(_ id: String, byHeadset: Bool) async {
        var denied = false
        if let (mid, t) = thread(id), t.permission != nil, let vm = runtimes[mid]?.vm, !answeringCard.contains(id) {
            hvLog("stop phrase: a permission card waits, so Deny is answered first")
            answeringCard.insert(id); syncActivity()
            do {
                let r = try await vm.answerPermission(t.terminal, allow: false)
                hvLog("stop phrase: Deny: \(r.status)")
                denied = r.status == "answered"
            } catch { hvLog("stop phrase: Deny could not be answered: \(plain(error))") }
            answeringCard.remove(id); syncActivity()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        hvLog("stop phrase: the whole message was the phrase; hear --stop is asked")
        let (outcome, why) = await stopAgent(id)
        showNotice((denied ? "Deny was answered. " : "") + StopReport.notice(outcome, why: why))
        if byHeadset { headsetCue(outcome) }
        else if !muted, let words = HeadsetCues.plan(outcome, muted: false).words { sayCue(words) }
    }

    /// Slide away, Cancel, the headset's double press, or leaving the thread: the recording is thrown away. `cue`: the third
    /// tone for a recording the headset button started (the callers that sound it themselves pass false). `ending`: why, for the
    /// line the recording paused (`endTalkOver`); `why` says more in the log.
    func cancelRecording(cue: Bool = true, viaFlow: Bool = false, ending: TalkOverEnding = .cancelled, why: String? = nil) {
        if !viaFlow, recordingOrigin == .headset, headsetRunner.isActive {   // the screen's own Cancel during a headset message
            headsetRunner.send(.failed(.cancelled))
            return
        }
        if holdPending, phase == .idle { endedBeforeStart = ending }   // the recorder's answer, when it comes, carries this ending
        holdPending = false; lockWanted = false
        liveTask?.cancel(); liveTask = nil
        watchdog?.cancel(); watchdog = nil
        stopSilenceWatch()
        let origin = recordingOrigin
        if case .recording = phase {
            _ = recorder.stop(then: keepAlive.queue); phase = .idle; liveWords = ""
            if endTalkOver(ending, why: why) == .skip { showSkipped() }
            pump()
            recordingOrigin = .finger
            if cue && origin == .headset { headsetCue(.cancelled) }
        } else if origin != .finger && phase == .idle {
            recordingOrigin = .finger   // a start that never became a recording
        }
    }

    // MARK: the headset button

    /// Whether the headset button is wanted now: the setting is on and there is a speaking thread.
    var headsetWanted: Bool { headsetButton && rules.speakingThread != nil }

    /// Makes the app's hold on the button match what is wanted: the waiting session stops mixing with other apps, the remote
    /// commands are registered and the now-playing information names the speaking thread; or all of that is undone.
    func syncHeadset() {
        #if DEBUG
        EventLogFile.shared.hide(machines.map(\.name) + rows.map(\.name) + [deviceName])
        #endif
        let wanted = headsetWanted
        if keepAlive.audio.button != wanted { keepAlive.setHeadsetButton(wanted) }
        if wanted && keepAlive.engaged {
            let name = rules.speakingThread.flatMap { thread($0)?.thread.name } ?? "Herdr Voice"
            if headset.registered { headset.rename(name) } else {
                // the headset path is being made ready: the name at a press must not wait for the voice to load
                warmVoice("the headset button is taken")
                headset.take(title: name)
            }
        } else {
            headset.release()
        }
    }

    /// The button is taken back: a line is about to be read aloud, the app came to the front, or an interruption ended.
    func reclaimButton(_ why: String) {
        guard headsetWanted, keepAlive.engaged else { return }
        keepAlive.reassert()
        headset.take(title: rules.speakingThread.flatMap { thread($0)?.thread.name } ?? "Herdr Voice")
        hvLog("headset: the button is taken back (\(why))")
    }

    // MARK: a press

    /// A command from the headset reaches the app (one press, a double press, a triple press that moves, through the phone's remote commands, or a debug step that
    /// calls this same function). Every command is logged with what was done with it. The remote command's own handler has
    /// returned by now (`HeadsetButton` answers it at once and hands the work to the main actor).
    func headsetCommand(_ kind: HeadsetCommand) {
        let activity: HeadsetActivity
        var inCall = true
        if headsetRunner.flow.isHolding {
            activity = .holding   // the two seconds after a call: any command cancels
        } else if headsetRunner.isActive && !headsetRunner.flow.isRecording {
            activity = .busy   // the name, the tone, the call: not to be disturbed
        } else {
            switch phase {
            case .recording(let locked):
                // any recording that goes on with no finger on the screen is ended by a press, whichever button began it
                if recordingOrigin == .headset { activity = .recording }
                else if locked { activity = .recording; inCall = false }
                else { activity = .busy }   // held with a finger on the talk button
            case .hearing: activity = .busy
            case .idle: activity = holdPending || sending ? .busy : (speaker.busy ? .reading : .idle)
            }
        }
        let d = headsetRules.handle(kind, at: ProcessInfo.processInfo.systemUptime, enabled: headsetButton,
                                    hasSpeakingThread: rules.speakingThread != nil, activity: activity, inCall: inCall, onePressStarts: onePressStarts)
        let origin = activity == .recording ? " (started by \(recordingOrigin.rawValue))" : ""
        hvLog("headset: command \(kind.rawValue) while \(activity.rawValue)\(origin): \(d.action.rawValue) (\(d.reason))")
        keepAlive.touch()
        switch d.action {
        case .start: headsetStart()
        case .send:
            if recordingOrigin == .headset && headsetRunner.isActive { headsetRunner.send(.sendPressed) }
            else { finishRecording(); syncActivity() }   // a recording another button began: the same send
        case .cancel:
            if activity == .holding { headsetRunner.send(.anyPress) }
            else { cancelRecording(cue: false); headsetCue(.cancelled); syncActivity() }
        case .moveNext: headsetMove(.next)
        case .silence: headsetSilence()
        case .nothing: break
        }
    }

    /// A triple press (previous track) while a line is read: the same stop as a tap on the line being read. The line stops and what
    /// waits to be read in the speaking thread is dropped; the speaking thread stays. Lines that arrive later are read as usual.
    /// What was not heard is kept for the next message to that thread (`silenced`, `takeInterruption`); nothing is sent now.
    private func headsetSilence() {
        var threads = Set<String>()
        if let id = rules.speakingThread { threads.insert(id) }
        var cut: (thread: String, line: PlayingLine)?
        if let item = playing {
            hvLog("silenced the reading: thread=\(terminalName(item.thread)) seq=\(item.seq) (headset previous track)")
            threads.insert(item.thread)
            if let p = speaker.progress {
                cut = (item.thread, PlayingLine(text: p.text, heardText: p.heardText, firstReading: !(meta[key(item.thread, item.seq)]?.replay ?? false)))
            }
        }
        for id in threads {
            let queued = speech.pending.filter { $0.thread == id }.count
            let line = cut?.thread == id ? cut?.line : nil
            if let added = silenced.silence(thread: id, playing: line, queuedLines: queued) {
                hvLog("silenced: notes kept for the next message to a thread: cut line \(added.heardTail == nil ? "no" : "yes"), \(added.unheardLines) not heard")
            }
            speech.stop(thread: id)
        }
        stopSpeaking()
    }

    /// A double press (next track) that starts a message to the speaking thread. What can be refused is refused here, before anything is said. Then the
    /// flow: the call at once, then the tone, sound kept and the name over the call.
    private func headsetStart() {
        guard let id = talkTarget else { return }
        guard hearing == .ready else {
            headsetCue(.couldNotStart(hearing == .loading ? "The speech model is still loading." : "The speech model is not loaded."))
            return
        }
        guard microphoneState() == .granted else {
            headsetCue(.couldNotStart("Microphone access is not given. Open the app once."))
            return
        }
        recordingOrigin = .headset; firstAudioKept = false; recordingProblem = nil; silenceEndedWithNothing = false
        cueVoice.stop()
        keepAlive.endAnyCue("a press starts a message")
        touchedAt = Date()
        pressUptime = ProcessInfo.processInfo.systemUptime
        keepAlive.engage()
        let name = HeadsetCues.nameWords(thread(id)?.thread.name ?? "")
        hvLog("headset: the flow starts, name \(headsetName ? "on" : "off")")
        headsetRunner.send(.press(name: name, speakName: headsetName))
    }

    /// Milliseconds since the press that started the flow, for the log.
    private func sincePress() -> String { pressUptime.map { "\(Int((ProcessInfo.processInfo.systemUptime - $0) * 1000)) ms" } ?? "?" }

    /// Carries out one step of the flow (`HeadsetFlow` in Core gives the order; the call framework's own two steps are the runner's).
    private func flowPerform(_ step: HeadsetStep) {
        switch step {
        case .sayName(let name):
            pauseForTalking()   // a line being read stops: the name is said over the call
            cueVoice.say(name) { hvLog("headset: the name was said") }
        case .releaseOwnAudio:
            pauseForTalking()   // the call way: nothing is said first; a line being read stops here
            let t0 = ProcessInfo.processInfo.systemUptime
            keepAlive.suspendForCall { [weak self] in
                hvLog("headset: the app's own audio was let go in \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)) ms, \(self?.sincePress() ?? "?") after the press")
                self?.headsetRunner.send(.audioReleased)
            }
        case .startCallEngine:
            hvLog("headset: the call's audio is active, \(sincePress()) after the press; route now \(AudioRouteText.describe(AVAudioSession.sharedInstance()))")
            let recorder = self.recorder
            keepAlive.queue.run({ try recorder.open() }) { [weak self] error in
                Task { @MainActor in
                    if let error { hvLog("headset: the engine did not start on the call's route: \(Recorder.describe(error))"); self?.headsetRunner.send(.engineFailed(plain(error))) }
                    else { self?.headsetRunner.send(.engineStarted) }
                }
            }
        case .playTone(let cue):
            hvLog("headset: tone \(cue.rawValue)")
            keepAlive.playTone(cue) { [weak self] in
                Task { @MainActor in
                    if cue == .started { hvLog("headset: the tone plays \(self?.sincePress() ?? "?") after the press") }
                    self?.headsetRunner.send(.toneStarted)
                }
            }
        case .keepSound:
            headsetKeepSound()
        case .arm(let t):
            flowTimers[t]?.cancel()
            flowTimers[t] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(t.seconds * 1e9))
                guard !Task.isCancelled, let self else { return }
                self.flowTimers[t] = nil
                self.headsetRunner.send(.timer(t))
            }
        case .cancel(let t):
            flowTimers[t]?.cancel(); flowTimers[t] = nil
        case .sendClip:
            hvLog("headset: the message is sent")
            finishRecording(viaFlow: true, mode: .send)
        case .stopClip:
            hvLog("headset: the clip is stopped; its text is made while the message waits \(Int(HeadsetFlow.undoSeconds)) seconds, and any press cancels it")
            finishRecording(viaFlow: true, mode: .hold)
        case .deliverHeld:
            guard let h = heldVoice, !h.discarded, let outcome = h.outcome else { hvLog("headset: nothing to deliver"); return }
            heldVoice = nil
            hvLog("headset: the two seconds are over and nobody cancelled; the message goes on")
            Task { await act(outcome, thread: h.thread, byHeadset: true, mode: .hold, heardFailed: h.heardFailed) }
        case .discardHeld:
            hvLog("headset: a press in the two seconds cancels the message")
            if heldVoice?.outcome != nil { heldVoice = nil; endTalkOver(.cancelled, why: "a press in the two seconds"); pump() } else { heldVoice?.discarded = true }
        case .keepClip:
            hvLog("headset: the recording ended by itself; what was heard is kept, not sent")
            finishRecording(viaFlow: true, mode: .keep)
        case .dropClip:
            hvLog("headset: nothing is sent")
            // a long silence with nothing said is a press with nothing said: the paused line is skipped; any other drop (a cancel,
            // a failure, the call ending) lets it go on. The cue that follows names which.
            let empty = silenceEndedWithNothing; silenceEndedWithNothing = false
            cancelRecording(cue: false, viaFlow: true, ending: empty ? .nothingHeard : .cancelled,
                            why: empty ? "a long silence with nothing said" : "the headset flow dropped the recording")
            let r = recorder; keepAlive.runOnAudioQueue { r.close("the call way ended") }
        case .cue(let outcome):
            if phase == .idle && !holdPending { recordingOrigin = .finger; endTalkOver(Self.talkOverEnding(outcome), why: "headset: \(Self.outcomeName(outcome))"); pump() }
            // a skipped line gets the tone alone: no "Nothing heard."
            headsetCue(outcome, words: !(skippedLine && (outcome == .nothingHeard || outcome == .tooShort)))
            skippedLine = false
        case .restoreWaiting:
            keepAlive.resumeAfterCall()
            reclaimButton("the call is over")
        case .requestCall, .endCall:
            break   // the runner hands these to the call framework
        }
    }

    /// The tone is over: sound is kept from here, through the same recording path as the talk button (locked on from the start).
    private func headsetKeepSound() {
        hvLog("headset: sound is kept from here, \(sincePress()) after the press")
        touchedAt = Date()
        holdBegan(); lockRecording()
        guard holdPending || phase != .idle else {   // refused before the recorder was asked
            headsetRunner.send(.failed(.couldNotStart(recordingProblem ?? "The microphone could not be started.")))
            return
        }
        hvLog("headset: recording asked for")
        startSilenceWatch()
        Task {
            // no sound within two seconds means the microphone gave nothing: the message is dropped, with the third tone
            let end = Date().addingTimeInterval(2.0)
            while Date() < end {
                if case .recording = phase, firstAudioKept { return }
                if recordingOrigin != .headset || !headsetRunner.flow.isRecording { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard recordingOrigin == .headset, headsetRunner.flow.isRecording else { return }
            hvLog("headset: no sound arrived in two seconds; the recording is dropped")
            showNotice("Recording stopped: no sound arrived. Nothing was sent.")
            headsetRunner.send(.failed(.couldNotStart("The microphone gave no sound.")))
        }
    }

    // MARK: the long silence and the cap (a recording the headset button started)

    private var silenceWatch = SilenceWatch()
    private var meterTask: Task<Void, Never>?
    #if DEBUG
    /// Debug steps: the silence and the cap in seconds, instead of the setting and five minutes.
    var debugSilenceSeconds: Double?
    var debugCapSeconds: Double?
    #endif

    /// Watches a recording the headset button started and ends it by itself after a long silence or at the cap. Silence is measured in
    /// words: every two and a half seconds the last five seconds of the sound are transcribed with the speech model, one
    /// check at a time, within a bound; a check has words when what comes out, cleaned as a finished message is, is not empty and not a
    /// phantom phrase; a stretch that is near silent is not transcribed. A check that fails or is slow counts as no words. Each check
    /// is one log line, numbers only.
    ///
    /// Why a check cannot hold up the finished message: the loop is its own task and `finishRecording` cancels it and never waits for
    /// it; the speech actor starts no check while a finished message waits for the model (`LocalSpeech.checkWords`); a check that has
    /// already begun is the one thing the message waits for, at most one stretch of five seconds; and a result that arrives after the
    /// recording ended is thrown away.
    private func startSilenceWatch() {
        meterTask?.cancel()
        silenceWatch = SilenceWatch()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.recordingOrigin == .headset, self.headsetRunner.flow.isRecording else { return }
                let (tail, total) = self.recorder.tail(SilenceWatch.windowSamples)
                let elapsed = Double(total) / Recorder.rate
                if self.silenceWatch.checkIsDue(elapsed: elapsed) {
                    self.silenceWatch.started(at: elapsed)
                    let t0 = ContinuousClock.now
                    let check = await Self.silenceCheck(tail)
                    // the recording ended (or was cancelled) while the check ran: nothing more is done, and nothing is logged as a result
                    guard !Task.isCancelled, self.recordingOrigin == .headset, self.headsetRunner.flow.isRecording else {
                        hvLog("headset: a silence check was still running when the recording ended; its result is thrown away")
                        return
                    }
                    self.silenceWatch.record(check, at: elapsed)
                    let d = ContinuousClock.now - t0
                    let ms = Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
                    var words = 0
                    if case .transcribed(let n) = check { words = n }
                    hvLog(String(format: "headset: silence check at %.1f s into the recording: %@, %d ms, %d words, %.1f s without words so far",
                                 elapsed, check.logName, ms, words, self.silenceWatch.silentFor(elapsed)))
                }
                let now = Double(self.recorder.tail(0).total) / Recorder.rate
                var due: RecordingTimeout?
                #if DEBUG
                if let c = self.debugCapSeconds, now >= c { due = .tooLong }
                else if let s = self.debugSilenceSeconds { if self.silenceWatch.silentFor(now) >= s { due = .silence } }
                else { due = SilenceRule.due(self.silenceWatch, elapsed: now, seconds: self.silenceSeconds) }
                #else
                due = SilenceRule.due(self.silenceWatch, elapsed: now, seconds: self.silenceSeconds)
                #endif
                if let due {
                    let spoke = self.silenceWatch.spoke
                    hvLog("headset: \(due == .tooLong ? "the recording reached its longest" : "a long silence") ends the recording after \(Int(now)) s (words heard: \(spoke ? "yes" : "no"), \(self.silenceWatch.checksWithWords) of \(self.silenceWatch.checks) checks had words); \(spoke ? (self.silenceSends ? "it is sent" : "it is kept, not sent") : "nothing was said, it is dropped")")
                    self.meterTask = nil
                    self.silenceEndedWithNothing = !spoke   // its drop, once the call is over, skips a line the recording paused
                    self.headsetRunner.send(.recordingTimeout(spoke: spoke, sends: self.silenceSends))
                    return
                }
            }
        }
    }

    /// One check of a stretch: not transcribed when it is near silent (no words); else the speech model within the bound; a failure
    /// or a slow answer is no words.
    private static func silenceCheck(_ stretch: [Float]) async -> SilenceCheck {
        if VoiceGuard.isNearSilent(stretch) { return .skippedSilent }
        guard let text = await runWithin(seconds: SilenceRule.checkBound, { try await LocalSpeech.shared.checkWords(stretch) }) else { return .failed }
        return SilenceCheck.from(text: text)
    }

    private func stopSilenceWatch() { meterTask?.cancel(); meterTask = nil }

    // MARK: moving between favourite threads

    /// Three quick presses (the headset's previous track) while nothing is recorded and no message waits: the next favourite thread whose
    /// session is still there becomes the speaking thread, by the rules of opening a thread; its name is said first (also when the voice
    /// is muted, and whether or not the name at a press is on); a reading in progress is stopped; an open thread's screen follows.
    private func headsetMove(_ direction: FavouriteRound.Direction) {
        let alive = Set(rows.map(\.id))
        guard let target = FavouriteRound.target(favourites: favourites, alive: alive, current: rules.speakingThread, direction: direction) else {
            hvLog("headset: three presses: no favourite thread whose session is there")
            headsetCue(.noFavourites)
            return
        }
        hvLog("headset: three presses move to the \(direction.rawValue) favourite thread (\(FavouriteRound.round(favourites: favourites, alive: alive).count) in the round)")
        cueVoice.stop()
        holdReading = true
        if playing?.thread == target || speaker.busy { stopSpeaking() }
        let screenOpen = openThread != nil
        if screenOpen { openThread = target }   // what is shown and where a message goes stay the same
        makeSpeaking(target, readNow: false)
        if screenOpen { Nav.shared.path = [target] }
        let name = HeadsetCues.nameWords(thread(target)?.thread.name ?? "")
        var released = false
        moveCount += 1
        let mine = moveCount
        func release() {
            guard !released else { return }
            released = true
            // a later move has taken over (three presses again while this name waited or was said): its own name lets the lines
            // be read, and reading them now would talk over it
            guard mine == moveCount else { return }
            holdReading = false
            speakPending()
        }
        let cue = cueBegins("the name of the thread")   // its own safety ends it too, should the name never finish
        if cue?.moved == true {
            // the session changed: the name waits for the output to leave the phone's speaker, as a tone does (on the main actor,
            // nothing is held up). The five seconds of the name count from when it begins to be said, not from the wait.
            Task { [weak self] in
                guard let self else { return }
                _ = await self.waitForCueRoute(cue)
                if let cue, !self.keepAlive.cueIsSounding(cue.id) {
                    // a press started a message, or the call took the session, while the name waited: it would be said into that
                    hvLog("cue: the name was not said: the cue was ended while it waited for the route")
                    release()
                    return
                }
                if let cue { self.armCueSafety(cue.id) }
                self.cueVoice.say(name) { [weak self] in release(); self?.cueEnds(cue, "the name was said") }
                try? await Task.sleep(nanoseconds: 5_000_000_000); release()   // a name that never finishes does not keep the lines from being read
            }
        } else {
            cueVoice.say(name) { [weak self] in release(); self?.cueEnds(cue, "the name was said") }
            Task { try? await Task.sleep(nanoseconds: 5_000_000_000); release() }   // a name that never finishes does not keep the lines from being read
        }
        syncActivity()
    }

    /// A tone, and after it the words that go with it (none while muted). Logged. A call way's restore is over first, so the tone is heard.
    /// Outside a call it is a cue (`cueBegins`): the silence may use the headset while it sounds, and the tone waits for the output to
    /// leave the phone's own speaker, at most `CueRoute.waitLimit`. The cue ends when the tone is over and any words after it are over.
    /// `words: false`: the tone alone (a skipped line: nothing is said).
    private func headsetCue(_ outcome: HeadsetOutcome, words: Bool = true) {
        Task {
            var waited = 0
            while headsetRunner.isActive && !headsetRunner.flow.isRecording && waited < 60 { try? await Task.sleep(nanoseconds: 50_000_000); waited += 1 }
            var plan = HeadsetCues.plan(outcome, muted: muted)
            if !words { plan.words = nil }
            hvLog("headset: tone \(plan.cue.rawValue) (\(Self.outcomeName(outcome)))\(plan.words == nil ? "" : ", then words")\(muted ? " [muted]" : "")\(words ? "" : " [a line was skipped: no words]")")
            let cue = cueBegins("tone \(plan.cue.rawValue)\(plan.words == nil ? "" : ", then words")")
            let routeWait = await waitForCueRoute(cue)
            if cue != nil, !keepAlive.audio.cueSounding {
                // a press started a message, or the call took the session, while the tone waited: it would only cut into what follows
                hvLog("tone: \(plan.cue.rawValue) not played: the cue was ended while it waited for the route")
                return
            }
            let toneOnly = plan.words == nil, tone = plan.cue
            keepAlive.playTone(tone, routeWait: routeWait) {
                guard toneOnly else { return }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64((Tones.duration(tone) + 0.1) * 1e9))
                    self.cueEnds(cue, "the tone is over")
                }
            }
            if let words = plan.words {
                try? await Task.sleep(nanoseconds: UInt64((Tones.duration(plan.cue) + 0.15) * 1e9))
                if headsetRunner.isActive { cueEnds(cue, "the person started the next message"); return }   // the person has already started the next message
                if let cue { armCueSafety(cue.id) }   // the words have their own five seconds
                cueVoice.say(words) { self.cueEnds(cue, "the words are over") }
            }
        }
    }

    // MARK: cues on the headset

    /// The safety of the cue sounding now: its end is made sure of even when nothing reports it (words that never finish, words
    /// stopped by a press or a move, a tone whose player never answered).
    private var cueSafety: Task<Void, Never>?

    /// A tone or a spoken cue begins (`KeepAlive.beginCue`; nil during a call). Its safety ends it `CueRoute.safetySeconds` later
    /// unless its end comes first (`armCueSafety` moves that on when words begin).
    private func cueBegins(_ what: String) -> (id: Int, moved: Bool)? {
        guard let cue = keepAlive.beginCue(what) else { return nil }
        armCueSafety(cue.id)
        return cue
    }

    /// Only the latest cue has a safety: a later cue takes the place of an earlier one, whose end then changes nothing.
    private func armCueSafety(_ id: Int) {
        cueSafety?.cancel()
        cueSafety = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(CueRoute.safetySeconds * 1e9))
            guard !Task.isCancelled else { return }
            self?.keepAlive.endCue(id, "safety: no end within \(Int(CueRoute.safetySeconds)) seconds")
        }
    }

    private func cueEnds(_ cue: (id: Int, moved: Bool)?, _ why: String) {
        guard let cue else { return }
        if keepAlive.cueIsSounding(cue.id) { cueSafety?.cancel(); cueSafety = nil }
        keepAlive.endCue(cue.id, why)
    }

    /// Before the tone (or the first spoken words) of a cue whose beginning changed the session: waits until the output is no longer the phone's own speaker or
    /// receiver, at most `CueRoute.waitLimit`, on the main actor (the audio queue is never held up by it: a reading or a recording
    /// that starts meanwhile is not kept waiting). Returns the milliseconds waited; nil when there was nothing to wait for.
    private func waitForCueRoute(_ cue: (id: Int, moved: Bool)?) async -> Int? {
        guard let cue, cue.moved else { return nil }
        let t0 = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - t0 < CueRoute.waitLimit, keepAlive.cueIsSounding(cue.id),
              !CueRoute.leftThePhone(outputs: AudioRouteText.outputKinds(AVAudioSession.sharedInstance())) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
    }

    /// Short spoken words that are not a line of a thread (what a stop said), as a cue.
    private func sayCue(_ words: String) {
        let cue = cueBegins("words")
        guard cue?.moved == true else {
            cueVoice.say(words) { [weak self] in self?.cueEnds(cue, "the words are over") }
            return
        }
        // the session changed: the words wait for the output to leave the phone's speaker, as a tone does
        Task { [weak self] in
            guard let self else { return }
            _ = await self.waitForCueRoute(cue)
            if let cue, !self.keepAlive.cueIsSounding(cue.id) {
                hvLog("cue: the words were not said: the cue was ended while they waited for the route")
                return
            }
            if let cue { self.armCueSafety(cue.id) }   // the words have their own five seconds
            self.cueVoice.say(words) { [weak self] in self?.cueEnds(cue, "the words are over") }
        }
    }

    private static func outcomeName(_ o: HeadsetOutcome) -> String {
        switch o {
        case .recordingStarted: return "recording started"
        case .sent: return "sent"
        case .cancelled: return "cancelled"
        case .interrupted: return "interrupted"
        case .tooShort: return "too short"
        case .nothingHeard: return "nothing heard"
        case .phantom: return "phantom message dropped"
        case .deliveryFailed: return "delivery failed"
        case .couldNotStart: return "could not start"
        case .callWayFailed: return "the call way did not work"
        case .noFavourites: return "no favourite thread"
        case .agentStopped: return "the agent was stopped"
        case .nothingToStop: return "nothing to stop"
        case .couldNotStop: return "could not stop the agent"
        case .keptNotSent: return "kept in the thread, not sent"
        }
    }

    /// How a headset recording that the flow ended with this outcome ended, for the line it paused.
    private static func talkOverEnding(_ o: HeadsetOutcome) -> TalkOverEnding {
        switch o {
        case .nothingHeard: return .nothingHeard
        case .tooShort: return .tooShort
        case .interrupted: return .interrupted
        case .couldNotStart, .callWayFailed: return .couldNotStart
        case .phantom: return .phantom
        case .deliveryFailed: return .sendFailed
        default: return .cancelled
        }
    }

    /// The short status for a skipped line, above the talk bar. Nothing is said.
    private func showSkipped() { showNotice("Skipped", seconds: 3) }

    // MARK: sending

    func sendTyped(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let id = openThread else { return }
        queueSend(words, spoken: false, in: id)
    }

    /// Sends words (and a photo) to a thread through the machine's `hear`. The message shows in the thread at once with a
    /// mark that says what became of it. A permission request that waits is answered Deny first by `hear`; nothing said
    /// or typed ever answers Allow. Returns once this message's turn in the thread's lane is over.
    @discardableResult
    func send(_ words: String, spoken: Bool, photo: Data? = nil, in id: String) async -> SentItem.State? {
        guard let queued = queueSend(words, spoken: spoken, photo: photo, in: id) else { return .failed("That machine is not connected.") }
        await queued.task.value
        return outbox.first { $0.id == queued.id }?.state
    }

    /// Puts a message in the outbox, marked as sending, and in its thread's lane. Messages to one thread go one at a
    /// time, in the order the person sent them: two calls of `hear` at once could both answer one waiting request, and
    /// their keys could land in the wrong place. Called without waiting, so the order is the order of the calls.
    @discardableResult
    func queueSend(_ words: String, spoken: Bool, photo: Data? = nil, in id: String) -> (id: UUID, task: Task<Void, Never>)? {
        guard let (mid, t) = thread(id) else { flash("That machine is not connected."); return nil }
        keepAlive.touch()
        let interruption = takeInterruption(for: id)
        // Sending moves the person on: what came before is heard. Marked here at once;
        // the machine's mark is written by `deliver`, once the message has gone.
        if let last = lines(id).last?.seq { notes[mid]?.markHeard(t.terminal, seq: last) }
        hvLog("send: lines up to seq \(lines(id).last?.seq ?? 0) count as heard")
        let item = SentItem(thread: id, machineId: mid, terminal: t.terminal, words: words.isEmpty ? "(photo)" : words, spoken: spoken,
                            interruption: interruption, photo: photo, seqBefore: lines(id).last?.seq ?? 0)
        outbox.append(item)
        if outbox.count > 300 { outbox.removeAll { $0.state == .delivered && $0.recordSeq != nil && $0.id != item.id }; }
        if lanes.busy(id) { hvLog("send: the message waits for the one before it in this thread") }
        let itemId = item.id
        return (itemId, lanes.add(id) { [weak self] in await self?.perform(itemId) })
    }

    private func updateItem(_ id: UUID, _ change: (inout SentItem) -> Void) {
        guard let i = outbox.firstIndex(where: { $0.id == id }) else { return }
        var item = outbox[i]; change(&item); if item != outbox[i] { outbox[i] = item }
        sending = outbox.contains { $0.state == .sending }
    }

    /// One attempt to deliver a message. Retry runs the same message again, once per tap.
    private func perform(_ itemId: UUID) async {
        guard let item = outbox.first(where: { $0.id == itemId }) else { return }
        updateItem(itemId) { $0.state = .sending }
        func fail(_ why: String) {
            hvLog("send: failed (\(why))")
            updateItem(itemId) { $0.state = .failed(why) }
        }
        guard let vm = runtimes[item.machineId]?.vm else { fail("That machine is not connected right now."); return }
        do {
            var image = item.image
            if let photo = item.photo {
                let name = "photo-\(Int(Date().timeIntervalSince1970)).jpg"
                image = try await vm.attachImage(item.terminal, name: name, data: photo)
                updateItem(itemId) { $0.image = image; $0.photo = nil }
            }
            let sent = try await vm.deliver(item.terminal, words: item.words, typed: !item.spoken,
                                            interruption: item.interruption, image: image)
            let r = sent.reply
            if r.sent {
                let state: SentItem.State = sent.delivery == .waiting ? .waiting : .delivered
                updateItem(itemId) { $0.state = state; $0.turn = sent.turn; $0.deniedFirst = r.deniedFirst }
                hvLog("send: \(r.deniedFirst ? "a waiting request was denied first; " : "")\(state == .waiting ? "delivered while the agent was busy (waits for the agent)" : "delivered")\(r.carriedInstruction ? ", with the standing instruction" : ""); status before \(sent.status ?? "none") turn \(sent.turn.map(String.init) ?? "none")")
            } else if r.entered {
                updateItem(itemId) { $0.state = .entered }
                hvLog("send: entered as a command")
            } else {
                let why = r.refusal ?? "The machine did not send it."
                updateItem(itemId) { $0.state = .notSent(why); $0.deniedFirst = r.deniedFirst }
                hvLog("send: not sent (\(r.status) \(r.deniedFirst ? "" : r.detail))")
            }
        } catch {
            // The call can fail after `hear` typed the message in (the phone locked, the network changed, it took too
            // long). `hear` records the person's line only once the message is sent, so the record tells.
            let why = Delivery.failure(error)
            hvLog("send: the call failed (\(why)); the record is read to see whether the message arrived all the same")
            if case .found = await checkArrived(itemId) {} else { fail(why) }
        }
        await refreshRecords(item.machineId, all: false)
        await refreshNote(item.machineId)
        await refreshThreads(item.machineId)
        reconcileOutbox(item.thread)
        let th = item.thread
        Task { await lookAtInputBox(th) }
    }

    /// A message a long silence ended: what was heard, in the thread as not sent, with a button that sends it. Nothing goes to the
    /// machine and nothing counts as heard until the person sends it. It lives on the phone only, like the other marks.
    func holdUnsent(_ words: String, in id: String) {
        guard let (mid, t) = thread(id) else { return }
        var item = SentItem(thread: id, machineId: mid, terminal: t.terminal, words: words, spoken: true,
                            interruption: nil, photo: nil, seqBefore: lines(id).last?.seq ?? 0)
        item.state = .held
        outbox.append(item)
        hvLog("send: a message that a long silence ended is kept in the thread, not sent")
    }

    /// The person taps Send on a kept message: it goes as a spoken message does, with the lines before it counted as heard.
    func sendHeld(_ itemId: UUID) {
        guard let i = outbox.firstIndex(where: { $0.id == itemId }), outbox[i].state == .held else { return }
        let item = outbox[i]
        if let last = lines(item.thread).last?.seq { notes[item.machineId]?.markHeard(item.terminal, seq: last) }
        outbox[i].seqBefore = lines(item.thread).last?.seq ?? 0
        updateItem(itemId) { $0.state = .sending }
        hvLog("send: the kept message is sent now, by the person")
        lanes.add(item.thread) { [weak self] in await self?.perform(itemId) }
    }

    /// The person throws a kept message away.
    func discardHeldMessage(_ itemId: UUID) {
        guard let i = outbox.firstIndex(where: { $0.id == itemId }), outbox[i].state == .held else { return }
        outbox.remove(at: i)
        hvLog("send: the kept message is thrown away by the person")
    }

    /// Try the same message again (after a failure, or after the machine refused it). A failed call may still have
    /// delivered it, so the record is read first: when the message is there, it is marked delivered and not sent again.
    func retrySend(_ itemId: UUID) {
        guard let item = outbox.first(where: { $0.id == itemId }) else { return }
        switch item.state { case .failed, .notSent: break; default: return }
        // marked at once, before anything waits, so a second tap finds it sending and does nothing
        updateItem(itemId) { $0.state = .sending }
        hvLog("send: retry of the same message")
        lanes.add(item.thread) { [weak self] in await self?.retry(itemId) }
    }

    private func retry(_ itemId: UUID) async {
        switch await checkArrived(itemId) {
        case .found:
            hvLog("send: the retry sends nothing, the message is in the record already")
            guard let item = outbox.first(where: { $0.id == itemId }) else { return }
            await refreshRecords(item.machineId, all: false)
            await refreshNote(item.machineId)
            await refreshThreads(item.machineId)
            reconcileOutbox(item.thread)
        case .unknown(let why):
            hvLog("send: the retry sends nothing, the record could not be read (\(why))")
            updateItem(itemId) { $0.state = .failed("It could not be checked whether the message arrived, so it was not sent again. \(why)") }
        case .missing:
            await perform(itemId)
        }
    }

    enum Arrival { case found, missing, unknown(String) }

    /// Whether the record already holds the line `hear` writes once this message is sent: a line of this device after the
    /// send began, matched the way the outbox is matched (`OutboxMatch`), that no other message has. The other messages
    /// of the thread take their lines first. When it is there the item is marked delivered and takes that line.
    private func checkArrived(_ itemId: UUID) async -> Arrival {
        guard let item = outbox.first(where: { $0.id == itemId }) else { return .missing }
        guard let vm = runtimes[item.machineId]?.vm else { return .unknown("That machine is not connected right now.") }
        let fresh: [RecordLine]
        do { fresh = try await vm.readRecord(item.terminal, after: item.seqBefore) }
        catch { return .unknown(Delivery.failure(error)) }
        let others = outbox.indices.filter { outbox[$0].thread == item.thread && outbox[$0].id != itemId }
        guard let seq = OutboxMatch.arrived(matchItem(item, eligible: true),
                                            others: others.map { matchItem(outbox[$0], eligible: Self.hasLine(outbox[$0].state)) },
                                            lines: fresh, device: deviceId),
              let line = fresh.first(where: { $0.seq == seq }) else { return .missing }
        updateItem(itemId) { $0.state = .delivered; $0.recordSeq = line.seq; $0.words = line.words; $0.photo = nil }
        hvLog("send: the message is in the record (line \(line.seq)), so it was delivered")
        await vm.markDelivered(item.terminal)
        return .found
    }

    /// A delivered message gets its line in the record; the mark then belongs to that line. The machine records spoken
    /// words tidied and line breaks as spaces, so the words are compared that way (`OutboxMatch`), a spoken message takes
    /// its device's next line when no line has its words, and from then on the item holds the words as recorded.
    func reconcileOutbox(_ thread: String) {
        let ls = lines(thread)
        let indices = outbox.indices.filter { outbox[$0].thread == thread }
        let seqs = OutboxMatch.assign(indices.map { matchItem(outbox[$0], eligible: Self.hasLine(outbox[$0].state)) },
                                      lines: ls, device: deviceId)
        for (i, seq) in zip(indices, seqs) {
            guard let seq, let l = ls.first(where: { $0.seq == seq }) else { continue }
            outbox[i].recordSeq = l.seq; outbox[i].words = l.words
        }
    }

    /// The states in which a message has gone and so has a line in the record.
    private static func hasLine(_ s: SentItem.State) -> Bool {
        switch s { case .delivered, .waiting, .unsent, .entered: return true; default: return false }
    }

    private func matchItem(_ item: SentItem, eligible: Bool) -> OutboxMatch.Item {
        OutboxMatch.Item(words: item.words, spoken: item.spoken, seqBefore: item.seqBefore, seq: item.recordSeq, eligible: eligible)
    }

    /// What is shown below a thread's record: messages that are being sent, failed, or not (yet) in the record.
    func pendingItems(_ thread: String) -> [SentItem] { outbox.filter { $0.thread == thread && $0.recordSeq == nil } }
    func item(forSeq seq: Int, in thread: String) -> SentItem? { outbox.first { $0.thread == thread && $0.recordSeq == seq } }

    /// The waiting mark clears when the agent's next turn starts. herdr-core counts finished turns, so the counter moving
    /// past the one the message went in with means the turn it waited for is over and the agent has moved on.
    private func clearWaitingMarks(_ threads: [AgentThread]) {
        for t in threads {
            guard let turn = t.turn else { continue }
            for i in outbox.indices where outbox[i].thread == t.id && outbox[i].state == .waiting {
                if let sent = outbox[i].turn, turn > sent {
                    outbox[i].state = .delivered
                    hvLog("send: the waiting mark clears (turn \(sent) is over, the agent is at turn \(turn))")
                }
            }
        }
    }

    /// A photo or screenshot: handed to herdr-core, which puts it beside the terminal; the message names it.
    func sendPhoto(_ jpeg: Data, caption: String = "") {
        guard let id = openThread else { return }
        queueSend(caption.trimmingCharacters(in: .whitespacesAndNewlines), spoken: false, photo: jpeg, in: id)
    }

    // MARK: drafts

    /// The thread's unsent text ("" when there is none).
    func draft(_ id: String) -> String { drafts.text(for: id) ?? "" }

    /// The thread's field now holds this text (empty: the field was emptied, and the draft goes). Stored at once. The log has its
    /// length only, and only when a draft begins or goes, not at every keystroke.
    func setDraft(_ text: String, for id: String) {
        let had = drafts.text(for: id) != nil
        guard drafts.set(text, for: id, now: Date()) else { return }
        Store.drafts = drafts
        if text.isEmpty { hvLog("draft: removed (the field was emptied)") }
        else if !had { hvLog("draft: begun (\(text.count) chars)") }
    }

    /// The thread's draft goes: its text was sent, or its session was ended.
    func clearDraft(_ id: String, _ why: String) {
        guard drafts.clear(id) else { return }
        Store.drafts = drafts
        hvLog("draft: removed (\(why))")
    }

    // MARK: pasting an image (C1)

    func refreshPasteboard() { pasteboardHasImage = UIPasteboard.general.hasImages }

    /// An image pasted into the chat is sent as a photo is (scaled, as JPEG), with what was typed as its words.
    func sendPasted(_ image: UIImage, caption: String = "") {
        guard let data = image.pngData(), let jpeg = ThreadView.jpeg(from: data) else { flash("That image could not be read."); return }
        hvLog("paste: an image of \(Int(image.size.width))x\(Int(image.size.height)) is sent as a photo")
        sendPhoto(jpeg, caption: caption)
    }

    // MARK: stopping the agent's turn

    /// Stops the agent's current turn (`hear --stop`) and shows what came of it. This is not the button that silences the voice.
    func stopTurn(_ id: String) {
        Task {
            let (outcome, why) = await stopAgent(id)
            flash(StopReport.notice(outcome, why: why), seconds: outcome == .couldNotStop ? 6 : 4)
        }
    }

    /// Stops running now, per thread. A stop asked for meanwhile waits for the one on its way and gets its outcome.
    private var stopTasks: [String: Task<(HeadsetOutcome, String?), Never>] = [:]

    /// Asks the machine to stop the agent's turn (`hear --stop`), whatever the app thinks the agent is doing, and returns
    /// what `hear` answered (`StopReport`) with the reason when it could not stop it. A stop asked for while one is on its
    /// way for the same thread is not sent again: it waits for that one and returns the same outcome.
    func stopAgent(_ id: String) async -> (outcome: HeadsetOutcome, why: String?) {
        if let running = stopTasks[id] {
            hvLog("stop: a stop is already on its way for this thread; this one waits for what it comes to")
            return await running.value
        }
        guard let (mid, t) = thread(id) else {
            hvLog("stop: the thread is not in the list; nothing to ask")
            return (.couldNotStop, "That session is not in the list any more.")
        }
        guard let vm = runtimes[mid]?.vm else {
            hvLog("stop: \(machineName(mid)) is not connected")
            return (.couldNotStop, "\(machineName(mid)) is not connected right now.")
        }
        let marked = stopping.insert(id).inserted
        hvLog("stop: hear --stop for \(t.terminal)")
        let task = Task { () -> (HeadsetOutcome, String?) in
            do {
                let r = try await vm.stop(t.terminal)
                let outcome = StopReport.outcome(r)
                hvLog("stop: \(r.status) \(r.detail)")
                return (outcome, outcome == .couldNotStop ? (r.refusal ?? "The machine answered \(r.status).") : nil)
            } catch {
                hvLog("stop: hear --stop failed: \(Delivery.failure(error))")
                return (.couldNotStop, Delivery.failure(error))
            }
        }
        stopTasks[id] = task
        let result = await task.value
        stopTasks[id] = nil
        if marked { stopping.remove(id) }
        Task {
            await refreshThreads(mid)
            // Claude Code hands a waiting message back to its input box when the turn is stopped
            await lookAtInputBox(id)
        }
        return result
    }

    /// Plays a sample of a Chinese voice, or of the iPhone's own English voice (Voices).
    func playSample(_ v: VoiceOption) { speaker.playSample(v) }
    func playEnglishSample() { speaker.playEnglishSample() }

    /// Whether Send now is offered for a thread: only where the program's description has a key for it.
    func canSendNow(_ thread: String) -> Bool { ProgramDescriptions.canSendNow(app: self.thread(thread)?.thread.app) }

    /// Send now: a message waits for a busy agent. The program's own key for exactly that is pressed (never the stop
    /// key, which hands a waiting message back to the input box unsent). The message is already typed, so it is not
    /// sent a second time.
    func sendNow(_ itemId: UUID) {
        guard let item = outbox.first(where: { $0.id == itemId }), item.state == .waiting,
              let (mid, t) = thread(item.thread), let vm = runtimes[mid]?.vm, !stopping.contains(item.thread) else { return }
        hvLog("send now: hear --now for \(t.terminal), the program's own key; the message is not sent again")
        stopping.insert(item.thread)
        Task {
            do {
                let r = try await vm.sendNow(t.terminal)
                hvLog("send now: \(r.status) \(r.detail)")
                if let why = r.refusal { flash("Not sent now. \(why)", seconds: 6) }
            } catch { flash("Could not send it now: \(Delivery.failure(error))", seconds: 6) }
            stopping.remove(item.thread)
            await refreshThreads(mid)
            await lookAtInputBox(item.thread)
        }
    }

    // MARK: the app's own text left in the input box

    /// Looks at the session's input box. A message of the app sitting there gets its bubble marked "typed but not
    /// sent" with a Submit button; when the box no longer holds one, that mark goes. Text that is not the app's is
    /// never touched. A message is only taken as stranded when two looks, some time apart, both find it.
    func lookAtInputBox(_ id: String, settle: Bool = true) async {
        guard let (mid, t) = thread(id), let vm = runtimes[mid]?.vm else { return }
        if settle { try? await Task.sleep(nanoseconds: 900_000_000) }
        guard var box = try? await vm.inputBox(t.terminal) else { return }
        if settle, box.ownText != nil {
            try? await Task.sleep(nanoseconds: 900_000_000)
            box = (try? await vm.inputBox(t.terminal)) ?? box
        }
        guard let own = box.ownText else {
            var cleared = 0
            for i in outbox.indices where outbox[i].thread == id && outbox[i].state == .unsent { outbox[i].state = .delivered; cleared += 1 }
            hvLog("input box of \(t.terminal): holds no message of the app\(cleared > 0 ? "; \(cleared) bubble(s) no longer say typed but not sent" : "")")
            return
        }
        let n = InputBox.messageCount(in: own)
        var marked = 0
        for i in outbox.indices where outbox[i].thread == id {
            switch outbox[i].state { case .delivered, .waiting, .unsent: break; default: continue }
            if own.contains(outbox[i].words) { outbox[i].state = .unsent; marked += 1 }
        }
        if marked == 0, let l = lines(id).last(where: { !$0.isAgent && $0.device == deviceId }) {
            // a message of this device from before (the record has it, this run of the app does not)
            var item = SentItem(thread: id, machineId: mid, terminal: t.terminal, words: l.words, spoken: true, seqBefore: l.seq - 1)
            item.state = .unsent; item.recordSeq = l.seq
            outbox.append(item); marked = 1
        }
        hvLog("input box of \(t.terminal): holds \(n) message(s) of the app, typed but not sent; \(marked) bubble(s) say so")
    }

    /// Submit: presses Enter once in the input box, and looks again. Only a message of the app is ever submitted.
    func submitUnsent(_ itemId: UUID) {
        guard let item = outbox.first(where: { $0.id == itemId }), item.state == .unsent,
              let (mid, t) = thread(item.thread), let vm = runtimes[mid]?.vm, !stopping.contains(item.thread) else { return }
        stopping.insert(item.thread)
        hvLog("submit: Enter is pressed once for the message of the app in the input box of \(t.terminal)")
        Task {
            do { _ = try await vm.submitOwnText(t.terminal) }
            catch { flash("Could not submit it: \(Delivery.failure(error))", seconds: 6) }
            stopping.remove(item.thread)
            await refreshThreads(mid)
            let busy = thread(item.thread)?.thread.state == "working"
            for i in outbox.indices where outbox[i].thread == item.thread && outbox[i].state == .unsent {
                outbox[i].state = busy ? .waiting : .delivered; outbox[i].turn = thread(item.thread)?.thread.turn
            }
            await lookAtInputBox(item.thread, settle: false)
        }
    }

    // MARK: what the agent wrote (C2)

    /// A turn ended: read the terminal's screen, take what the agent wrote in this turn and keep it under the turn's
    /// last spoken line. It is not part of the record.
    private func captureTurn(machineId mid: String, terminal: String) async {
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard let vm = runtimes[mid]?.vm, let t = threadsByMachine[mid]?.first(where: { $0.terminal == terminal }) else { return }
        await refreshRecords(mid, all: true)
        let ls = lines(t.id)
        guard let last = ls.last(where: { $0.isAgent }) else { return }
        // a turn in which the agent said nothing has no spoken line to sit under
        if let me = ls.last(where: { !$0.isAgent }), me.seq > last.seq { hvLog("turn text: the turn of \(terminal) has no spoken line yet"); return }
        guard let screen = try? await vm.screen(terminal), let text = TurnText.extract(fromScreen: screen) else { return }
        var d = turnTexts[t.id] ?? [:]
        d[last.seq] = text
        if d.count > 30 { for k in d.keys.sorted().dropLast(30) { d[k] = nil } }
        turnTexts[t.id] = d
        hvLog("turn text: \(text.split(separator: "\n", omittingEmptySubsequences: false).count) lines under seq \(last.seq) of \(terminal)")
    }

    // MARK: the Hierarchy view's folds (C4)

    func toggleFold(_ node: String) {
        if folded.contains(node) { folded.remove(node) } else { folded.insert(node) }
        Store.folded = folded
    }

    // MARK: a machine in the list (C11)

    /// A machine's state in plain words for the list: connected and empty, connecting, or why it cannot be reached.
    func machineLine(_ m: SavedMachine) -> (text: String, tone: Tone) {
        switch status[m.id] ?? .connecting {
        case .online:
            let n = threadsByMachine[m.id]?.count ?? 0
            return n == 0 ? ("Connected. No sessions yet: agents started in herdr-core show up here.", .good) : ("Connected", .good)
        case .connecting: return ("Connecting…", .waiting)
        case .refused: return ("This machine does not accept this phone's key yet. Add the key shown in Settings to \(m.address).", .bad)
        case .hostKeyChanged: return ("The machine presented a different host key than the one you accepted. Open Settings to review it.", .bad)
        case .localNetwork: return ("Waiting for local network access. See the note above.", .waiting)
        case .failed(let why): return (why, .bad)
        }
    }
    enum Tone { case good, waiting, bad }

    // MARK: permission, screen, delete, pin

    /// Allow or Deny on a permission card (`hear --answer`). An Allow names the request the card shows (`shown`, from the
    /// lock-screen card; else the thread's card); when the agent asks something else by now, nothing is pressed and the card
    /// says so over the new request. One answer at a time per thread: while one is on its way the buttons are disabled.
    /// An answer that cannot go is never dropped without a word.
    func answerPermission(allow: Bool, thread forThread: String? = nil, shown: String? = nil) {
        let what = allow ? "Allow" : "Deny"
        guard let id = forThread ?? openThread, let (mid, t) = thread(id) else {
            hvLog("permission: \(what) not answered, the thread is not in the list")
            flash("\(what) was not answered: that session is not in the list any more.", seconds: 6)
            return
        }
        guard !answeringCard.contains(id) else { hvLog("permission: \(what) ignored, an answer is already on its way"); return }
        guard let vm = runtimes[mid]?.vm else {
            hvLog("permission: \(what) not answered, \(machineName(mid)) is not connected")
            flash("\(what) was not answered: \(machineName(mid)) is not connected right now.", seconds: 6)
            return
        }
        guard let p = t.permission else {
            hvLog("permission: \(what) not answered, \(t.terminal) has no waiting request")
            flash("\(what) was not answered: \(HearReply.reason("not-blocked"))", seconds: 6)
            return
        }
        cardNotes[id] = nil
        answeringCard.insert(id)
        syncActivity()
        Task {
            do {
                let r = try await vm.answerPermission(t.terminal, allow: allow, shown: allow ? (shown ?? p.request) : nil)
                hvLog("permission: \(allow ? "allow" : "deny") for \(t.terminal): \(r.status)")
                if r.changed {
                    cardNotes[id] = CardNote(request: r.detail, text: "The request changed before your answer arrived. Nothing was answered: this is the new one.")
                } else if let why = r.refusal { flash(why, seconds: 6) }
            } catch {
                hvLog("permission: \(what) for \(t.terminal) failed: \(plain(error))")
                flash(plain(error), seconds: 6)
            }
            answeringCard.remove(id)
            await refreshThreads(mid)
            await refreshRecords(mid, all: false)
            syncActivity()
        }
    }

    func screen(_ id: String) async -> String {
        guard let (mid, t) = thread(id), let vm = runtimes[mid]?.vm else { return "That machine is not connected." }
        do { return try await vm.screen(t.terminal) } catch { return "Could not read the screen: \(plain(error))" }
    }

    func deleteThread(_ id: String) async {
        guard let (mid, t) = thread(id), let vm = runtimes[mid]?.vm else { return }
        if openThread == id { openThread = nil }
        speech.stop(thread: id)
        if playing?.thread == id { stopSpeaking() }
        rules.close(id)
        if rules.speakingThread == nil { keepAlive.release() }
        do {
            try await vm.deleteThread(t.terminal)
            records[id] = []
            await refreshNote(mid)
        } catch { flash("Could not delete: \(plain(error))", seconds: 6) }
    }

    func setPin(thisDevice: Bool) {
        let p = Pin(device: thisDevice ? deviceId : nil, at: nowMs())
        let vms = onlineMachines
        Task {
            try? await PinSync.set(p, on: vms)
            for id in runtimes.keys { await refreshNote(id) }
            speakPending()
        }
    }

    // MARK: pictures

    /// A picture an agent attached with `--show`, fetched from the machine and kept on the phone.
    func picture(machineId: String, path: String) async -> UIImage? {
        let key = machineId + "|" + path
        if let c = pictureCache[key] { return c }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pictures")
        let file = dir.appendingPathComponent(digest)
        if let d = try? Data(contentsOf: file), let img = UIImage(data: d) { pictureCache[key] = img; return img }
        guard let vm = runtimes[machineId]?.vm, let data = try? await vm.host.fetchFile(path: path) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: file)
        guard let img = UIImage(data: data) else { return nil }
        pictureCache[key] = img
        return img
    }

    // MARK: handing the key to the other machines

    /// The machines the first machine's herdr-core knows that are not added yet.
    func handoffCandidates(via machineId: String) async throws -> [MachineView] {
        guard let api = runtimes[machineId]?.link?.api else { throw SSHError.closed }
        let have = Set(machines.map { $0.name.lowercased() } + machines.map { $0.host.lowercased() })
        return try await KeyHandoff.candidates(via: api)
            .filter { !have.contains($0.name.lowercased()) && !have.contains($0.host.lowercased()) }
    }

    func discover(via machineId: String, _ view: MachineView) async -> HandoffItem {
        guard let api = runtimes[machineId]?.link?.api else { return HandoffItem(view: view, discovery: nil, problem: "Not connected.") }
        do { return HandoffItem(view: view, discovery: try await KeyHandoff.discover(via: api, machine: view.name), problem: nil) }
        catch { return HandoffItem(view: view, discovery: nil, problem: plain(error), selected: false) }
    }

    /// After the person tapped Add on the confirmation screen: adds this phone's key on each machine, then
    /// saves it with the host keys that were read, to be reached directly.
    func addThroughFirst(via machineId: String, items: [HandoffItem]) async -> [String] {
        guard let api = runtimes[machineId]?.link?.api else { return ["Not connected."] }
        var results: [String] = []
        for item in items where item.selected {
            guard let d = item.discovery else { continue }
            do {
                let outcome = try await KeyHandoff.addKey(publicKeyLine, via: api, machine: item.view.name)
                let name = d.host.isEmpty ? item.view.name : d.host
                addMachine(SavedMachine(id: UUID().uuidString, name: item.view.name.isEmpty ? name : item.view.name,
                                        host: d.addresses.first ?? item.view.host, port: 22, user: d.account,
                                        hostKeys: d.hostKeys.map(\.line),
                                        altHosts: Array(d.addresses.dropFirst()) + (d.addresses.contains(item.view.host) ? [] : [item.view.host])))
                results.append("\(item.view.name): key \(outcome.rawValue)")
            } catch { results.append("\(item.view.name): \(plain(error))") }
        }
        return results
    }

    // MARK: sessions

    func machineVM(_ id: String) -> VoiceMachine? { runtimes[id]?.vm }

    /// reads the screen of every session of this machine that has started but not reported yet.
    func refreshStarting(_ id: String) async {
        guard let vm = runtimes[id]?.vm else { return }
        let threads = threadsByMachine[id] ?? []
        let live = Set(threads.filter(\.starting).map(\.id))
        for k in startScreens.keys where machineOfThread[k] == id && !live.contains(k) { startScreens[k] = nil; startNotes[k] = nil }
        for t in threads where t.starting {
            let screen = (try? await vm.startScreen(t.terminal)) ?? nil
            if startScreens[t.id] != screen {
                startScreens[t.id] = screen
                if case .question(let q)? = screen { hvLog("starting: \(t.terminal) asks \"\(q.title)\" with \(q.choices.count) choices, selection on \(q.selected + 1)") }
                else if case .other? = screen { hvLog("starting: \(t.terminal) shows a screen that is not a question") }
            }
        }
    }

    /// The person taps a choice on a starting session's question: the app moves the selection with the arrow keys,
    /// reads the screen to check it, and only then presses Enter. Nothing spoken or typed answers it.
    func answerQuestion(_ id: String, choose index: Int) {
        guard let (mid, t) = thread(id), let vm = runtimes[mid]?.vm, case .question(let q)? = startScreens[id], !answering.contains(id) else { return }
        answering.insert(id); startNotes[id] = nil
        Task {
            let out = await vm.answerQuestion(t.terminal, choose: index, of: q)
            switch out {
            case .confirmed:
                hvLog("question: chose \"\(q.choices[index])\" on \(t.terminal), selection checked, Enter pressed")
                startScreens[id] = nil
            case .failed(let why):
                hvLog("question: not confirmed on \(t.terminal): \(why)")
                startNotes[id] = why
            }
            answering.remove(id)
            await refreshThreads(mid); await refreshStarting(mid)
        }
    }

    /// starts a session and returns its thread id. The first message, if any, is sent once the program has reported.
    func startSession(machineId: String, program: FoundProgram, folder: String, name: String, firstMessage: String,
                      placement: Placement) async throws -> String {
        guard let vm = runtimes[machineId]?.vm else { throw VoiceHostError.remote("That machine is not connected.") }
        let s = try await vm.startSession(program: program, folder: folder, name: name, placement: placement)
        var recent = Store.recentFolders
        recent[machineId] = ([s.folder] + (recent[machineId] ?? []).filter { $0 != s.folder }).prefix(8).map { $0 }
        Store.recentFolders = recent
        let tid = vm.coreId + "/" + s.terminal
        let first = firstMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !first.isEmpty { firstMessages[tid] = first; firstMessageAges[tid] = Date() }
        hvLog("session started: \(s.terminal) (\(program.program.rawValue)) in \(machineName(machineId)), \(placement == .none ? "not placed in Herdr" : "placed in Herdr with labels"), first message \(first.isEmpty ? "none" : "waits for the program")")
        await refreshThreads(machineId)
        return tid
    }

    /// Sends the first message of a session started here once its program has reported.
    private func startedSessionsReady(_ ts: [AgentThread]) {
        for t in ts where !t.starting && (t.state == "idle" || t.state == "done") {
            guard let text = firstMessages.removeValue(forKey: t.id) else { continue }
            hvLog("session \(t.terminal) reported: sending its first message")
            Task { await send(text, spoken: false, in: t.id) }
        }
    }

    /// ends a session: the terminal is stopped and removed, and its record, files and marks go with it.
    func endSession(_ id: String) async {
        guard let (mid, t) = thread(id), let vm = runtimes[mid]?.vm else { return }
        if openThread == id { openThread = nil }
        Nav.shared.path = []
        speech.stop(thread: id)
        if playing?.thread == id { stopSpeaking() }
        rules.close(id)
        if rules.speakingThread == nil { keepAlive.release() }
        do {
            try await vm.endSession(t.terminal)
            hvLog("session ended: \(t.terminal) removed with its record, files and marks")
            records[id] = nil; startScreens[id] = nil; firstMessages[id] = nil
            clearDraft(id, "its session was ended")
            threadsByMachine[mid]?.removeAll { $0.id == id }
            await refreshNote(mid); await refreshThreads(mid)
            flash("Ended \(t.name).", seconds: 4)
        } catch {
            flash("Could not end \(t.name): \(plain(error))", seconds: 8)
            await refreshThreads(mid)
        }
    }

    /// starts the guided tour on a machine: a session in its home folder, in the program's ordinary permission mode,
    /// whose first message tells the agent to read the script that is installed beside `say` and begin.
    func startTour(machineId: String) async -> String? {
        guard let vm = runtimes[machineId]?.vm else { return "That machine is not connected." }
        do {
            let found = try await vm.programs()
            guard let program = found.first(where: { $0.program == .claudeCode }) ?? found.first else {
                return "No agent program (Claude Code, Codex or opencode) was found on \(machineName(machineId))."
            }
            let script = try await vm.host.tourPath()
            let tid = try await startSession(machineId: machineId, program: program, folder: "~", name: "tour",
                                             firstMessage: "Read \(script) and begin the tour.", placement: .none)
            hvLog("tour: started on \(machineName(machineId)) as \(tid)")
            Nav.shared.sheet = nil
            Nav.shared.path = [tid]
            return nil
        } catch { return plain(error) }
    }

    // MARK: Live Activity

    /// The link a tap on the card uses: the app opens on this thread.
    static func threadURL(_ id: String) -> String {
        "herdrvoice://thread?id=" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }

    /// Makes the lock-screen activity match the speaking thread: it follows that thread when
    /// another one is opened, and stays when the list is shown.
    func syncActivity() {
        guard let id = rules.speakingThread, let row = rows.first(where: { $0.id == id }) else {
            liveActivity.sync(thread: nil, name: "", state: nil); return
        }
        // the one more button: Hush while the app reads or has lines to read, Stop while the agent works with nothing read
        var extra = ""
        if !muted && (speaking || !speech.pending.isEmpty) { extra = "hush" } else if row.state == "working" { extra = "stop" }
        // the card shows the waiting request wherever it offers Allow, and its Allow names that request
        let request = thread(id)?.thread.permission?.request
        let text = request.map { ActivityCard.requestText($0) }
        var state = ThreadActivityAttributes.ContentState(
            state: row.state, permission: text,
            answersOnLockScreen: ActivityCard.offersAnswer(.lockScreen, request: text),
            answersInIsland: ActivityCard.offersAnswer(.expandedIsland, request: text),
            answering: answeringCard.contains(id),
            speaking: speaking, paused: !keepAlive.engaged, extra: extra, openURL: Self.threadURL(id))
        activityRequest = state.answersOnLockScreen || state.answersInIsland ? request : nil
        #if DEBUG
        if var o = debugActivity { o.openURL = state.openURL; state = o }
        #endif
        liveActivity.sync(thread: id, name: row.name, state: state)
    }

    /// A button on the Live Activity was pressed (its intent runs in this process). It acts on the speaking thread.
    /// Hush is the app's own mute.
    func activityAction(_ action: ActivityAction) {
        hvLog("activity button \(action.rawValue)")
        guard let id = rules.speakingThread else { return }
        keepAlive.touch()
        switch action {
        case .hush: setMuted(true)
        case .stop: stopTurn(id)
        case .allow:
            // the request the card was showing; with none on the card, nothing is allowed
            guard let shown = activityRequest else {
                hvLog("permission: Allow on the card, but the card showed no request; nothing is answered")
                flash("Nothing was allowed: the card did not show a request. Open the thread to answer.", seconds: 6)
                break
            }
            answerPermission(allow: true, thread: id, shown: shown)
        case .deny: answerPermission(allow: false, thread: id)
        }
        syncActivity()
    }

    /// The app was opened from outside: a tap on the card (`herdrvoice://thread?id=...`), or a notification.
    func handleURL(_ url: URL) {
        guard url.scheme == "herdrvoice", url.host == "thread",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value else { return }
        hvLog("opened from a link: thread \(id)")
        openFromOutside(id)
    }

    func openFromOutside(_ id: String) {
        guard thread(id) != nil else { hvLog("opened from outside: thread \(id) is not in the list"); return }
        Nav.shared.sheet = nil
        Nav.shared.path = [id]
        hvLog("opened thread \(terminalName(id)) from outside the app")
    }

    // MARK: debug

    #if DEBUG
    /// Debug step `headsetstate`: what the app holds for the headset button, in the log.
    func debugHeadsetState() {
        hvLog("headset state: setting \(headsetButton ? "on" : "off"), wanted \(headsetWanted), commands registered \(headset.registered), session \(keepAlive.mode?.title ?? "not held")\(keepAlive.audio.button ? " (button wanted: not mixing)" : ""), idle silence off the headset \(keepAlive.audio.idleSilenceOnSpeaker ? "on" : "off"), silence on the phone's speaker now \(keepAlive.audio.silenceOnSpeaker ? "yes" : "no"), cue sounding \(keepAlive.audio.cueSounding ? "yes" : "no"), flow \(headsetRunner.flow.phase)")
    }
    /// Debug step `interrupt`: the system takes the audio away (a call, the assistant, an alarm), as the interruption notification would say.
    func debugInterrupt() { keepAlive.onInterruptionBegan() }
    /// Debug steps for the microphone's engine refusing to open (or not), the stand-in call's behaviour, a hang-up.
    func debugMicEngine(fail: String?) { SpeechStub.openFails = fail }
    func debugCall(mode: String) { _ = headsetRunner; stubCall?.mode = StubCallFramework.Mode(rawValue: mode) ?? .ok }
    func debugHangUp() { stubCall?.personHangsUp() }
    func debugLockRecording() {
        phase = .recording(locked: true); liveWords = SpeechStub.words
    }
    func debugVoiceSend(_ words: String) async {
        guard let id = openThread else { return }
        await send(words, spoken: true, in: id)
    }
    func debugPaste() {
        UIPasteboard.general.image = UIImage(data: debugPhotoData)
        refreshPasteboard()
    }
    func debugSetPhase(_ p: TalkPhase, words: String = "") { phase = p; liveWords = words }
    /// Debug step `turntext|<lines>`: what the agent wrote arrives under the open thread's last agent line, as a finished turn's would.
    func debugTurnText(lines n: Int) {
        guard let id = openThread, let last = lines(id).last(where: { $0.isAgent }) else { hvLog("turn text (debug): no agent line"); return }
        var d = turnTexts[id] ?? [:]
        d[last.seq] = (1...max(1, n)).map { "| row \($0) | a column of the table the agent printed | \($0 * 7) |" }.joined(separator: "\n")
        turnTexts[id] = d
        hvLog("turn text (debug): \(n) lines under seq \(last.seq)")
    }
    /// Debug only: the talk bar in a chosen state (for the B3 card loop and for screenshots).
    @Published var debugTyping = false
    func debugBarState(_ name: String) {
        debugTyping = name == "typing"
        switch name {
        case "locked": debugSetPhase(.recording(locked: true), words: "run the unit tests for the parser and then tell me which ones failed")
        case "hearing": debugSetPhase(.hearing)
        case "notice": debugSetPhase(.idle); showNotice("I heard \"thank you\". Not sent. The word for yes is \"\(yesPhraseInUse)\".", seconds: 60)
        case "transcript": debugSetPhase(.recording(locked: false), words: String(repeating: "this is a long message that is being said out loud and keeps going ", count: 5))
        default: debugSetPhase(.idle); dismissNotice()
        }
    }
    var debugPhotoData: Data {
        let size = CGSize(width: 800, height: 500)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.93, green: 0.95, blue: 1, alpha: 1).setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.11, green: 0.31, blue: 0.85, alpha: 1).setFill()
            for (i, h) in [300.0, 240, 140, 60, 40].enumerated() { ctx.fill(CGRect(x: 80 + Double(i) * 130, y: 440 - h, width: 90, height: h)) }
        }
        return img.jpegData(compressionQuality: 0.8)!
    }
    #endif
}

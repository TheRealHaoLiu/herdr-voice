// Herdr Voice helper: a menu-bar app (no Dock icon) that holds the system-wide talk key, the microphone and the voice for
// the Mac client, and is the speech worker for the server on this Mac. The thread itself is shown by the Herdr mod
// (../mod). Every rule is in HerdrVoiceCore and the host commands; this file only puts the parts together.
//
// `HerdrVoiceHelper --speech-worker [--server-state <folder>]` runs only the speech worker: no menu, no talk key, no
// microphone, no Herdr lookups, nothing read aloud. It prints one line to standard error for each change of state.
import AppKit
import HerdrVoiceCore
import HerdrVoiceHelperKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var client: VoiceClient!
    private var menuBar: MenuBar!
    private let talkKey = TalkKey()
    private let transcriber = ParakeetTranscriber()
    /// One Parakeet for the talk key and the server's jobs; the talk key goes first.
    private lazy var sharedModel = SharedTranscriber(transcriber)
    private let kokoro = KokoroVoice()
    private var worker: SpeechWorker?
    private var workerTask: Task<Void, Never>?
    private var workerState: SpeechWorker.State = .starting
    private var voiceProblem: String?
    private var speechState = "Speech model: loading"
    private var keyProblem: String?
    private var timer: Timer?
    private var ticks = 0

    func applicationDidFinishLaunching(_ note: Notification) {
        let env = ProcessInfo.processInfo.environment
        let deviceId: String
        do { deviceId = try DeviceIdentity.load(folder: DeviceIdentity.stateFolder()) } catch {
            let a = NSAlert(); a.messageText = "Herdr Voice cannot keep its device id"; a.informativeText = error.localizedDescription
            a.runModal(); NSApp.terminate(nil); return
        }
        let defaults = UserDefaults.standard
        let settings = VoiceClient.Settings(yesPhrase: defaults.string(forKey: "yesPhrase"),
                                            stopPhrase: defaults.string(forKey: "stopPhrase"))
        let local = LocalRunner()
        let hosts = HerdrCoreHosts(local: local, localDataDir: env["HERDR_VOICE_DIR"].flatMap { $0.hasPrefix("/") ? $0 : nil })
        client = VoiceClient(deviceId: deviceId, settings: settings, hosts: hosts, focus: HerdrAppFocus(runner: local),
                             microphone: AudioCapture(), transcriber: sharedModel.forPerson, voice: SystemVoice(),
                             muted: defaults.bool(forKey: "muted"))
        menuBar = MenuBar(client: client)
        menuBar.speechState = { [unowned self] in self.keyProblem.map { self.speechState + ". " + $0 } ?? self.speechState }
        menuBar.workerState = { [unowned self] in
            "Speech for the server: " + self.workerState.words + (self.voiceProblem.map { "; no voice (\($0))" } ?? "")
        }
        menuBar.onTalkKey = { [unowned self] n in
            TalkKeyChoice.savedIndex = n
            self.keyProblem = self.talkKey.listen(TalkKeyChoice.all[n]) ? nil : "That talk key is taken by another app; pick another"
        }
        client.onChange = { [weak self] in self?.menuBar.refresh() }

        talkKey.onPress = { [unowned self] in Task { await self.client.talkBegan() } }
        talkKey.onRelease = { [unowned self] in Task { await self.client.talkEnded() } }
        talkKey.onCancel = { [unowned self] in self.client.talkCancelled() }
        if !talkKey.listen(TalkKeyChoice.all[TalkKeyChoice.savedIndex]) {
            keyProblem = "That talk key is taken by another app; pick another"
        }

        Task {
            await transcriber.prepare()
            switch await transcriber.state {
            case .ready: speechState = "Speech model: ready"
            case .failed(let why): speechState = "Speech model failed to load: \(why)"
            default: break
            }
            menuBar.refresh()
            await startWorker()
        }
        Task { await client.start() }
        // The speaking thread's record every second; every thread's, and the notes, every five; presence every thirty.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// The speech worker for the server, once the models are loaded (until then the server sees no worker and its clients
    /// fall back at once). The Mute item does not touch it: mute silences this Mac, not the service to other devices.
    private func startWorker() async {
        await kokoro.prepare()
        if case .failed(let why) = await kokoro.state { voiceProblem = why }
        let state = ServerStateFolder.resolve(argument: nil, setting: ServerStateFolder.savedSetting())
        let w = SpeechWorker(server: HTTPSpeechServer(state: state), transcriber: sharedModel.forJobs, voice: kokoro,
                             onState: { [weak self] s in Task { @MainActor in self?.workerState = s } })
        worker = w
        workerTask = Task.detached { await w.run() }
    }

    private func tick() {
        ticks += 1
        let n = ticks
        Task {
            if n % 30 == 0 { await client.heartbeat(); await client.discoverThreads() }
            if n % 5 == 0 { await client.refreshNotes(); await client.poll(all: true) } else { await client.poll(all: false) }
        }
    }
}

/// The speech worker alone, until the process is killed.
enum HeadlessWorker {
    static func say(_ line: String) {
        FileHandle.standardError.write(Data(("speech worker: " + line + "\n").utf8))
    }

    static func run(serverState: String?) -> Never {
        let state = ServerStateFolder.resolve(argument: serverState, setting: ServerStateFolder.savedSetting())
        say("server state folder \(state.folder.path), port \(state.port)")
        let parakeet = ParakeetTranscriber(download: false)
        let kokoro = KokoroVoice(note: { say($0) })
        let worker = SpeechWorker(server: HTTPSpeechServer(state: state), transcriber: SharedTranscriber(parakeet).forJobs,
                                  voice: kokoro, onState: { say($0.words) })
        Task.detached {
            await parakeet.prepare()
            switch await parakeet.state {
            case .ready: say("speech model ready")
            case .failed(let why): say("speech model not loaded: \(why)")
            default: break
            }
            await kokoro.prepare()
            switch await kokoro.state {
            case .ready: say("voice ready")
            case .failed(let why): say("voice not loaded: \(why)")
            default: break
            }
            await worker.run()
        }
        dispatchMain()
    }
}

switch HelperCommandLine.parse(Array(CommandLine.arguments.dropFirst())) {
case .speechWorker(let folder):
    HeadlessWorker.run(serverState: folder)
case .wrong(let why):
    FileHandle.standardError.write(Data((why + "\n").utf8))
    exit(2)
case .app:
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

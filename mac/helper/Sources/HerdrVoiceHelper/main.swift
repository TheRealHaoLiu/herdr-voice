// Herdr Voice helper: an app with no Dock icon and no menu-bar item that holds the system-wide talk key, the microphone and
// the voice for the Mac client, and is the speech worker for the server on this Mac. Its face is a floating panel, with a
// right-click menu and a settings window. The thread itself is shown by the Herdr mod (../mod). Every rule is in
// HerdrVoiceCore and the host commands; this file only puts the parts together.
//
// `HerdrVoiceHelper --speech-worker [--server-state <folder>]` runs only the speech worker: no panel, no talk key, no
// microphone, no Herdr lookups, nothing read aloud. It prints one line to standard error for each change of state.
// `HerdrVoiceHelper --indicator-pictures <folder>` draws the floating indicator in each state, and the settings window's
// content, into PNG files and exits.
// `HerdrVoiceHelper --microphone-probe <device UID | default> [--rounds <n>] [--seconds <s>] [--ask-access] --out <file>`
// records from that microphone through `AudioCapture` and writes counts and levels (never sound) to the file
// (MicrophoneProbe.swift).
// `HerdrVoiceHelper --microphone-hold-call-mode [--seconds <s>] [--ask-access]` holds the system default input open with
// voice processing on, as another app in a call does, and prints when it opens and closes (MicrophoneHoldCallMode.swift).
// `HerdrVoiceHelper --voice-cut-probe --after-words <n> [--text <text>] [--out <file>]` PLAYS SOUND: it reads a text in the
// system voice and imitates the voice's early end after n words (VoiceCutProbe.swift).
// `HerdrVoiceHelper --voice-render-probe --silent [--text <text>] [--out <file>]` renders a text as the rendered voice does
// and plays nothing; without `--silent` it PLAYS SOUND through the rendered voice (VoiceRenderProbe.swift).
import AppKit
import HerdrVoiceCore
import HerdrVoiceHelperKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var client: VoiceClient!
    private var indicator: Indicator!
    private let menu = RightClickMenu()
    private var settingsWindow: SettingsWindow?
    private var deviceId = ""
    private var recorder: TalkKeyRecorderWindow?
    private var noticeTimer: Timer?
    private let defaults = UserDefaults.standard
    private let talkKey = TalkKey()
    /// The Mac's sound devices, for the chosen microphone and speaker and the settings window's Audio group.
    private let audioDevices = CoreAudioDevices()
    private let transcriber = ParakeetTranscriber()
    /// One Parakeet for the talk key and the server's jobs; the talk key goes first.
    private lazy var sharedModel = SharedTranscriber(transcriber)
    private var worker: SpeechWorker?
    private var workerTask: Task<Void, Never>?
    private var workerState: SpeechWorker.State = .starting
    private enum Model { case loading, ready, failed(String) }
    private var model = Model.loading
    private var speechState: String {
        switch model {
        case .loading: return "Speech model: loading"
        case .ready: return "Speech model: ready"
        case .failed(let why): return "Speech model failed to load: \(why)"
        }
    }
    private var keyTaken = false
    private var timer: Timer?
    private var ticks = 0
    /// The event log (`events.log` in the state folder); nil only before launch has finished.
    private var events: EventLog?
    private var upkeep: HostUpkeep?
    /// The server's state folder: the speech worker's, and the one the server this helper runs is given.
    private var serverState = ServerStateFolder.resolve(argument: nil, setting: ServerStateFolder.savedSetting())
    private var server: ServerSupervisor?
    private var serverPhase = ServerPhase.off
    private var serverSettings = ServerSettings()
    private var herdrDownTold = false
    private var connectWindow: ConnectDeviceWindow?
    private var pairApprovals: PairApprovals?
    private var pairWatchPort: Int?
    private var pairWindows: [String: PairApprovalWindow] = [:]
    private var pairing: (link: PairingLink?, failure: String?, asked: Int) = (nil, nil, 0)
    private var pairingTimer: Timer?
    private var devicesTimer: Timer?

    func applicationWillTerminate(_ note: Notification) {
        server?.stopAtQuit()
        events?.write("quit")
        events?.flush()
    }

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
        let events = EventLog(folder: DeviceIdentity.stateFolder())
        self.events = events
        // The rendered voice reads lines unless the `voiceEngine` setting says `live`; the live system voice is its fallback.
        let systemVoice = SystemVoice(store: defaults, devices: audioDevices)
        systemVoice.log = { events.write($0) }
        let engine = VoiceEngineSetting.current(defaults)
        let voice: VoiceOutput
        switch engine {
        case .live:
            voice = systemVoice
        case .rendered:
            let player = RenderedPiecePlayer(store: defaults, devices: audioDevices)
            player.log = { events.write($0) }
            let rendered = RenderedVoice(renderer: SystemVoiceRenderer(), player: player, live: systemVoice)
            rendered.log = { events.write($0) }
            voice = rendered
        }
        let microphone = AudioCapture(store: defaults, devices: audioDevices)
        microphone.log = { events.write($0) }
        client = VoiceClient(deviceId: deviceId, settings: settings, hosts: hosts, focus: HerdrAppFocus(runner: local),
                             microphone: microphone, transcriber: sharedModel.forPerson, voice: voice,
                             muted: defaults.bool(forKey: "muted"))
        client.log = { events.write($0) }
        // the host files the bundle carries, and the voice hook of each agent talked to, looked after in the background
        let upkeep = HostUpkeep(runnerFor: { m -> CommandRunner in if let m { return HerdrCoreRunner(machine: m, local: local) }; return local },
                                files: HostFile.bundled(kit: ServerKit.inBundle(resources: Bundle.main.resourceURL)),
                                localDataDir: env["HERDR_VOICE_DIR"].flatMap { $0.hasPrefix("/") ? $0 : nil })
        upkeep.log = { events.write($0) }
        upkeep.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
        client.upkeep = upkeep
        self.upkeep = upkeep
        self.deviceId = deviceId
        indicator = Indicator()
        let bundle = Bundle.main.bundleURL.pathComponents.suffix(2).joined(separator: "/")
        events.write("start: \(bundle), talk key \(TalkKeySetting.current(defaults).title), device \(deviceId), "
                     + "muted \(client.muted), panel shown true")
        events.write("voice: engine \(engine.rawValue)")
        menu.items = { [unowned self] in
            PanelMenu.items(muted: self.client.muted, pinned: self.client.isPinned, key: TalkKeySetting.current(self.defaults),
                            speechModel: self.modelLine, serverSpeech: self.serverLine, notice: self.client.lastNotice,
                            herdrNotRunning: self.client.herdrNotRunning,
                            server: ServerMenuLine(on: ServerSwitchSetting.isOn(self.defaults),
                                                   status: ServerWords.short(self.serverPhase, self.serverSettings)),
                            hook: self.upkeep?.finding(preferring: self.client.focusedAgent?.address)?.menuLine,
                            hookStatus: self.upkeep?.statusLine(for: self.client.focusedAgent?.address))
        }
        menu.onAction = { [unowned self] action in
            switch action {
            case .mute: self.setMuted(!self.client.muted, from: "menu")
            case .pin: self.setPinned(!self.client.isPinned, from: "menu")
            case .settings: self.openSettings()
            case .quit: NSApp.terminate(nil)
            case .server: self.setServer(!ServerSwitchSetting.isOn(self.defaults), from: "menu")
            case .openPage: self.openPage()
            case .connectDevice: self.openConnect()
            case .fixHook: self.fixHook()
            }
        }
        indicator.onMenu = { [unowned self] event, view in
            self.events?.write("menu: opened from the panel")
            self.menu.open(with: event, for: view)
        }
        indicator.onCount = { [unowned self] in self.client.countClicked() }
        client.onChange = { [weak self] in self?.refresh() }

        talkKey.onPress = { [unowned self] in Task { await self.client.talkBegan() } }
        talkKey.onRelease = { [unowned self] firstTap in Task { await self.client.talkEnded(mayBeFirstTap: firstTap) } }
        talkKey.onCancel = { [unowned self] in self.client.talkCancelled() }
        talkKey.onDoubleTap = { [unowned self] endsPress in Task { await self.client.doubleTapped(endingPress: endsPress) } }
        listen(TalkKeySetting.current(defaults))

        events.write("speech model: loading")
        Task {
            await transcriber.prepare()
            switch await transcriber.state {
            case .ready: model = .ready
            case .failed(let why): model = .failed(why)
            default: break
            }
            events.write(speechState)
            refresh()
        }
        startWorker()
        startServer(environment: env)
        Task { await client.start() }
        // The focus in the Herdr window every second (`herdr-app status`, about 20 ms on the build Mac; the rest only when it
        // moved, and every five seconds for the name). The speaking and the focused thread's records every second; every
        // thread's, and the notes, every five; presence every thirty.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func listen(_ choice: TalkKeyChoice) {
        keyTaken = !talkKey.listen(choice)
        if keyTaken { events?.write("talk key: \(choice.title) could not be registered (taken by another app)") }
        refresh()
    }

    /// The speech model's line in the menu and the settings window.
    private var modelLine: String {
        keyTaken ? speechState + ". That talk key is taken by another app; pick another" : speechState
    }

    private var serverLine: String {
        "Speech for the server: " + workerState.words
    }

    // MARK: settings: the one path for each, used by the menu and the settings window alike

    private func setMuted(_ on: Bool, from source: String) {
        events?.write("settings: mute \(on ? "on" : "off") (from the \(source))")
        client.setMuted(on)
        defaults.set(client.muted, forKey: "muted")
        refresh()
    }

    private func setPinned(_ on: Bool, from source: String) {
        events?.write("settings: pin \(on ? "this Mac" : "released") (from the \(source))")
        Task { await client.setPinned(on); refresh() }
    }

    private func useKey(_ choice: TalkKeyChoice) {
        events?.write("settings: talk key \(choice.title)")
        TalkKeySetting.useCustom(choice, defaults)
        listen(choice)
    }

    private func openSettings() {
        if let w = settingsWindow { w.open(); return }
        events?.write("settings: window opened")
        let w = SettingsWindow()
        let v = w.view
        v.onPickKey = { [unowned self] i in
            let snapshot = self.settingsSnapshot()
            guard let c = snapshot.choice(at: i), c != TalkKeySetting.current(self.defaults) else { return }
            self.useKey(c)
        }
        v.onRecordKey = { [unowned self] in self.openRecorder() }
        v.onMute = { [unowned self] on in self.setMuted(on, from: "settings window") }
        v.onPin = { [unowned self] on in self.setPinned(on, from: "settings window") }
        v.onMoveHome = { [unowned self] in
            self.events?.write("settings: indicator moved back to the corner")
            self.indicator.moveToCorner()
        }
        v.onShowLog = { [unowned self] in
            guard let file = self.events?.file else { return }
            self.events?.write("settings: event log shown in Finder")
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
        v.onServer = { [unowned self] on in self.setServer(on, from: "settings window") }
        v.onPort = { [unowned self] text in self.setPort(text) }
        v.onMode = { [unowned self] mode in self.setMode(mode) }
        v.onOpenPage = { [unowned self] in self.openPage() }
        v.onCopyKey = { [unowned self] in self.copyKey() }
        v.onConnect = { [unowned self] in self.openConnect() }
        v.onPickDevice = { [unowned self] role, item in self.useDevice(item, for: role) }
        v.onRemoveDevice = { [unowned self] d in self.confirmRemove(d) }
        // the Audio pop-ups follow devices coming and going, and the defaults, while the window is open
        audioDevices.watch { [weak self] in self?.refresh() }
        w.onClose = { [unowned self] in
            self.events?.write("settings: window closed")
            self.audioDevices.stopWatching()
            self.devicesTimer?.invalidate(); self.devicesTimer = nil
            self.settingsWindow = nil
        }
        settingsWindow = w
        v.show(settingsSnapshot())
        // the paired devices: read now, and again every few seconds while the window is open
        refreshDevices()
        devicesTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
        w.open()
    }

    private func devicesList() -> PairedDevices? {
        guard serverPhase.isRunning else { return nil }
        let state = serverState, port = serverSettings.port, events = self.events
        return PairedDevices(.init(fetch: { try await ServerPairing.devices(state: state, port: port) },
                                   remove: { id in try await ServerPairing.remove(state: state, port: port, device: id) },
                                   log: { events?.write($0) }))
    }

    /// The Paired devices list in the settings window, read from the server.
    private func refreshDevices() {
        guard let w = settingsWindow else { return }
        guard let list = devicesList() else { w.view.showDevices(.problem("The server is not running.")); return }
        Task { [weak self] in
            let shown = await list.refresh()
            await MainActor.run { self?.settingsWindow?.view.showDevices(shown) }
        }
    }

    /// Fix the Voice Hook… was picked: show what would change in the program's settings, and change it only on Apply.
    private func fixHook() {
        guard let upkeep, let f = upkeep.finding(preferring: client.focusedAgent?.address) else { return }
        events?.write("menu: fix the voice hook of \(f.address)")
        Task { [weak self] in
            let diff: String
            do { diff = try await upkeep.diff(f) } catch {
                await MainActor.run { self?.client.notify("Could not read the hook's settings. \(error)") }
                return
            }
            await MainActor.run { self?.confirmHook(f, diff: diff) }
        }
    }

    private func confirmHook(_ f: HookFinding, diff: String) {
        guard let upkeep else { return }
        let alert = NSAlert()
        alert.messageText = f.menuLine
        alert.informativeText = HookWords.detail(f)
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 260))
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.string = diff.isEmpty ? "(no change)" : diff
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 260))
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: HookWords.apply)    // the default button: Return applies
        alert.addButton(withTitle: HookWords.notNow)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { upkeep.dismiss(f); return }
        Task { [weak self] in
            let words: String
            do { _ = try await upkeep.fix(f); words = HookWords.done(f) } catch { words = "The voice hook was not changed. \(error)" }
            await MainActor.run { self?.client.notify(words) }
        }
    }

    /// Remove was pressed: ask first (Return confirms; it only affects that one device), then cut it off.
    private func confirmRemove(_ d: PairedDevice) {
        guard let list = devicesList() else { return }
        let alert = NSAlert()
        alert.messageText = PairedDeviceWords.confirmTitle(d)
        alert.informativeText = PairedDeviceWords.confirmDetail
        alert.addButton(withTitle: PairedDeviceWords.remove)   // the default button: Return confirms
        alert.addButton(withTitle: PairedDeviceWords.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { [weak self] in
            let shown = await list.remove(d)
            await MainActor.run { self?.settingsWindow?.view.showDevices(shown) }
        }
    }

    private func settingsSnapshot() -> SettingsSnapshot {
        SettingsSnapshot.make(store: defaults, muted: client.muted, pinned: client.isPinned, speechModel: modelLine,
                              serverSpeech: serverLine, deviceId: deviceId, logPath: events?.file.path ?? "",
                              server: ServerSection.make(on: ServerSwitchSetting.isOn(defaults), phase: serverPhase,
                                                         settings: serverSettings, hasKey: serverState.hasKey),
                              audio: audioDevices)
    }

    /// A microphone or speaker picked in the settings window; used from the next recording or line.
    private func useDevice(_ item: AudioDeviceItem, for role: AudioRole) {
        AudioDeviceSetting.pick(item, role, defaults)
        switch item {
        case .systemDefault: events?.write("settings: \(role.rawValue) the system default")
        case .device(let c): events?.write("settings: \(role.rawValue) \(c.name)")
        }
        refresh()
    }

    /// The floating indicator and the settings window, from the client's state and the app's problems. A notice is looked
    /// at again when its few seconds are over.
    private func refresh() {
        settingsWindow?.view.show(settingsSnapshot())
        var problems: [IndicatorProblem] = []
        switch model {
        case .loading: problems.append(.modelLoading)
        case .failed: problems.append(.modelFailed)
        case .ready: break
        }
        if keyTaken { problems.append(.keyTaken) }
        if client.herdrNotRunning { problems.append(.herdrNotRunning) }
        if client.herdrNotRunning != herdrDownTold {
            herdrDownTold = client.herdrNotRunning
            let down = herdrDownTold
            Task { await server?.setHerdrDown(down) }
        }
        let input = IndicatorState.Input(client: client, problems: problems, key: TalkKeySetting.current(defaults).shortTitle)
        let now = Date()
        indicator.show(IndicatorState.make(input, now: now))
        noticeTimer?.invalidate(); noticeTimer = nil
        if let end = IndicatorState.noticeEnds(input, now: now) {
            noticeTimer = Timer.scheduledTimer(withTimeInterval: end.timeIntervalSince(now) + 0.05, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    /// "Record a key…": while the recorder is open the talk key is stopped, so it neither starts a recording nor swallows the
    /// keys being recorded. A key that cannot be registered is refused in the window, and the setting stays as it was; the
    /// old key listens again when the window closes.
    private func openRecorder() {
        if let r = recorder { r.open(); return }
        let before = TalkKeySetting.current(defaults)
        talkKey.stop()
        let r = TalkKeyRecorderWindow(current: before)
        r.onUse = { [unowned self] choice in
            guard self.talkKey.listen(choice) else {
                self.talkKey.stop()
                self.events?.write("settings: recorded key \(choice.title) refused (taken by another app)")
                return "\(choice.shortTitle) is taken by another app. Hold other keys, or Cancel to keep \(before.shortTitle)."
            }
            self.events?.write("settings: talk key \(choice.title) (recorded)")
            TalkKeySetting.useCustom(choice, self.defaults)
            self.keyTaken = false
            self.refresh()
            return nil
        }
        r.onClose = { [unowned self] changed in
            self.recorder = nil
            if !changed { self.listen(TalkKeySetting.current(self.defaults)) }
        }
        recorder = r
        r.open()
    }

    /// The speech worker for the server, from the start: voice jobs need no model, and a clip waits for Parakeet while it
    /// loads. Mute does not touch it: mute silences this Mac, not the service to other devices.
    private func startWorker() {
        let state = serverState
        let events = self.events
        let w = HeadlessWorker.make(state: state, parakeet: transcriber, shared: sharedModel,
                                    onState: { [weak self] s in
                                        Task { @MainActor in
                                            self?.workerState = s
                                            self?.events?.write("speech for the server: \(s.words)")
                                            self?.refresh()   // the settings window's status
                                        }
                                    },
                                    onJob: { events?.write($0) })
        worker = w
        workerTask = Task.detached { await w.run() }
    }

    // MARK: the server this helper runs

    /// The server as the helper's child, from the kit in the bundle, given the speech worker's state folder. Started now
    /// when it was on when the helper last ran (a fresh install: off).
    private func startServer(environment env: [String: String]) {
        let kit = ServerKit.inBundle(resources: Bundle.main.resourceURL)
        let state = serverState, home = NSHomeDirectory()
        serverSettings = ServerSettings.read(state: state, environment: env)
        let runtime = kit.flatMap { ServerRuntime.find(kit: $0, home: home) }
        events?.write("server: kit \(kit == nil ? "missing" : "present"), runtime "
                      + (runtime.map { if case .bundled = $0 { return "bundled" } else { return "on this Mac" } } ?? "none"))
        let events = self.events
        server = ServerSupervisor(.init(
            launch: {
                guard let kit else { return .failure(.noKit) }
                guard let bun = ServerRuntime.find(kit: kit, home: home) else { return .failure(.noRuntime) }
                let port = ServerSettings.read(state: state, environment: env).port
                return .success(ServerLaunch.make(kit: kit, bun: bun.path, state: state, helperEnvironment: env, home: home, port: port))
            },
            secret: { try? state.key() },
            log: { events?.write($0) },
            onPhase: { [weak self] p in
                Task { @MainActor in
                    guard let self else { return }
                    self.serverPhase = p
                    self.serverSettings = ServerSettings.read(state: state, environment: env)   // `setup` may record an address
                    self.refresh()
                    self.refreshConnect()
                    self.updatePairWatch()
                }
            }))
        if ServerSwitchSetting.isOn(defaults) {
            events?.write("server: on at the start (as it was last time)")
            let s = server
            Task { await s?.setWanted(true) }
        }
    }

    private func setServer(_ on: Bool, from source: String) {
        events?.write("settings: server \(on ? "on" : "off") (from the \(source))")
        ServerSwitchSetting.set(on, defaults)
        let s = server
        Task { await s?.setWanted(on) }
        refresh()
    }

    private func setPort(_ text: String) {
        guard let port = ServerSettings.port(from: text) else {
            settingsWindow?.view.refusePort(serverSettings.port)
            return
        }
        guard port != serverSettings.port else { refresh(); return }
        do { try ServerSettings.save(port: port, in: serverState) } catch {
            events?.write("settings: server port \(port) not saved: \(error.localizedDescription)"); return
        }
        events?.write("settings: server port \(port)")
        serverChanged()
    }

    private func setMode(_ mode: ServerMode) {
        guard mode != serverSettings.mode else { return }
        do { try ServerSettings.save(mode: mode, in: serverState) } catch {
            events?.write("settings: server mode \(mode.rawValue) not saved: \(error.localizedDescription)"); return
        }
        events?.write("settings: server mode \(mode.rawValue)")
        serverChanged()
    }

    /// A new port or mode: read again, and a running server is restarted with it.
    private func serverChanged() {
        serverSettings = ServerSettings.read(state: serverState, environment: ProcessInfo.processInfo.environment)
        pairing = (nil, nil, pairing.asked)
        let s = server
        Task { await s?.restart() }
        refresh()
        refreshConnect()
        updatePairWatch()
    }

    /// While the server runs in the network mode, a device that scans a pairing code asks and waits: look for those requests
    /// and ask the person (Allow or Deny). Otherwise nothing is looked at and every open question is taken away.
    private func updatePairWatch() {
        let want = serverPhase.isRunning && serverSettings.mode == .network
        let port = serverSettings.port
        if want, pairWatchPort == port, pairApprovals != nil { return }
        if let old = pairApprovals {
            pairApprovals = nil; pairWatchPort = nil
            Task { await old.stop() }
        }
        guard want else { return }
        let state = serverState, events = self.events
        let watch = PairApprovals(.init(
            fetch: { try await ServerPairing.requests(state: state, port: port) },
            answer: { id, allow in try await ServerPairing.answer(state: state, port: port, request: id, allow: allow) },
            show: { [weak self] r in await MainActor.run { self?.showPairQuestion(r) } },
            dismiss: { [weak self] id in await MainActor.run { self?.closePairQuestion(id) } },
            log: { events?.write($0) }))
        pairApprovals = watch
        pairWatchPort = port
        Task { await watch.start() }
    }

    private func showPairQuestion(_ r: PairRequest) {
        guard pairWindows[r.id] == nil else { return }
        let w = PairApprovalWindow(r)
        w.onAnswer = { [weak self] allow in
            guard let self else { return }
            self.pairWindows[r.id] = nil
            let watch = self.pairApprovals
            Task { await watch?.respond(to: r.id, allow: allow) }
        }
        pairWindows[r.id] = w
        w.open()
    }

    private func closePairQuestion(_ id: String) {
        guard let w = pairWindows.removeValue(forKey: id) else { return }
        w.dismiss()
    }

    private func openPage() {
        guard let url = URL(string: serverSettings.pageAddress) else { return }
        events?.write("server: web page opened")
        NSWorkspace.shared.open(url)
    }

    /// The access key to the clipboard: never shown, never logged.
    private func copyKey() {
        guard let key = try? serverState.key() else { events?.write("server: no access key to copy"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
        events?.write("server: access key copied to the clipboard")
    }

    private func openConnect() {
        if connectWindow == nil {
            let w = ConnectDeviceWindow()
            w.view.onOpenPage = { [unowned self] in self.openPage() }
            w.view.onCopyKey = { [unowned self] in self.copyKey() }
            w.view.onNewCode = { [unowned self] in self.askPairing() }
            w.onClose = { [unowned self] in
                self.connectWindow = nil
                self.pairingTimer?.invalidate(); self.pairingTimer = nil
                self.pairing = (nil, nil, self.pairing.asked)
            }
            connectWindow = w
            events?.write("server: connect a device opened")
        }
        pairing = (nil, nil, pairing.asked)
        refreshConnect()
        connectWindow?.open()
    }

    private func connectContent() -> ConnectDeviceContent {
        ConnectDeviceContent.make(mode: serverSettings.mode, running: serverPhase.isRunning, link: pairing.link, failure: pairing.failure)
    }

    /// The window's content; a code is asked for when one is needed.
    private func refreshConnect() {
        guard let w = connectWindow else { return }
        let c = connectContent()
        w.view.show(c)
        if c == .asking { askPairing() }
    }

    /// A one-time code from the running server. The code itself is never logged.
    private func askPairing() {
        pairing.asked += 1
        let n = pairing.asked, state = serverState, port = serverSettings.port
        pairing.link = nil; pairing.failure = nil
        pairingTimer?.invalidate(); pairingTimer = nil
        connectWindow?.view.show(.asking)
        Task {
            let result: Result<PairingLink, Error>
            do { result = .success(try await ServerPairing.link(state: state, port: port)) } catch { result = .failure(error) }
            await MainActor.run {
                guard n == self.pairing.asked, self.connectWindow != nil else { return }
                switch result {
                case .success(let link):
                    self.pairing.link = link
                    self.events?.write("server: pairing code shown (\(link.expiresIn) s)")
                    self.pairingTimer = Timer.scheduledTimer(withTimeInterval: Double(link.expiresIn), repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, n == self.pairing.asked else { return }
                            self.pairing.link = nil
                            self.pairing.failure = "That code has run out. Ask for a new one."
                            self.refreshConnect()
                        }
                    }
                case .failure(let e):
                    self.pairing.failure = PlainError.sentence(PlainError.message(e))
                    self.events?.write("server: no pairing code: \(self.pairing.failure ?? "")")
                }
                self.connectWindow?.view.show(self.connectContent())
            }
        }
    }

    private func tick() {
        ticks += 1
        let n = ticks
        // a slow look at the focus never holds up the reading: it runs on its own (and never two at once)
        Task { await client.followFocus() }
        Task {
            if n % 30 == 0 { await client.heartbeat(); await client.discoverThreads() }
            if n % 5 == 0 { await client.refreshNotes(); await client.poll(all: true) } else { await client.poll(all: false) }
        }
    }
}

/// The speech worker alone, until the process is killed; and the one place a worker is made, for both modes.
enum HeadlessWorker {
    static func say(_ line: String) {
        FileHandle.standardError.write(Data(("speech worker: " + line + "\n").utf8))
    }

    /// Clips through the shared Parakeet once it is loaded; voice jobs in the Mac's system voice (`SystemSpeech`).
    static func make(state: ServerStateFolder, parakeet: ParakeetTranscriber, shared: SharedTranscriber,
                     onState: @escaping @Sendable (SpeechWorker.State) -> Void,
                     onJob: @escaping @Sendable (String) -> Void) -> SpeechWorker {
        SpeechWorker(server: HTTPSpeechServer(state: state), transcriber: LoadedFirst(model: parakeet, lane: shared.forJobs),
                     voice: SystemSpeech(), onState: onState, onJob: onJob)
    }

    static func run(serverState: String?) -> Never {
        let state = ServerStateFolder.resolve(argument: serverState, setting: ServerStateFolder.savedSetting())
        say("server state folder \(state.folder.path), port \(state.port)")
        let parakeet = ParakeetTranscriber(download: false)
        let worker = make(state: state, parakeet: parakeet, shared: SharedTranscriber(parakeet),
                          onState: { say($0.words) }, onJob: { say($0) })
        Task.detached {
            await parakeet.prepare()
            switch await parakeet.state {
            case .ready: say("speech model ready")
            case .failed(let why): say("speech model not loaded: \(why)")
            default: break
            }
        }
        Task.detached { await worker.run() }
        dispatchMain()
    }
}

switch HelperCommandLine.parse(Array(CommandLine.arguments.dropFirst())) {
case .speechWorker(let folder):
    HeadlessWorker.run(serverState: folder)
case .indicatorPictures(let folder):
    let code = MainActor.assumeIsolated { IndicatorPictures.run(folder: folder) }
    exit(code)
case .microphoneProbe(let arguments):
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await MicrophoneProbe.run(arguments)) }
        app.run()
    }
case .microphoneHoldCallMode(let arguments):
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await MicrophoneHoldCallMode.run(arguments)) }
        app.run()
    }
case .voiceCutProbe(let arguments):
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await VoiceCutProbe.run(arguments)) }
        app.run()
    }
case .voiceRenderProbe(let arguments) where arguments.silent:
    // nothing is played and no window is made: the main queue alone runs it
    Task { @MainActor in exit(await VoiceRenderProbe.run(arguments)) }
    dispatchMain()
case .voiceRenderProbe(let arguments):
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in exit(await VoiceRenderProbe.run(arguments)) }
        app.run()
    }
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

#if DEBUG
import Foundation
import SwiftUI
import HerdrVoiceCore

/// Debug builds only (compiled out of release builds). Drives the interface from launch arguments so the
/// simulator, which cannot be tapped from the command line, can be put in each state and photographed:
///
///   -hv-reset                       wipe the app's saved settings and machines first
///   -hv-pubkey-out <file>           write this phone's PUBLIC key line to a file
///   -hv-script "<step>;<step>…"     steps are `name|arg|arg` (see `run`)
///   -hv-ready <file>                touch this file when the script has finished
///   -hv-log <file>                  append the app's own event log lines (keep-alive, speech, activity)
///   -hv-quiet-seconds <n>           quiet time in seconds instead of the Settings minutes
///   -hv-addprefill "<host:port>|<user>|<step>"   fill the Add a machine screen (step: address, hostkey, key)
///
/// None of this reads or writes a private key: the only key output is the public line.
@MainActor
enum DebugScript {
    static var args: [String] { ProcessInfo.processInfo.arguments }
    static func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func resetIfRequested() {
        guard args.contains("-hv-reset"), let id = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: id)
    }

    static var addPrefill: (address: String, user: String, step: String)? {
        guard let v = value("-hv-addprefill") else { return nil }
        let p = v.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return p.count == 3 ? (p[0], p[1], p[2]) : nil
    }

    /// Makes the first connection to a machine fail the way it does without local network access (B1).
    static var fakeLocalNetwork = false

    /// Fills the new session screen when it opens (`newsession` step).
    static var pendingNewSession: String?

    static var started = false
    static func runIfRequested() {
        guard !started else { return }
        started = true
        let model = AppModel.shared
        if let out = value("-hv-pubkey-out") {
            Task {
                for _ in 0..<50 where model.publicKeyLine.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
                do { try (model.publicKeyLine + "\n").write(toFile: out, atomically: false, encoding: .utf8) }
                catch { NSLog("HVDEBUG pubkey write failed: %@", "\(error)") }
            }
        }
        guard let script = value("-hv-script") else { return }
        Task { await run(script, model); if let r = value("-hv-ready") { try? "ready\n".write(toFile: r, atomically: true, encoding: .utf8) } }
    }

    static func markName(_ i: SentItem) -> String {
        switch i.state { case .sending: return "sending"; case .delivered: return "delivered"; case .waiting: return "waiting"; case .unsent: return "unsent"; case .failed: return "failed"; case .held: return "held"; case .entered: return "entered"; case .notSent: return "notsent" }
    }
    static func statusName(_ s: LinkStatus?) -> String {
        switch s { case .online?: return "online"; case .localNetwork?: return "localnetwork"; case .failed?: return "failed"; case .connecting?, nil: return "connecting"
        case .refused?: return "refused"; case .hostKeyChanged?: return "hostkey" }
    }
    static func kindName(_ n: TreeNode) -> String {
        switch n.kind { case .machine: return "machine"; case .space: return "space"; case .tab: return "tab"; case .thread: return "thread"; case .empty: return "empty" }
    }

    /// B3: twenty permission cards in a row, each appearing while the talk bar is in a different state. A UI test (`tools/uitest`)
    /// taps Allow and Deny; this waits for each card to appear and to be answered, and logs both.
    static func cardLoop(_ n: Int, _ model: AppModel) async {
        guard let id = model.openThread else { hvLog("cardloop: no thread is open"); return }
        let states = ["idle", "typing", "locked", "hearing", "notice", "transcript"]
        for i in 1...n {
            let st = states[(i - 1) % states.count]
            model.debugBarState(st)
            hvLog("cardloop \(i): talk bar \(st)")
            model.sendTyped("ask permission \(i)")
            await wait("card \(i)", seconds: 30) { model.thread(id)?.thread.permission != nil }
            hvLog("cardloop \(i): card shown, talk bar \(st)")
            await wait("card \(i) answered", seconds: 40) { model.thread(id)?.thread.permission == nil }
            hvLog("cardloop \(i): card \(model.thread(id)?.thread.permission == nil ? "answered" : "NOT ANSWERED")")
            model.debugBarState("idle")
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        hvLog("cardloop: done")
    }

    static func wait(_ what: String, seconds: Double = 25, _ cond: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !cond() && Date() < end { try? await Task.sleep(nanoseconds: 200_000_000) }
        if !cond() { NSLog("HVDEBUG timed out waiting for %@", what) }
    }

    static func run(_ script: String, _ model: AppModel) async {
        let nav = Nav.shared
        for raw in script.split(separator: ";").map(String.init) {
            let p = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            NSLog("HVDEBUG step %@", raw)
            switch p[0] {
            case "words": SpeechStub.words = p[1]            // what the stubbed transcriber "hears"
            case "stubsilent": SpeechStub.silent = p[1] == "on"
            case "phrase": model.yesPhrase = p.count > 1 ? p[1] : ""   // the "Saying yes" setting
            case "guard": model.phantomGuard = p[1] == "on"
            case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(p[1]) ?? 1) * 1e9))
            case "add":
                let host = p[1], port = Int(p[2]) ?? 22
                if !model.machines.contains(where: { $0.host == host && $0.port == port }) {
                    let key = ((try? String(contentsOfFile: p[4], encoding: .utf8)) ?? "").split(separator: " ").prefix(2).joined(separator: " ")
                    model.addMachine(SavedMachine(id: UUID().uuidString, name: p.count > 5 ? p[5] : "example-host", host: host, port: port, user: p[3], hostKeys: [key]))
                }
            case "fakelocalnet": fakeLocalNetwork = p[1] == "on"
            case "keep": model.keep = Int(p[1]) ?? 50
            case "pasteimage": model.debugPaste()
            case "pastesend": if let img = UIPasteboard.general.image { model.sendPasted(img, caption: p.count > 1 ? p[1] : "") }
            case "viewpicture":
                if let id = model.openThread, let l = model.lines(id).last(where: { $0.file != nil }), let m = model.thread(id)?.machineId, let f = l.file,
                   let img = await model.picture(machineId: m, path: f) { model.viewing = ViewedPicture(image: img, name: (f as NSString).lastPathComponent) }
            case "closepicture": model.viewing = nil
            case "stop": if let id = model.openThread { model.stopTurn(id) }
            case "sendnow": if let id = model.openThread, let it = model.pendingItems(id).first(where: { $0.state == .waiting }) ?? model.outbox.last(where: { $0.thread == id && $0.state == .waiting }) { model.sendNow(it.id) }
            case "submit": if let it = model.outbox.last(where: { $0.state == .unsent }) { model.submitUnsent(it.id) }
            case "lookbox": if let id = model.openThread { await model.lookAtInputBox(id) }
            case "retrysend": if let it = model.outbox.last(where: { if case .failed = $0.state { return true }; return false }) { model.retrySend(it.id) }
            case "untilmark":   // wait until the newest message of the open thread has this mark: sending, delivered, waiting, failed
                await wait("a \(p[1]) mark") { model.openThread.flatMap { id in model.outbox.last(where: { $0.thread == id }) }.map { Self.markName($0) == p[1] } ?? false }
            case "untilcard": await wait("a permission card") { model.openThread.flatMap { model.thread($0)?.thread.permission } != nil }
            case "untilnocard": await wait("no permission card") { model.openThread.flatMap { model.thread($0)?.thread.permission } == nil }
            case "untilonline": await wait("every machine online", seconds: 40) { !model.machines.isEmpty && model.machines.allSatisfy { model.status[$0.id] == .online } }
            case "untilstatus":   // wait until the machine with this name has this status (online, failed, localnetwork)
                await wait("status \(p[2]) of \(p[1])", seconds: 40) { model.machines.first { $0.name == p[1] }.map { Self.statusName(model.status[$0.id]) == p[2] } ?? false }
            case "untilturntext": await wait("a turn text") { model.openThread.flatMap { model.turnTexts[$0] }?.isEmpty == false }
            case "foldnode":    // foldnode|machine|<name>, foldnode|space|<name>, foldnode|tab|<name>
                let nodes = HierarchyTree.nodes(machines: model.machines, rows: model.rows, folded: [])
                if let n = nodes.first(where: { $0.title == p[2] && Self.kindName($0) == p[1] }) { model.toggleFold(n.id) }
            case "bar": model.debugBarState(p[1])
            case "cardloop": await cardLoop(Int(p[1]) ?? 20, model)
            case "online": await wait("a machine online") { model.status.values.contains(.online) }
            case "threads": await wait("threads") { model.rows.count >= (Int(p[1]) ?? 1) }
            case "view": model.listMode = ThreadListMode(rawValue: p[1]) ?? .status
            case "open":
                await wait("thread \(p[1])") { model.rows.contains { $0.name.contains(p[1]) } }
                if let r = model.rows.first(where: { $0.name.contains(p[1]) }) { nav.sheet = nil; nav.path = [r.id] }
            case "back": nav.path = []
            // the client mode (ClientModel)
            case "mode": ModeSwitch.set(AppMode(rawValue: p[1]) ?? .standalone)
            case "pair": ClientModel.shared.pair(p[1])
            case "untilpaired": await wait("paired and online", seconds: 60) { ClientModel.shared.server != nil && ClientModel.shared.online }
            case "copen":
                let c = ClientModel.shared
                await wait("session \(p[1])") { c.sessions.contains { $0.displayName.contains(p[1]) } }
                if let s = c.sessions.first(where: { $0.displayName.contains(p[1]) }) {
                    c.path = [s.address]
                    await wait("the thread open") { c.openThread == s.address && !c.lines.isEmpty }
                }
            case "cback": ClientModel.shared.path = []
            case "ctype": ClientModel.shared.sendTyped(p[1])
            case "untilline": await wait("a line with \(p[1])", seconds: 30) { ClientModel.shared.lines.contains { $0.text.contains(p[1]) } }
            case "untilask": await wait("a permission request", seconds: 30) { ClientModel.shared.ask != nil }
            case "callow": ClientModel.shared.answer(allow: true)
            case "chold": ClientModel.shared.talkDown()
            case "crelease": ClientModel.shared.talkUp()
            case "csettings": ClientModel.shared.showSettings = true
            case "type": model.sendTyped(p[1])
            case "voice": await model.debugVoiceSend(p[1])
            case "hold": model.talkTouchBegan()                       // a finger goes down on the talk button
            case "release": model.talkTouchEnded(distance: 0)         // and is lifted again (a hold sends, a tap locks)
            case "slide": model.talkTouchEnded(distance: 200)         // lifted far from the button: cancel
            case "canceltouch": model.talkTouchLost("the touch was cancelled")   // the system took the touch
            case "holdnofinger": model.holdBegan()                    // a hold that nobody holds (the watchdog must end it)
            case "lock": model.lockRecording()
            case "sendlock": model.finishRecording()
            case "cancel": model.cancelRecording()
            case "scene": if p[1] == "inactive" { model.sceneInactive() } else { model.sceneChanged(background: p[1] == "background") }
            case "mute": model.setMuted(p[1] == "on")
            case "announcements": model.announcements = p[1] == "on"
            case "untilstretch": await wait("stretch \(p[1]) to start") { model.speakingStretch >= (Int(p[1]) ?? 1) }
            case "chinese": model.chineseVoiceId = p[1].isEmpty ? nil : p[1]   // chinese|<voice identifier>: chooses that voice ("" = back to the start choice)
            case "english": hvLog("english: always follows the iPhone setting; nothing to choose")   // english|<anything>: a no-op, kept so older step files still run
            case "englishvoices": for v in EnglishVoices.list(Speaker.installedVoices()) { hvLog("english voice: \(v.name) | \(v.kind) | \(v.qualityName) | \(v.id)") }; hvLog("english voice in use: the iPhone setting (voice left to iOS)")
            case "chinesevoices": for v in ChineseVoices.list(Speaker.installedVoices()) { hvLog("chinese voice: \(v.name) | \(v.kind) | \(v.qualityName) | \(v.id)") }; hvLog("chinese voice in use: \(model.effectiveChineseVoice.map { "\($0.name) \($0.id)" } ?? "none")")
            case "playsample": if p[1] == "english" { model.playEnglishSample() } else if let v = ChineseVoices.list(Speaker.installedVoices()).first(where: { $0.id == p[1] }) { model.playSample(v) }   // playsample|english, or playsample|<Chinese voice identifier>
            case "playsample-chinese-only": if let v = ChineseVoices.list(Speaker.installedVoices()).first(where: { $0.id == p[1] }) { model.playSample(v) }
            case "nochinese": SpeechStub.noChineseVoice = p[1] == "on"; model.objectWillChange.send()   // pretend the phone has no Chinese voice
            case "wordsecs": SpeechStub.wordSeconds = Double(p[1]) ?? 0.18   // how long the stub voice takes per word
            case "tapbanner": model.openAnnouncement()
            case "unheard":   // unheard|<name>: logs the count the thread list shows for that thread
                if let r = model.rows.first(where: { $0.name.contains(p[1]) }) { hvLog("unheard: \(p[1]) shows \(r.unheard)") }
            case "showerror":   // showerror|keychain|plain: the banner an error of that kind would give
                struct NoWords: Error {}
                let e: Error = p[1] == "plain" ? NoWords() : KeyStoreError.keychain(-25300)
                model.flash("Could not delete: \(plain(e))", seconds: 20)
            case "markheard":
                if let r = model.rows.first(where: { $0.name.contains(p[1]) }) { model.markAllHeard(r.id) }
            case "untilspeak": // wait until the log shows the voice has finished (no line playing)
                await wait("the voice to finish") { !model.speaking }
            case "photo": model.sendPhoto(model.debugPhotoData, caption: p.count > 1 ? p[1] : "")
            case "allow": model.answerPermission(allow: true)
            case "deny": model.answerPermission(allow: false)
            case "until":
                await wait("a line with \(p[1])") { model.openThread.map { id in model.lines(id).contains { $0.words.contains(p[1]) } } ?? false }
            case "untilstate":
                await wait("state \(p[1])") { model.openThread.flatMap { model.thread($0)?.thread.state } == p[1] }
            case "screen": if let id = model.openThread { nav.sheet = .screen(id) }
            case "newsession":   // newsession[|<folder>|<name>|<first message>|<placement: none|space|tab:<id>>]
                pendingNewSession = p.dropFirst().joined(separator: "|"); nav.path = []; nav.sheet = .newSession
            case "startsession":   // startsession|<name>|<first message>[|<placement>]: what Start does, with the program found first
                if let mid = model.machines.first?.id, let vm = model.machineVM(mid), let prog = (try? await vm.programs())?.first {
                    let place: Placement = p.count > 3 && p[3] == "space" ? .newSpace : (p.count > 3 && p[3].hasPrefix("tab:") ? .newTab(spaceId: String(p[3].dropFirst(4))) : .none)
                    if let tid = try? await model.startSession(machineId: mid, program: prog, folder: "~", name: p[1], firstMessage: p.count > 2 ? p[2] : "", placement: place) {
                        nav.sheet = nil; nav.path = [tid]
                    }
                }
            case "untilstarting": await wait("a starting thread") { model.rows.contains { $0.state == "starting" } }
            case "untilquestion": await wait("a question card") { model.openThread.flatMap { model.startScreens[$0] }.map { if case .question = $0 { return true } else { return false } } ?? false }
            case "choose":   // choose|<n>: taps choice n (from 1) of the open thread's question
                if let id = model.openThread { model.answerQuestion(id, choose: (Int(p[1]) ?? 1) - 1) }
            case "untilidle": await wait("an ordinary idle thread") { model.openThread.flatMap { model.thread($0)?.thread }.map { !$0.starting && $0.state == "idle" } ?? false }
            case "endsession": if let id = model.openThread { await model.endSession(id) }
            case "tour": await { if let mid = model.machines.first?.id { _ = await model.startTour(machineId: mid) } }()
            case "settings": nav.settingsScrollTo = p.count > 1 ? p[1] : nil; nav.sheet = .settings
            case "addmachine": nav.sheet = .addMachine
            case "handoff": nav.sheet = .handoff(sample: true)
            case "closesheet": nav.sheet = nil
            case "delete": if let id = model.openThread { nav.path = []; await model.deleteThread(id) }
            case "hush": model.hush()
            case "tapline":
                if let id = model.openThread, let l = model.lines(id).last(where: { $0.words.contains(p[1]) }) { model.replay(l, in: id) }
            case "bg": model.sceneChanged(background: true)   // the speech rule as if the screen had gone away
            case "fg": model.sceneChanged(background: false)
            case "live": model.activityAction(ActivityAction(rawValue: p[1]) ?? .stop) // a button on the Live Activity
            case "activity":   // activity|<hush|stop|none>|<allow>: push this exact state to the activity
                let f = Set(p.dropFirst())
                model.debugActivity = f.contains("clear") ? nil : ThreadActivityAttributes.ContentState(
                    state: f.contains("allow") ? "blocked" : "working",
                    permission: f.contains("allow") ? "approve Bash: ls" : nil,
                    answersOnLockScreen: f.contains("allow"), answersInIsland: f.contains("allow"), answering: f.contains("answering"),
                    speaking: f.contains("hush"), paused: false,
                    extra: f.contains("hush") ? "hush" : (f.contains("stop") ? "stop" : ""), openURL: "")
                model.syncActivity()
            case "url": model.handleURL(URL(string: p[1])!)
            case "notifyscan": model.notifyScan()
            case "explained": Store.notifyExplained = true   // skip the explanation alert in a scripted run
            case "allownotify": model.allowNotifications()
            case "notify": switch p[1] { case "permission": model.notifyPermission = p[2] == "on"; default: model.notifyAnnouncement = p[2] == "on" }
            case "settingsscroll": nav.settingsScrollTo = p[1]
            case "headset": model.headsetButton = p[1] == "on"   // headset|on|off: the setting
            case "micengine": model.debugMicEngine(fail: p[1] == "ok" ? nil : (p.count > 2 ? p[2] : "refused by a debug step"))   // micengine|ok  or  micengine|fail|<the system's error>
            case "callstub": model.debugCall(mode: p[1])   // callstub|ok|refuse|noAudio|endsByItself: how the stand-in call framework behaves
            case "hangup": model.debugHangUp()             // the person presses the headset's button during a call
            case "button":   // button|play|pause|toggle|next|previous: a headset command (next, the double press, is the one that starts a recording, or skips the line being read), through the same function a real press reaches
                let kind: HeadsetCommand = ["play": .play, "pause": .pause, "toggle": .toggle, "next": .nextTrack, "previous": .previousTrack][p[1]] ?? .toggle
                model.headsetCommand(kind)
            case "interrupt": model.debugInterrupt()
            case "onepress": model.onePressStarts = p[1] == "on"   // onepress|on|off: the setting "one press starts a recording"
            case "headsetname": model.headsetName = p[1] == "on"   // headsetname|on|off: the name at a press
            case "silence": model.silenceSeconds = Int(p[1]) ?? 20   // silence|10|20|30|60|0: the setting
            case "silencesends": model.silenceSends = p[1] == "on"
            case "silencesecs": model.debugSilenceSeconds = p[1] == "off" ? nil : Double(p[1])   // silencesecs|3: a silence of 3 s ends it (instead of the setting)
            case "capsecs": model.debugCapSeconds = p[1] == "off" ? nil : Double(p[1])           // capsecs|6: the cap is 6 s (instead of five minutes)
            case "speechsecs": SpeechStub.speechSeconds = p[1] == "off" ? nil : Double(p[1])     // speechsecs|2: the stub recorder speaks 2 s, then is silent
            case "noise": SpeechStub.noiseAfterSpeech = p[1] == "on"           // noise|on: after its speech the stub recorder hears steady room noise, not silence
            case "noisehears": SpeechStub.noiseHears = p.count > 1 ? p[1] : ""   // noisehears|thank you: what the stub's check hears in that noise (empty = nothing)
            case "checksecs": SpeechStub.checkSeconds = Double(p[1]) ?? 0.05     // checksecs|3: a check takes 3 s (slower than its bound: no words)
            case "checkfail": SpeechStub.checkFails = p.count > 1 && p[1] != "off" ? p[1] : nil   // checkfail|text or off: the stub's check fails
            case "stopphrase": model.stopPhrase = p.count > 1 ? p[1] : ""   // the setting that stops the agent
            case "star": if let r = model.rows.first(where: { $0.name.contains(p[1]) }) { model.toggleFavourite(r.id) }   // star|<name>: set or take off a star
            case "favourites": hvLog("favourites: \(model.favourites.count) starred, speaking thread is \(model.speakingThread.flatMap { id in model.rows.first { $0.id == id }?.name } ?? "none")")
            case "sendheld": if let it = model.outbox.last(where: { $0.state == .held }) { model.sendHeld(it.id) }
            case "headsetstate": model.debugHeadsetState()
            case "micfault": SpeechStub.raiseInStart = p[1] == "on"   // the recorder's start raises an Objective-C exception
            case "speaker": model.setPin(thisDevice: p.count > 1 ? p[1] == "pin" : true)
            case "notifyhop":   // the hop a tap on a notification takes, called from a background queue as the system may call it
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        let caller = Thread.isMainThread ? "the main thread" : "a background queue"
                        Notifier.onMain({ hvLog("notify hop: the tap's work ran on the main thread: \(Thread.isMainThread ? "yes" : "no")") }) {
                            hvLog("notify hop: called from \(caller); the completion ran on the main thread: \(Thread.isMainThread ? "yes" : "no")")
                            done.resume()
                        }
                    }
                }
            case "turntext": model.debugTurnText(lines: Int(p[1]) ?? 12)   // turntext|<lines>: a written text arrives under the last agent line
            case "draftlen":   // draftlen|<name>: logs the length of that thread's draft (never its words)
                if let r = model.rows.first(where: { $0.name.contains(p[1]) }) { hvLog("draft: \(p[1]) holds \(model.draft(r.id).count) chars") }
            case "cuewordshang": SpeechStub.cueWordsNeverEnd = p[1] == "on"   // cuewordshang|on: the cue's words never say they are over
            case "idlespeaker": model.idleSilenceOnSpeaker = p[1] == "on"     // idlespeaker|on|off: the setting "keep idle silence off the headset"
            default: NSLog("HVDEBUG unknown step %@", raw)
            }
        }
    }
}
#endif

import SwiftUI
import HerdrVoiceCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    @Environment(\.dismiss) private var dismiss

    private let keepChoices = [Retention.none, 10, 25, 50, 100, 200, 0]
    private let dayChoices = [1, 3, 7, 30, 0]
    private let quietChoices = [5, 15, 30, 60, 0]
    @State private var yesDraft: String?
    @State private var yesProblem: String?
    @State private var stopDraft: String?
    @State private var stopProblem: String?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    ModeSection()
                    machines
                    tour
                    voice
                    keeping
                    yes
                    stopPhraseSection
                    notifications
                    headsetSection
                    device
                    keySection
                }
                .onAppear {
                    // the id sits on a section's first row; the anchor leaves room above it for the section's heading, which
                    // would otherwise be under the title bar
                    if let to = nav.settingsScrollTo {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { proxy.scrollTo(to, anchor: UnitPoint(x: 0.5, y: 0.08)) }
                    }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var machines: some View {
        Section {
            ForEach(model.machines) { m in
                NavigationLink { MachineDetail(machineId: m.id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Circle().fill(color(m.id)).frame(width: 9, height: 9)
                            Text(m.name).font(.body)
                        }
                        Text(statusText(m)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            Button { nav.sheet = nil; Task { try? await Task.sleep(nanoseconds: 400_000_000); nav.sheet = .addMachine } } label: { Label("Add a machine", systemImage: "plus") }
            if model.status.values.contains(.online) {
                Button { nav.sheet = nil; Task { try? await Task.sleep(nanoseconds: 400_000_000); nav.sheet = .handoff(sample: false) } } label: {
                    Label("Add the other machines through a connected one", systemImage: "rectangle.connected.to.line.below")
                }
            }
        } header: { Text("Machines") }
    }

    private func color(_ id: String) -> Color {
        switch model.status[id] ?? .connecting {
        case .online: return .green
        case .connecting: return .orange
        default: return .red
        }
    }
    private func statusText(_ m: SavedMachine) -> String {
        switch model.status[m.id] ?? .connecting {
        case .online: return "\(m.address) · connected"
        case .connecting: return "\(m.address) · connecting…"
        case .refused: return "\(m.address) · does not accept this phone's key"
        case .hostKeyChanged: return "\(m.address) · host key changed"
        case .localNetwork: return "\(m.address) · waiting for local network access"
        case .failed(let w): return "\(m.address) · \(w)"
        }
    }

    private var voice: some View {
        Section {
            Toggle("Mute", isOn: Binding(get: { model.muted }, set: { model.setMuted($0) }))
            Toggle("Read announcements aloud", isOn: $model.announcements)
            NavigationLink { VoicesView() } label: {
                HStack {
                    Text("Voices")
                    Spacer(minLength: 0)
                    Text("iPhone setting").foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("voices-row")
        } header: { Text("Voice") } footer: {
            Text("English in a reply is read in the voice chosen in the iPhone's own Read & Speak settings. Chinese is read with the Chinese voice chosen under Voices. Only the thread you opened last speaks, and it keeps speaking when you go back to the list; what other threads say waits as unheard and plays when you open them. Mute silences everything and leaves new lines unheard. An announcement, which an agent uses to be heard wherever you are, is read in any thread with the session's name first; it waits as unheard while muted or with the switch off.")
        }
    }

    private var keeping: some View {
        Section {
            Picker("Messages kept per thread", selection: $model.keep) {
                ForEach(keepChoices, id: \.self) { Text($0 == Retention.none ? "None" : ($0 == 0 ? "No limit" : "\($0)")).tag($0) }
            }
            Picker("Days kept", selection: $model.days) {
                ForEach(dayChoices, id: \.self) { Text($0 == 0 ? "No limit" : "\($0) day\($0 == 1 ? "" : "s")").tag($0) }
            }
            Picker("Let go after quiet for", selection: $model.quietMinutes) {
                ForEach(quietChoices, id: \.self) { Text($0 == 0 ? "Never" : "\($0) minutes").tag($0) }
            }
        } header: { Text("Keeping") } footer: {
            Text("Messages are kept on each machine and shared by every device. None deletes a line from the machine as soon as it has been heard, so a thread holds only what is still unheard; the thread you have open keeps showing what it already loaded. The quiet time is how long the app stays alive in the background with a thread open and nothing said by either side. After that, new lines wait as unheard until you open the app.")
        }
    }

    @State private var tourProblem: String?
    @State private var tourStarting = false

    /// The guided tour. It starts a session on a connected machine (in its home folder, in the program's ordinary
    /// permission mode) whose first message tells the agent to read the script installed beside the speak command and begin.
    private var tour: some View {
        let online = model.machines.filter { model.status[$0.id] == .online }
        return Section {
            Group {
            if online.count > 1 {
                Menu {
                    ForEach(online) { m in Button(m.name) { startTour(m.id) } }
                } label: { tourLabel }.disabled(tourStarting).accessibilityIdentifier("take-the-tour")
            } else {
                Button { if let m = online.first { startTour(m.id) } } label: { tourLabel }
                    .disabled(online.isEmpty || tourStarting).accessibilityIdentifier("take-the-tour")
            }
            }.id("tour")
            if let tourProblem { Label(tourProblem, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red) }
        } header: { Text("Guided tour") } footer: {
            Text(online.isEmpty ? "Connect a machine first. The tour is a session on one of your machines." :
                 "Starts a session whose agent walks you through the app by voice, one step at a time, from a script this app puts on the machine. It runs in the agent program's ordinary permission mode.")
        }
    }

    private var tourLabel: some View {
        HStack {
            Label(tourStarting ? "Starting the tour…" : "Take the tour", systemImage: "graduationcap")
            Spacer(minLength: 0)
            if tourStarting { ProgressView() }
        }
    }

    private func startTour(_ machineId: String) {
        tourStarting = true; tourProblem = nil
        Task {
            tourProblem = await model.startTour(machineId: machineId)
            tourStarting = false
        }
    }

    private var yes: some View {
        Section {
            HStack {
                Text("Phrase for yes").id("yes")
                TextField("Oscar Kilo", text: Binding(get: { yesDraft ?? model.yesPhrase }, set: { new in
                    let t = String(new.prefix(VoiceGuard.maxPhraseLength))
                    yesDraft = t
                    yesProblem = model.trySetYesPhrase(t)   // refused while it is the phrase that stops the agent or shares a word with it
                }))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier("yesPhrase")
            }
            if let p = yesProblem { Text(p).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("yes-problem") }
            Toggle("Drop phantom voice messages", isOn: $model.phantomGuard)
        } header: { Text("Saying yes") } footer: {
            Text("Agents are told that only this phrase counts as approval (up to \(VoiceGuard.maxPhraseLength) letters; empty means \u{201C}\(VoiceGuard.defaultPhrase)\u{201D}). It is recognised whatever the capitals, punctuation or spacing, and sent as written here. Changing it tells each thread again on your next message to it. Speech-to-text can invent \u{201C}thank you\u{201D} or \u{201C}yeah\u{201D} from silence. With the switch on, a spoken message that is near silent, or is only such a phrase, is not sent; you see what was heard. Typed messages are never dropped. The machine tidies a spoken message before the agent gets it: sounds that are never words (um, uh, er, erm) go, and a word said twice in a row is kept once.")
        }
    }

    /// The phrase that stops the agent: a setting like the phrase for yes, and never the same as it.
    private var stopPhraseSection: some View {
        Section {
            HStack {
                Text("Phrase that stops the agent").id("stopphrase")
                TextField(StopPhrase.defaultPhrase, text: Binding(get: { stopDraft ?? model.stopPhrase }, set: { new in
                    let t = String(new.prefix(VoiceGuard.maxPhraseLength))
                    stopDraft = t
                    stopProblem = model.trySetStopPhrase(t)   // refused while it is the phrase for yes or shares a word with it
                }))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier("stopPhrase")
            }
            if let p = stopProblem {
                Text(p).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("stop-problem")
            } else if let c = model.stopPhraseConflict {
                Text("Not used now. " + c.message(yes: model.yesPhraseInUse, stop: StopPhrase.resolve(model.stopPhrase), forStop: true))
                    .font(.footnote).foregroundStyle(.red).accessibilityIdentifier("stop-inactive")
            }
        } header: { Text("Stopping the agent") } footer: {
            Text("Say only this phrase, as a whole voice message, and the agent\u{2019}s current turn is stopped instead of anything being sent. Said inside a longer message the words are ordinary words. It is matched by sound, more loosely than the phrase for yes (a word may be one sound off), and a few spoken words say that the agent was stopped, or that it was not working. It may not be the phrase for yes or share a word with it (empty means \u{201C}\(StopPhrase.defaultPhrase)\u{201D}).")
        }
    }

    private var notifications: some View {
        Section {
            Toggle("An agent asks for permission", isOn: $model.notifyPermission).accessibilityIdentifier("notify-permission").id("notifications")
            Toggle("An announcement arrives", isOn: $model.notifyAnnouncement).accessibilityIdentifier("notify-announcement")
            switch model.notificationStatus {
            case .authorized, .provisional, .ephemeral:
                EmptyView()
            case .denied:
                Button("Notifications are off for this app in iOS Settings. Open Settings") {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }.font(.footnote)
            default:
                Button("Allow notifications") { model.allowNotifications() }.accessibilityIdentifier("allow-notifications")
            }
        } header: { Text("Notifications") } footer: {
            Text("While the app is awake in the background it raises a notification itself, for any thread: one per event, never one per line, and none for the thread you are looking at. A tap opens that thread. There is no server and no push: once the app has let go after the quiet time, nothing arrives until you open it again.")
        }
    }

    private var headsetSection: some View {
        Section {
            Toggle("Talk from the headset button", isOn: $model.headsetButton).accessibilityIdentifier("headset-button").id("headset")
            if model.headsetButton {
                Toggle("Say the session\u{2019}s name at a press", isOn: $model.headsetName).accessibilityIdentifier("headset-name")
                Picker("A long silence ends the recording", selection: $model.silenceSeconds) {
                    ForEach(SilenceRule.choices, id: \.self) { Text(SilenceRule.title($0)).tag($0) }
                }.accessibilityIdentifier("headset-silence")
                Picker("After a long silence", selection: $model.silenceSends) {
                    Text("Keep it, not sent").tag(false)
                    Text("Send it").tag(true)
                }.accessibilityIdentifier("headset-silence-sends")
                Toggle("Keep idle silence off the headset", isOn: $model.idleSilenceOnSpeaker).accessibilityIdentifier("headset-idle-speaker")
                Toggle("One press starts a recording", isOn: $model.onePressStarts).accessibilityIdentifier("headset-one-press")
            }
        } header: { Text("Headset button") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Next track (two quick presses on most headsets) starts a recording to the speaking thread, also while a line is read aloud (the line waits, and goes on if you cancel). Hanging up (one press during the call) sends the recording. Previous track (three quick presses, or a hold where the headset lets you set that) moves to the next starred thread. While a line is read aloud, it stops the reading and drops the lines still waiting in the speaking thread; the thread stays, and your next message to it tells the agent what you did not hear. Unless \u{201C}One press starts a recording\u{201D} is on, one press alone does nothing else, also while a line is read, because headsets and cars send play and pause by themselves. Price: while this is on and a thread is speaking, other apps\u{2019} audio is stopped and the lock screen shows this app as the player.")
                if model.headsetButton {
                    Text("It records with the headset\u{2019}s microphone, as a call. Price: while you record, a call shows on the screen. The next press hangs up; the message then waits two seconds, and any press in that time cancels it.")
                    Text("One press starts a recording: off, next track starts a recording. On, one press starts it (also while a line is read) and the next press sends it. Turn it off where something else sends play and pause by itself, such as a car.")
                    Text("The session\u{2019}s name tells you where the message will go. Off, you hear the tone alone.")
                    Text("A long silence ends a recording the headset button started, by itself, after the time you choose in which the phone heard no words (noise alone, such as children playing, is not words; every few seconds the phone listens to the last stretch to tell, and none lasts longer than five minutes). Kept means the thread shows what was heard, marked as not sent, with a button that sends it; a recording in which nothing was said is dropped either way.")
                    Text("Keep idle silence off the headset: while the app only waits, the silent sound that keeps it awake plays on the phone\u{2019}s own speaker, where nobody hears it. This stops a headset that is connected to two devices from sending play and pause by itself. Lines, tones and short spoken notes still play on the headset. Turn it off if sound misbehaves.")
                    Text("Star threads, with the star in the list or in the thread. While nothing is read or recorded, previous track (three quick presses) moves to the next starred thread and says its name.")
                }
            }
        }
    }

    private var device: some View {
        Section {
            TextField("Name", text: $model.deviceName).autocorrectionDisabled()
        } header: { Text("This device") } footer: {
            Text("Other devices see this name when they show who is speaking.")
        }
    }

    private var keySection: some View {
        Section {
            KeyCard()
        } header: { Text("This phone's key") } footer: {
            Text("It was made on this phone and cannot be exported. If this phone is lost, remove this one line from ~/.ssh/authorized_keys on each machine you added it to. Deleting the app deletes the key.")
        }
    }
}

struct MachineDetail: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let machineId: String
    @State private var address = ""
    @State private var port = ""
    @State private var user = ""
    @State private var confirmRemove = false
    @State private var loaded = false

    var body: some View {
        let m = model.machine(machineId)
        Form {
            if let m {
                Section {
                    TextField("Address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Port", text: $port).keyboardType(.numberPad)
                    TextField("Account", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save and reconnect") {
                        model.updateMachine(machineId) { $0.host = address.trimmingCharacters(in: .whitespaces); $0.port = Int(port) ?? 22; $0.user = user.trimmingCharacters(in: .whitespaces) }
                        model.retry(machineId)
                    }
                } header: { Text("Address") } footer: {
                    if !m.altHosts.isEmpty { Text("Also tried: \(m.altHosts.joined(separator: ", "))") }
                }
                Section {
                    switch model.status[machineId] ?? .connecting {
                    case .online: Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .connecting: Label("Connecting…", systemImage: "arrow.triangle.2.circlepath")
                    case .refused:
                        Label("The machine does not accept this phone's key. Add the key from Settings to \(m.address)'s ~/.ssh/authorized_keys.", systemImage: "key").foregroundStyle(.red)
                        Button("Try again") { model.retry(machineId) }
                    case .hostKeyChanged(let fp, _):
                        VStack(alignment: .leading, spacing: 8) {
                            Label("The host key has changed", systemImage: "exclamationmark.shield.fill").foregroundStyle(.red).font(.headline)
                            Text("This machine now presents \(fp), not the key you accepted. That is expected if its operating system was reinstalled. If you did not expect it, someone else may be answering at this address.")
                                .font(.subheadline)
                        }
                        Button("I expected this: trust the new key", role: .destructive) { model.acceptNewHostKey(machineId) }
                    case .localNetwork:
                        LocalNetworkCard(names: [], onRetry: { model.retry(machineId) })
                    case .failed(let w):
                        Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Button("Try again") { model.retry(machineId) }
                    }
                } header: { Text("Status") }
                Section {
                    ForEach(m.hostKeys, id: \.self) { k in
                        Text(OpenSSHKeyFormat.fingerprint(ofLine: k) ?? k).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    }
                } header: { Text("Pinned host keys") }
                Section {
                    Button("Remove this machine from the phone", role: .destructive) { confirmRemove = true }
                } footer: { Text("This does not remove the phone's key from the machine's authorized_keys.") }
            }
        }
        .navigationTitle(m?.name ?? "Machine").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded, let m else { return }
            address = m.host; port = String(m.port); user = m.user; loaded = true
        }
        .confirmationDialog("Remove this machine?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { model.removeMachine(machineId); dismiss() }
        }
    }
}

import SwiftUI
import VisionKit
import HerdrVoiceCore

// The screens of the client mode (`ClientModel`): the server's agents, a thread, pairing and the mode's settings.

struct ClientRootView: View {
    @EnvironmentObject var nav: Nav
    @ObservedObject var client = ClientModel.shared
    @State private var showPairing = false

    var body: some View {
        NavigationStack(path: $client.path) {
            Group {
                if client.server == nil { ClientWelcome(pair: { showPairing = true }) } else { ClientThreadList() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { client.showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: String.self) { ClientThreadView(address: $0) }
        }
        .overlay(alignment: .top) {
            if let b = client.banner {
                ClientBanner(item: b, name: client.session(b.address)?.displayName ?? b.address) {
                    client.banner = nil
                    client.path = [b.address]
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: client.banner?.id)
        .sheet(isPresented: $client.showSettings) { ClientSettingsView() }
        .sheet(isPresented: $showPairing) { PairingView() }
    }
}

private struct ClientWelcome: View {
    var pair: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "waveform")
                    .font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 72, height: 72).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
                    .padding(.top, 24)
                Text("Herdr Voice").font(.largeTitle.bold())
                Text("Pair this phone with a herdr-voice server. On the Mac, choose Connect a Device… in the Herdr Voice menu: it shows a code to scan. The Mac then asks you to allow this phone.")
                    .font(.body).foregroundStyle(.secondary)
                Button(action: pair) { Text("Pair with a server") }.buttonStyle(FilledCapsule())
                Text("To talk to your machines over SSH instead, choose “By itself” in Settings.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.bottom, 32)
        }
        .background(Theme.page)
    }
}

private struct ClientBanner: View {
    let item: ServerStreamItem
    let name: String
    var open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "megaphone.fill").foregroundStyle(Color.accentColor).padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(item.text).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { ClientModel.shared.banner = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(IconPress()).accessibilityLabel("Dismiss")
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.horizontal, 12).padding(.top, 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Announcement from \(name): \(item.text)")
    }
}

struct ClientThreadList: View {
    @ObservedObject var client = ClientModel.shared

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Circle().fill(client.online ? Color(.systemGreen) : Color(.systemOrange)).frame(width: 8, height: 8)
                    Text(client.status).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if client.online && client.sessions.isEmpty {
                Text("No agents are running on the server's machine.").foregroundStyle(.secondary)
            }
            ForEach(machines, id: \.self) { m in
                Section(m.isEmpty ? "This machine" : m) {
                    ForEach(client.sessions.filter { $0.machine == m }, id: \.address) { s in
                        NavigationLink(value: s.address) { ClientSessionRow(session: s) }
                    }
                }
            }
        }
        .navigationTitle("Agents")
    }

    private var machines: [String] {
        var seen: [String] = []
        for s in client.sessions where !seen.contains(s.machine) { seen.append(s.machine) }
        return seen
    }
}

private struct ClientSessionRow: View {
    let session: ServerSession
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.stateColor(session.status ?? "")).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayName).font(.body.weight(.medium)).lineLimit(1)
                Text([ThreadRowText.state(session.status ?? ""), session.app ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if session.unheard > 0 {
                Text("\(session.unheard)").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Color.accentColor, in: Capsule())
                    .accessibilityLabel("\(session.unheard) unheard")
            }
        }
    }
}

struct ClientThreadView: View {
    let address: String
    @ObservedObject var client = ClientModel.shared
    @State private var typing = ""
    @State private var screen: String?
    @State private var showScreen = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(client.lines) { line in
                            ClientBubble(line: line, reading: isReading(line)) {
                                if isReading(line) { client.skip() } else { client.replay(line) }
                            }
                            .id(line.seq)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                }
                .onChange(of: client.lines.last?.seq) { _, s in if let s { withAnimation { proxy.scrollTo(s, anchor: .bottom) } } }
                .onAppear { if let s = client.lines.last?.seq { proxy.scrollTo(s, anchor: .bottom) } }
            }
            if let ask = client.ask, ask.permission { ClientPermissionCard(ask: ask) }
            controls
        }
        .background(Theme.page)
        .navigationTitle(client.session(address)?.displayName ?? address)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showScreen = true; screen = nil
                    Task { screen = (try? await client.screen()) ?? "The server did not answer." }
                } label: { Image(systemName: "text.alignleft") }.accessibilityLabel("Screen")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { client.setMuted(!client.muted) } label: { Image(systemName: client.muted ? "speaker.slash.fill" : "speaker.wave.2") }
                    .accessibilityLabel(client.muted ? "Unmute" : "Mute")
            }
        }
        .sheet(isPresented: $showScreen) {
            NavigationStack {
                ScrollView { Text(screen ?? "Reading…").font(.system(.footnote, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).padding() }
                    .navigationTitle("Screen").navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear { client.open(address) }
    }

    private func isReading(_ line: ClientLine) -> Bool { client.reading?.address == address && client.reading?.seq == line.seq }

    private var controls: some View {
        VStack(spacing: 10) {
            if let n = client.notice {
                Text(n).font(.footnote).foregroundStyle(.primary).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12)).onTapGesture { client.dismissNotice() }
            }
            if !client.liveWords.isEmpty {
                Text(client.liveWords).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).lineLimit(6)
            }
            HStack(spacing: 10) {
                if !client.whereRead.isEmpty { Text(client.whereRead).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if client.canSendNow.contains(address) {
                    Button("Send now") { client.sendNow() }.buttonStyle(OutlinedCapsule(height: 34))
                }
                if client.session(address)?.status == "working" {
                    Button { client.stopAgent() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(OutlinedCapsule(height: 34))
                }
            }
            HStack(spacing: 8) {
                TextField("Type a message", text: $typing, axis: .vertical).lineLimit(1...4)
                    .padding(.horizontal, 12).padding(.vertical, 8).background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                if !typing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button { client.sendTyped(typing); typing = "" } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .accessibilityLabel("Send")
                }
            }
            ClientTalkControl()
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
        .background(.bar)
    }
}

private struct ClientBubble: View {
    let line: ClientLine
    let reading: Bool
    var tap: () -> Void
    var body: some View {
        if line.who == "me" {
            HStack {
                Spacer(minLength: 56)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(line.text).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.accentColor, in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 4, topTrailingRadius: 18))
                    if let d = line.deviceName, !d.isEmpty { Text(d).font(.caption2).foregroundStyle(.secondary) }
                }
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if reading { Image(systemName: "speaker.wave.2.fill").font(.footnote).foregroundStyle(Color.accentColor) }
                    if line.who == "announce" { Image(systemName: "megaphone.fill").font(.footnote).foregroundStyle(.secondary) }
                    Text(line.text)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 4, bottomTrailingRadius: 18, topTrailingRadius: 18))
                .onTapGesture(perform: tap)
                .accessibilityHint(reading ? "Skips it" : "Plays it again")
                Spacer(minLength: 40)
            }
        }
    }
}

private struct ClientPermissionCard: View {
    let ask: ServerAsk
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Waiting for your permission", systemImage: "hand.raised.fill").font(.headline).foregroundStyle(Color(.systemOrange))
            Text(ask.shown.isEmpty ? "The agent is asking for permission." : ask.shown)
                .font(.system(.callout, design: .monospaced)).lineLimit(8).frame(maxWidth: .infinity, alignment: .leading)
            if ask.can {
                HStack(spacing: 12) {
                    Button { ClientModel.shared.answer(allow: false) } label: { Text("Deny") }.buttonStyle(OutlinedCapsule(height: 48))
                    Button { ClientModel.shared.answer(allow: true) } label: { Text("Allow") }.buttonStyle(FilledCapsule(height: 48))
                }
            } else {
                Text("This one can only be answered in Herdr.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.systemOrange).opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14).padding(.bottom, 8)
    }
}

/// Hold to talk, release to send; a short tap keeps listening (Send and Cancel appear); slide away to cancel.
private struct ClientTalkControl: View {
    @ObservedObject var client = ClientModel.shared
    @GestureState private var touching = false
    @State private var began = false
    @State private var beganAt = Date()
    @State private var armedCancel = false

    var body: some View {
        Group {
            switch client.phase {
            case .recording(locked: true):
                HStack(spacing: 12) {
                    Button { client.talkCancel() } label: { Label("Cancel", systemImage: "xmark") }.buttonStyle(OutlinedCapsule(height: 60))
                    Button { client.talkUp() } label: { Label("Send", systemImage: "arrow.up") }.buttonStyle(FilledCapsule(height: 60))
                }
            case .hearing, .sending:
                Label(client.phase == .hearing ? "The server is listening…" : "Sending…", systemImage: "ellipsis")
                    .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60).background(Color(.systemGray5), in: Capsule())
            default:
                holdButton
            }
        }
        .animation(.easeOut(duration: 0.12), value: client.phase)
    }

    private var recording: Bool { if case .recording = client.phase { return true }; return false }

    private var holdButton: some View {
        let title = armedCancel ? "Release to cancel" : (recording || touching ? "Listening… release to send" : "Hold to talk")
        let fill: Color = armedCancel ? Color(.systemRed) : (touching || recording ? Color(red: 0.05, green: 0.22, blue: 0.62) : Color.accentColor)
        return VStack(spacing: 2) {
            Label(title, systemImage: armedCancel ? "xmark" : "mic.fill").font(.body.weight(.semibold))
            Text(armedCancel ? "Slide back to keep it" : (recording || touching ? "Slide away to cancel" : "or tap to keep listening")).font(.footnote).opacity(0.85)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(fill, in: Capsule())
        .scaleEffect(touching ? 0.96 : 1)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { v in
                if !began { began = true; beganAt = Date(); armedCancel = false; client.talkDown() }
                armedCancel = hypot(v.translation.width, v.translation.height) > TalkButton.cancelDistance
            }
            .onEnded { v in
                let held = Date().timeIntervalSince(beganAt)
                began = false; armedCancel = false
                if hypot(v.translation.width, v.translation.height) > TalkButton.cancelDistance { client.talkCancel() }
                else if held < TalkButton.tapSeconds { client.lock() }
                else { client.talkUp() }
            })
        .onChange(of: touching) { was, now in
            // A touch the system cancelled never reaches `onEnded`: what it began is cancelled, not sent.
            guard was, !now else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                if began { began = false; armedCancel = false; if client.phase == .recording(locked: false) { client.talkCancel() } }
            }
        }
        .accessibilityLabel("Hold to talk. Tap to keep listening.")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Settings and pairing

/// The choice of mode, in both modes' settings.
struct ModeSection: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Section {
            Picker("Mode", selection: Binding(get: { model.mode }, set: { ModeSwitch.set($0) })) {
                ForEach(AppMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: { Text("Mode") } footer: { Text(model.mode.detail) }
    }
}

struct ClientSettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client = ClientModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showPairing = false
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            Form {
                ModeSection()
                Section("Server") {
                    if let s = client.server {
                        LabeledContent("Paired with", value: s)
                        Text(client.status).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("Not paired with a server yet.").foregroundStyle(.secondary)
                    }
                    Button(client.server == nil ? "Pair with a server…" : "Pair again…") { showPairing = true }
                    if client.server != nil {
                        Button("Forget this server", role: .destructive) { confirmForget = true }
                    }
                }
                Section {
                    Toggle("Mute", isOn: Binding(get: { client.muted }, set: { client.setMuted($0) }))
                    Toggle("Read announcements from other threads", isOn: Binding(get: { client.announcements }, set: { client.setAnnouncements($0) }))
                    Toggle("Keep the reading on this phone", isOn: Binding(get: { client.pinnedHere }, set: { client.setPinned($0) }))
                } header: { Text("Reading aloud") } footer: {
                    Text("Keeping the reading here pins it to this phone, whichever device you talk from.")
                }
                Section {
                    Picker("Voice", selection: Binding(get: { client.serverVoice }, set: { client.setServerVoice($0) })) {
                        Text("The server's voice").tag(true)
                        Text("This phone's voice").tag(false)
                    }
                } footer: {
                    Text("The server's voice needs its speech worker running on the Mac; a line that comes without one is read by this phone.")
                }
                Section("This phone") {
                    TextField("Name", text: $model.deviceName)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showPairing) { PairingView() }
            .confirmationDialog("Forget this server? This phone will have to pair again.", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { client.forget() }
            }
        }
    }
}

/// Pairing: the link the Mac shows as a code, scanned here or pasted.
struct PairingView: View {
    @ObservedObject var client = ClientModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var scanning = false

    private var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("On the Mac, choose Connect a Device… in the Herdr Voice menu. Scan the code it shows, or copy its link and paste it here. The code is good for two minutes.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if canScan {
                        Button { scanning = true } label: { Label("Scan the code", systemImage: "qrcode.viewfinder") }
                    }
                    TextField("https://…#pair=…", text: $link, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Paste") { link = UIPasteboard.general.string ?? "" }
                }
                Section {
                    switch client.pairing {
                    case .idle:
                        Button("Pair") { client.pair(link) }.disabled(!ServerPairing.isLink(link))
                    case .asking:
                        HStack { ProgressView(); Text("Asking the server…") }
                    case .waiting:
                        HStack { ProgressView(); Text("Waiting for approval on the Mac…") }
                        Button("Cancel", role: .cancel) { client.cancelPairing() }
                    case .failed(let why):
                        Text(why).foregroundStyle(Color(.systemRed))
                        Button("Try again") { client.pair(link) }.disabled(!ServerPairing.isLink(link))
                    }
                }
            }
            .navigationTitle("Pair with a server").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { client.cancelPairing(); dismiss() } } }
            .onChange(of: client.pairing) { was, now in
                // paired: the sheet goes; a cancel or a failure leaves it open
                if now == .idle, was == .asking || was == .waiting, client.server != nil { dismiss() }
            }
            .sheet(isPresented: $scanning) {
                QRScanner { found in
                    scanning = false
                    link = found
                    if ServerPairing.isLink(found) { client.pair(found) }
                }
                .ignoresSafeArea()
            }
        }
    }
}

/// The camera, looking for a pairing code.
private struct QRScanner: UIViewControllerRepresentable {
    var found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                          recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        v.delegate = context.coordinator
        try? v.startScanning()
        return v
    }

    func updateUIViewController(_ v: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in items {
                if case .barcode(let b) = item, let text = b.payloadStringValue, ServerPairing.isLink(text), !done {
                    done = true
                    s.stopScanning()
                    found(text)
                    return
                }
            }
        }
    }
}

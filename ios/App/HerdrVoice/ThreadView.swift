import PhotosUI
import SwiftUI
import HerdrVoiceCore

struct ThreadView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    let threadId: String
    /// The field. Its text is the thread's draft (`AppModel.setDraft`), so it survives leaving the thread and a restart.
    @State private var typed = ""
    /// The thread whose draft the field holds now (the same view can be handed another thread by the headset's move).
    @State private var draftThread: String?
    /// Where the conversation is scrolled (`ConversationFollow` in Core). Kept out of SwiftUI's sight: it changes at every frame of
    /// a scroll, and only what it shows (`jump`) is state that redraws the view.
    @State private var follow = FollowBox()
    @State private var jump = JumpState()
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var photo: PhotosPickerItem?
    @State private var confirmDelete = false
    @State private var confirmEnd = false
    @FocusState private var typing: Bool

    private var info: (machineId: String, thread: AgentThread)? { model.thread(threadId) }
    private var lines: [RecordLine] { model.lines(threadId) }

    var body: some View {
        VStack(spacing: 0) {
            Notices()
            statusRow
            voiceBar
            conversation
            if info?.thread.starting == true {
                // a session that has not reported yet: nothing spoken or typed goes to it; its question, if any, is a card
                StartCard(threadId: threadId)
            } else {
                if let t = info?.thread, let p = t.permission { PermissionCard(threadId: threadId, request: p).transition(.move(edge: .bottom).combined(with: .opacity)) }
                controls
            }
        }
        .background(Theme.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { titleView }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { nav.sheet = .screen(threadId) } label: { Image(systemName: "text.alignleft") }
                    .accessibilityLabel("Show what the agent wrote")
                FavouriteStar(threadId: threadId)
                MuteButton()
                Menu {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete messages", systemImage: "trash") }
                    Button(role: .destructive) { confirmEnd = true } label: { Label("End session…", systemImage: "stop.circle") }
                        .accessibilityIdentifier("end-session")
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityIdentifier("thread-menu")
            }
        }
        // alerts, not confirmation dialogs: on a phone a dialog opened from a toolbar menu is a popover with no visible Cancel
        .alert("Delete this thread's messages?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}.accessibilityIdentifier("delete-cancel")
            Button("Delete for every device", role: .destructive) {
                Task { await model.deleteThread(threadId); nav.path.removeAll() }
            }
        } message: { Text("Its messages and attached files are removed from the machine. The agent keeps running.") }
        .alert("End the session \u{201C}\(info?.thread.name ?? "this session")\u{201D}?", isPresented: $confirmEnd) {
            Button("Cancel", role: .cancel) {}.accessibilityIdentifier("end-cancel")
            Button("End session", role: .destructive) { Task { await model.endSession(threadId) } }.accessibilityIdentifier("end-confirm")
        } message: {
            Text("The agent program is stopped and its terminal is removed from \(model.machineName(info?.machineId ?? "")). Its messages, attached files and marks go with it, for every device. This cannot be undone.")
        }
        .onAppear { model.open(threadId); loadDraft() }
        .onDisappear { model.close(threadId) }
        .onChange(of: threadId) { _, _ in loadDraft() }
        .onChange(of: typed) { _, text in if draftThread == threadId { model.setDraft(text, for: threadId) } }
        #if DEBUG
        .onChange(of: model.debugTyping) { _, on in typing = on }
        #endif
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = Self.jpeg(from: data) {
                    model.sendPhoto(jpeg, caption: typed); model.clearDraft(threadId, "sent as a photo's words"); typed = ""
                }
                photo = nil
            }
        }
        .animation(.default, value: info?.thread.permission)
        .animation(.easeOut(duration: 0.2), value: model.notice)
    }

    /// The title holds only the name: the toolbar's middle is narrow (three buttons share the bar), so the state, which must
    /// never be cut short ("needs you" once showed as an ellipsis), has a row of its own under the bar.
    private var titleView: some View {
        Text(info?.thread.name ?? "Thread").font(.headline).lineLimit(1)
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.stateColor(info?.thread.state ?? "")).frame(width: 9, height: 9)
            Text(model.machineName(info?.machineId ?? "")).foregroundStyle(.secondary)
            Text("·").foregroundStyle(.secondary)
            Text(info.map { ThreadRowText.state($0.thread.state) } ?? "").fontWeight(.semibold)
                .foregroundStyle(Theme.stateColor(info?.thread.state ?? "")).fixedSize()
            if !unheardText.isEmpty { Text(unheardText.dropFirst(3)).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .font(.footnote).lineLimit(1)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(Theme.card)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("thread-status")
    }

    private var unheardText: String {
        let n = model.unheardCount(threadId)
        return n > 0 ? " · \(n) not heard" : ""
    }

    /// Where the voice is, and whether this device holds the pin.
    private var voiceBar: some View {
        let pinned = model.pin(threadId)?.device == model.deviceId
        return HStack(spacing: 10) {
            Image(systemName: model.muted ? "speaker.slash.fill" : (model.speakingDevice(threadId) == model.deviceId ? "speaker.wave.2.fill" : "speaker.wave.2"))
                .foregroundStyle(model.muted ? Color(.systemRed) : Color.accentColor).frame(width: 22)
            Text(model.muted ? "Muted. New lines wait as unheard until you unmute." : (info?.thread.starting == true ? "This session is starting. You can talk to it once it has reported." : model.voiceSummary(threadId)))
                .font(.footnote).foregroundStyle(model.muted ? Color(.systemRed) : .secondary).lineLimit(2)
            Spacer(minLength: 8)
            if info?.thread.state == "working" { StopTurnButton(threadId: threadId) }
            Button(pinned ? "Release" : "Pin here") { model.setPin(thisDevice: !pinned) }
                .font(.footnote.weight(.semibold)).buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.card)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var conversation: some View {
        let heard = UnheardCount.floor(lines: lines, heard: info.map { model.heardMark(machineId: $0.machineId, terminal: $0.thread.terminal) })
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if info?.thread.starting == true {
                        Text("This session is starting. It can be talked to once it has reported.")
                            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                            .accessibilityIdentifier("thread-starting")
                    } else if lines.isEmpty && model.phase == .idle {
                        Text("Nothing here yet. Hold the button and talk, or type a message.")
                            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    ForEach(lines, id: \.seq) { line in
                        Bubble(line: line, machineId: info?.machineId ?? "", unheard: line.isAgent && line.seq > heard,
                               speaking: model.spokenSeq == line.seq && model.spokenThread == threadId,
                               sent: model.item(forSeq: line.seq, in: threadId),
                               turnText: model.turnTexts[threadId]?[line.seq],
                               fromName: line.fromTerminal.map { model.sessionName($0, thread: threadId) }) { model.replay(line, in: threadId) }
                    }
                    ForEach(model.pendingItems(threadId)) { item in PendingBubble(item: item) }
                    if info?.thread.state == "working" && model.phase == .idle {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working…").font(.subheadline).foregroundStyle(.secondary) }
                            .padding(.horizontal, 6).padding(.top, 2)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14).padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            // opens at the end, and a short conversation sits at the bottom; while it follows the end, growth keeps the end in view
            // (the rule below is the backstop: a lazy list's height is only an estimate until its rows are laid out)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .defaultScrollAnchor(jump.following ? .bottom : .top, for: .sizeChanges)
            .onScrollPhaseChange { _, phase in
                scrollPhase = phase
                if phase == .idle { scroll(.settled, proxy) }
            }
            .onScrollGeometryChange(for: Double.self) { g in
                ConversationFollow.distanceFromEnd(contentHeight: g.contentSize.height, viewportHeight: g.containerSize.height,
                                                   offsetY: g.contentOffset.y, insetTop: g.contentInsets.top, insetBottom: g.contentInsets.bottom)
            } action: { _, distance in
                scroll(.moved(distance: distance, by: motion), proxy)
            }
            .onChange(of: lines.last?.seq) { _, _ in if lines.last?.isAgent == true { scroll(.newAgentLine, proxy) } }
            .onChange(of: model.pendingItems(threadId).count) { was, now in if now > was { scroll(.ownSend, proxy) } }
            .onChange(of: model.phase) { was, now in
                if case .recording = now { if case .recording = was {} else { scroll(.recordingStarted, proxy) } }
            }
            .onChange(of: threadId) { _, _ in follow = FollowBox(); scroll(.opened, proxy) }
            .onAppear { scroll(.opened, proxy) }
            .overlay(alignment: .bottomTrailing) {
                if jump.shows { JumpToNewest(dot: jump.dot) { scroll(.jumpTapped, proxy) }.transition(.scale(scale: 0.6).combined(with: .opacity)) }
            }
            .animation(.easeOut(duration: 0.15), value: jump)
        }
    }

    /// Who is moving the conversation, from the scroll view's phase.
    private var motion: ConversationFollow.Motion {
        switch scrollPhase {
        case .tracking, .interacting, .decelerating: return .person
        case .animating: return .animating
        default: return .still
        }
    }

    /// Hands an event to the rule, shows what it decided and scrolls when it says so.
    private func scroll(_ event: ConversationFollow.Event, _ proxy: ScrollViewProxy) {
        let decision = follow.rule.handle(event)
        let now = JumpState(shows: follow.rule.showsButton, dot: follow.rule.showsDot, following: follow.rule.following)
        if now != jump {
            if now.shows != jump.shows || now.dot != jump.dot { hvLog("conversation: jump button \(now.shows ? (now.dot ? "shown, with a dot" : "shown") : "hidden")") }
            jump = now
        }
        guard case .toEnd(let animated) = decision else { return }
        // not inside the layout pass that reported the change
        DispatchQueue.main.async {
            if animated { withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("end", anchor: .bottom) } }
            else { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if model.phase != .idle { LiveTranscript().transition(.opacity) }
            if let n = model.notice { NoticeCard(text: n) { model.dismissNotice() }.transition(.move(edge: .bottom).combined(with: .opacity)) }
            HStack(spacing: 8) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Image(systemName: "photo").font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .overlay(Circle().stroke(Color(.systemGray3), lineWidth: 1))
                }
                .buttonStyle(IconPress())
                .accessibilityLabel("Send a photo")
                if model.pasteboardHasImage {
                    PasteButton(supportedContentTypes: [.image]) { providers in
                        guard let p = providers.first else { return }
                        _ = p.loadObject(ofClass: UIImage.self) { obj, _ in
                            guard let img = obj as? UIImage else { return }
                            Task { @MainActor in model.sendPasted(img, caption: typed); model.clearDraft(threadId, "sent with a pasted image"); typed = "" }
                        }
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.circle).tint(Color.accentColor)
                    .accessibilityLabel("Paste the image on the pasteboard").accessibilityIdentifier("paste-image")
                }
                HStack(spacing: 6) {
                    TextField("Type instead", text: $typed, axis: .vertical)
                        .lineLimit(1...4).focused($typing).submitLabel(.send).onSubmit(sendTyped)
                        .accessibilityIdentifier("message-field")
                    if !typed.isEmpty {
                        Button(action: sendTyped) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                            .buttonStyle(IconPress())
                            .accessibilityLabel("Send")
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(Theme.page.opacity(0.0001))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color(.systemGray3), lineWidth: 1))
            }
            TalkControl()
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
        .background(Theme.card)
        .overlay(alignment: .top) { Divider() }
    }

    private func sendTyped() { model.sendTyped(typed); model.clearDraft(threadId, "its text was sent"); typed = ""; typing = false }

    /// The field shows the draft of the thread on screen.
    private func loadDraft() {
        draftThread = threadId
        typed = model.draft(threadId)
    }

    /// Photos are sent as JPEG, at most 1600 points on the long side.
    static func jpeg(from data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let longest = max(img.size.width, img.size.height)
        let scale = min(1, 1600 / longest)
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).jpegData(withCompressionQuality: 0.8) { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// The conversation's scroll rule, in a box: SwiftUI does not watch what is inside it.
final class FollowBox {
    var rule = ConversationFollow()
}

/// What the scroll rule shows: the jump button and its dot, and whether the view follows the end.
struct JumpState: Equatable {
    var shows = false
    var dot = false
    var following = true
}

/// A round button over the lower trailing corner of the conversation while the person is scrolled up: a tap goes to the newest
/// line. Its dot says agent lines arrived meanwhile.
struct JumpToNewest: View {
    let dot: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: Circle())
                .overlay(Circle().stroke(Theme.line, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle().fill(Color.accentColor).frame(width: 12, height: 12)
                            .overlay(Circle().stroke(Theme.card, lineWidth: 2)).offset(x: 1, y: -1)
                    }
                }
        }
        .buttonStyle(IconPress())
        .padding(.trailing, 14).padding(.bottom, 12)
        .accessibilityLabel("Jump to the newest message")
        .accessibilityValue(dot ? "New messages" : "")
        .accessibilityIdentifier("jump-to-bottom")
    }
}

enum ThreadRowText {
    static func state(_ s: String) -> String { s == "blocked" ? "needs you" : s }
}

// MARK: - the talk button

enum TalkButton {
    /// Sliding this far away from the button while holding cancels.
    static let cancelDistance: CGFloat = 90
    /// A touch shorter than this is a tap: it locks the recording on.
    static let tapSeconds = 0.35
}

/// Hold to talk, release to send; a short tap locks it on (Send and Cancel appear); slide away to cancel.
/// The button only reports its touch to the model (`talkTouchBegan`, `talkTouchEnded`, `talkTouchLost`): what a
/// hold means, and every way one can end, is the model's.
struct TalkControl: View {
    @EnvironmentObject var model: AppModel
    /// True exactly while a finger is on the button. It is reset by the system when the touch ends in any way,
    /// including a cancelled one, for which `onEnded` is not called.
    @GestureState private var touching = false
    @State private var armedCancel = false
    @State private var began = false

    var body: some View {
        Group {
            switch model.phase {
            case .recording(locked: true):
                HStack(spacing: 12) {
                    Button { model.cancelRecording() } label: { Label("Cancel", systemImage: "xmark") }
                        .buttonStyle(OutlinedCapsule(height: 60))
                        .accessibilityLabel("Cancel recording").accessibilityIdentifier("talk-cancel")
                    Button { model.finishRecording() } label: { Label("Send", systemImage: "arrow.up") }
                        .buttonStyle(FilledCapsule(height: 60))
                        .accessibilityLabel("Send recording").accessibilityIdentifier("talk-send")
                }
            case .hearing:
                Label("Understanding…", systemImage: "ellipsis")
                    .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60).background(Color(.systemGray5), in: Capsule())
            default:
                holdButton
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.phase)
        .animation(.easeOut(duration: 0.08), value: touching)
    }

    private var recording: Bool { if case .recording = model.phase { return true }; return false }

    private var holdButton: some View {
        let title = armedCancel ? "Release to cancel" : (recording || touching ? "Listening… release to send" : "Hold to talk")
        let hint = armedCancel ? "Slide back to keep it" : (recording || touching ? "Slide away to cancel" : "or tap to keep listening")
        let fill: Color = armedCancel ? Color(.systemRed) : (touching || recording ? Color(red: 0.05, green: 0.22, blue: 0.62) : Color.accentColor)
        return VStack(spacing: 2) {
            Label(title, systemImage: armedCancel ? "xmark" : "mic.fill").font(.body.weight(.semibold))
            Text(hint).font(.footnote).opacity(0.85)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(fill, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(touching ? 0.9 : 0), lineWidth: 3))   // a pressed button shows it
        .scaleEffect(touching ? 0.96 : 1)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { v in
                if !began { began = true; armedCancel = false; model.talkTouchBegan() }
                armedCancel = hypot(v.translation.width, v.translation.height) > TalkButton.cancelDistance
            }
            .onEnded { v in
                began = false; armedCancel = false
                model.talkTouchEnded(distance: hypot(v.translation.width, v.translation.height))
            })
        .onChange(of: touching) { was, now in
            // The system resets `touching` when the touch ends in any way. A normal end has already told the
            // model through `onEnded`; if the model still believes a finger is down a moment later, the touch
            // was cancelled (a banner, the control centre, a system gesture) and `onEnded` never came.
            guard was, !now else { return }
            let count = model.touchCount
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                if model.fingerDown, model.touchCount == count { began = false; armedCancel = false; model.talkTouchLost("the touch was cancelled") }
            }
        }
        .onDisappear { if model.fingerDown { began = false; model.talkTouchLost("the button went away") } }
        .accessibilityLabel("Hold to talk. Tap to keep listening.")
        .accessibilityAddTraits(.isButton)
    }
}

/// What was heard so far, always fully visible: as tall as the text needs, up to nearly half the screen, and
/// past that scrolled to its end (the newest words).
struct LiveTranscript: View {
    @EnvironmentObject var model: AppModel
    @State private var textHeight: CGFloat = 44
    private struct HeightKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    var body: some View {
        let text: String = {
            if !model.liveWords.isEmpty { return model.liveWords }
            return model.phase == .hearing ? "…" : "Listening…"
        }()
        let cap = UIScreen.main.bounds.height * 0.42
        return ScrollViewReader { proxy in
            ScrollView {
                HStack {
                    Spacer(minLength: 40)
                    Text(text).font(.body).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.75), in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 4, topTrailingRadius: 18))
                }
                .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
                Color.clear.frame(height: 1).id("end")
            }
            .scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(HeightKey.self) { textHeight = $0 }
            .frame(height: min(textHeight + 14, cap))
            .onChange(of: text) { _, _ in if textHeight + 14 >= cap { proxy.scrollTo("end") } }
            .accessibilityLabel("What you said so far: \(text)")
        }
    }
}

/// What happened to the person's last spoken message, above the talk bar.
struct NoticeCard: View {
    let text: String
    var dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(Color(.systemOrange)).padding(.top, 1)
            Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3) }
                .buttonStyle(IconPress()).accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(Color(.systemOrange).opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// Mute for the whole app.
struct MuteButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Button { model.setMuted(!model.muted) } label: {
            Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2")
                .foregroundStyle(model.muted ? Color(.systemRed) : Color.accentColor)
        }
        .buttonStyle(IconPress())
        .accessibilityLabel(model.muted ? "Unmute" : "Mute")
        .accessibilityValue(model.muted ? "Muted" : "Not muted")
    }
}

// MARK: - bubbles

/// A star on a thread: a favourite is in the round the headset's next and previous track go through.
struct FavouriteStar: View {
    @EnvironmentObject var model: AppModel
    let threadId: String
    var body: some View {
        let on = model.isFavourite(threadId)
        Button { model.toggleFavourite(threadId) } label: {
            Image(systemName: on ? "star.fill" : "star").foregroundStyle(on ? Color.yellow : Color.accentColor)
        }
        .buttonStyle(IconPress())
        .accessibilityLabel(on ? "Take the star off" : "Star this thread")
        .accessibilityValue(on ? "Starred" : "Not starred")
        .accessibilityIdentifier("favourite-star")
    }
}

/// The stop button in the header: stops the agent's current turn (`terminal.interrupt`). It is shown only while the
/// agent is working, and it looks nothing like the speaker button, which only silences the voice.
struct StopTurnButton: View {
    @EnvironmentObject var model: AppModel
    let threadId: String
    var body: some View {
        Button { model.stopTurn(threadId) } label: {
            HStack(spacing: 4) {
                Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                Text("Stop agent").font(.footnote.weight(.bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color(.systemRed), in: Capsule())
            .opacity(model.stopping.contains(threadId) ? 0.5 : 1)
        }
        .buttonStyle(IconPress())
        .disabled(model.stopping.contains(threadId))
        .accessibilityLabel("Stop the agent's turn")
        .accessibilityHint("Stops what the agent is doing. It does not silence the voice.")
        .accessibilityIdentifier("stop-turn")
    }
}

/// A line the agent wrote into this thread from another session (`say --to`): its label and its tint.
private let otherSessionTint = Color.purple

struct Bubble: View {
    @EnvironmentObject var model: AppModel
    let line: RecordLine
    let machineId: String
    let unheard: Bool
    let speaking: Bool
    var sent: SentItem?
    var turnText: String?
    /// The name of the session that wrote this line into the thread, when it came from another one ("" when unknown).
    var fromName: String?
    var replay: () -> Void

    var body: some View {
        switch line.who {
        case .me:
            HStack {
                Spacer(minLength: 56)
                VStack(alignment: .trailing, spacing: 6) {
                    if line.file != nil { PictureBubble(line: line, machineId: machineId, mine: true) }
                    if !(line.file != nil && line.words == "(photo)") {
                        Text(line.words).font(.body).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Color.accentColor, in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 4, topTrailingRadius: 18))
                    }
                    if let sent { SentMark(item: sent) }
                }
            }
        case .agent, .announce:
            let other = line.fromTerminal != nil
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    if other {
                        Label("from \(SpeakingRules.fromLabel(fromName: fromName))", systemImage: "arrow.turn.down.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(otherSessionTint).padding(.horizontal, 4)
                            .accessibilityIdentifier("from-label")
                    }
                    if line.file != nil { PictureBubble(line: line, machineId: machineId, mine: false) }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if speaking { Image(systemName: "speaker.wave.2.fill").font(.footnote).foregroundStyle(Color.accentColor) }
                        else if unheard { Circle().fill(Color.accentColor).frame(width: 8, height: 8).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 } }
                        Text(line.words).font(.body)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(other ? otherSessionTint.opacity(0.13) : Theme.card,
                                in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 4, bottomTrailingRadius: 18, topTrailingRadius: 18))
                    .overlay(UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 4, bottomTrailingRadius: 18, topTrailingRadius: 18)
                        .stroke(other ? otherSessionTint.opacity(0.55) : Theme.line, lineWidth: other ? 1 : 0.5))
                    .onTapGesture(perform: replay)
                    .accessibilityHint("Plays it again")
                    if let turnText { TurnTextView(text: turnText) }
                }
                Spacer(minLength: 40)
            }
        }
    }
}

/// What became of one of the person's own messages: a small mark under its bubble.
struct SentMark: View {
    @EnvironmentObject var model: AppModel
    let item: SentItem

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            switch item.state {
            case .sending:
                HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("Sending…") }
                    .foregroundStyle(.secondary).accessibilityIdentifier("mark-sending")
            case .delivered:
                Label(item.deniedFirst ? "Denied the waiting request, then delivered" : "Delivered", systemImage: "checkmark")
                    .foregroundStyle(.secondary).accessibilityIdentifier("mark-delivered")
            case .entered:
                Label("Entered as a command", systemImage: "terminal").foregroundStyle(.secondary).accessibilityIdentifier("mark-entered")
            case .notSent(let why):
                VStack(alignment: .trailing, spacing: 4) {
                    Label("Not sent. \(why)", systemImage: "nosign").foregroundStyle(Color(.systemOrange))
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mark-not-sent")
                    Button { model.retrySend(item.id) } label: {
                        Text("Try again").font(.caption.weight(.bold)).padding(.horizontal, 12).padding(.vertical, 4)
                            .overlay(Capsule().stroke(Color.accentColor, lineWidth: 1.5))
                    }
                    .buttonStyle(IconPress()).accessibilityIdentifier("retry-not-sent")
                }
            case .waiting:
                HStack(spacing: 8) {
                    Label(item.deniedFirst ? "Denied the waiting request; waiting for the agent" : "Waiting for the agent", systemImage: "clock").foregroundStyle(Color(.systemOrange)).accessibilityIdentifier("mark-waiting")
                    if model.canSendNow(item.thread) {
                        Button { model.sendNow(item.id) } label: {
                            Text("Send now").font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                        }
                        .buttonStyle(IconPress()).disabled(model.stopping.contains(item.thread))
                        .accessibilityHint("Makes the agent take this message at once, without stopping its work")
                        .accessibilityIdentifier("send-now")
                    }
                }
            case .unsent:
                HStack(spacing: 8) {
                    Label("Typed but not sent", systemImage: "square.and.pencil").foregroundStyle(Color(.systemOrange)).accessibilityIdentifier("mark-unsent")
                    Button { model.submitUnsent(item.id) } label: {
                        Text("Submit").font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                    }
                    .buttonStyle(IconPress()).disabled(model.stopping.contains(item.thread))
                    .accessibilityHint("Presses Enter once so the agent takes this message")
                    .accessibilityIdentifier("submit-unsent")
                }
            case .held:
                // a long silence ended the recording and the setting says not to send it
                VStack(alignment: .trailing, spacing: 6) {
                    Label("Not sent. A long silence ended the recording.", systemImage: "pause.circle").foregroundStyle(Color(.systemOrange))
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mark-held")
                    HStack(spacing: 8) {
                        Button { model.discardHeldMessage(item.id) } label: {
                            Text("Throw away").font(.caption.weight(.bold)).padding(.horizontal, 12).padding(.vertical, 4)
                                .overlay(Capsule().stroke(Color.secondary, lineWidth: 1.5))
                        }
                        .buttonStyle(IconPress()).accessibilityIdentifier("discard-held")
                        Button { model.sendHeld(item.id) } label: {
                            Text("Send").font(.caption.weight(.bold)).padding(.horizontal, 14).padding(.vertical, 4)
                                .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                        }
                        .buttonStyle(IconPress()).accessibilityHint("Sends what was heard, as a spoken message")
                        .accessibilityIdentifier("send-held")
                    }
                }
            case .failed(let why):
                VStack(alignment: .trailing, spacing: 4) {
                    Label("Not sent: \(why)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color(.systemRed))
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mark-failed")
                    Button { model.retrySend(item.id) } label: {
                        Text("Retry").font(.caption.weight(.bold)).padding(.horizontal, 12).padding(.vertical, 4)
                            .overlay(Capsule().stroke(Color.accentColor, lineWidth: 1.5))
                    }
                    .buttonStyle(IconPress()).accessibilityIdentifier("retry-send")
                }
            }
        }
        .font(.caption)
        .padding(.horizontal, 4)
    }
}

/// A message of the person that is not in the record (yet): being sent, failed, or delivered but not read back.
struct PendingBubble: View {
    let item: SentItem
    var body: some View {
        HStack {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: 6) {
                Group {
                    if item.words == "(photo)" && item.isPhoto {
                        Label("Photo", systemImage: "photo").font(.body)
                    } else { Text(item.words).font(.body) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.accentColor.opacity(item.state == .sending ? 0.6 : 1),
                            in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 4, topTrailingRadius: 18))
                SentMark(item: item)
            }
        }
    }
}

/// What the agent wrote on screen during a turn, under the turn's last spoken line: folded to a few lines, open on a tap.
struct TurnTextView: View {
    @EnvironmentObject var model: AppModel
    let text: String
    @State private var open = false
    private var count: Int { text.split(separator: "\n", omittingEmptySubsequences: false).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                    Text("What the agent wrote").font(.footnote.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(open ? "Fold" : "\(count) lines").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Folds it" : "Shows all of it")
            .accessibilityIdentifier("turn-text-toggle")
            if open {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(text).font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled)
                }
            } else {
                Text(text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(3).joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced)).lineLimit(3).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: 330, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("turn-text")
    }
}

/// A picture or file an agent showed with `--show`, or one the person sent. Tapping it opens it full screen.
struct PictureBubble: View {
    @EnvironmentObject var model: AppModel
    let line: RecordLine
    let machineId: String
    let mine: Bool
    @State private var image: UIImage?
    @State private var failed = false

    private var fileName: String {
        let n = (line.file as NSString?)?.lastPathComponent ?? "file"
        // `say --show` stores `<seq>-<name>`
        if let i = n.firstIndex(of: "-"), n[..<i].allSatisfy(\.isNumber) { return String(n[n.index(after: i)...]) }
        return n
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .onTapGesture { model.viewing = ViewedPicture(image: image, name: fileName) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Picture \(fileName)")
                    .accessibilityHint("Opens it full screen")
                    .accessibilityIdentifier("picture")
            } else if failed {
                Label("Not a picture the phone can show", systemImage: "doc").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.vertical, 18)
            } else {
                ProgressView().frame(width: 120, height: 90)
            }
            Text("\(fileName) · \(mine ? "from you" : "from the agent")").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
        .padding(8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line, lineWidth: 0.5))
        .task(id: line.file) {
            guard let path = line.file else { return }
            if let img = await model.picture(machineId: machineId, path: path) { image = img } else { failed = true }
        }
    }
}

/// A picture full screen: pinch to zoom, double tap to zoom in and out, share.
struct PictureViewer: View {
    let picture: ViewedPicture
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            ZoomableImage(image: picture.image).ignoresSafeArea()
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle())
                }
                .accessibilityLabel("Close").accessibilityIdentifier("picture-close")
                Spacer()
                ShareLink(item: Image(uiImage: picture.image), preview: SharePreview(picture.name, image: Image(uiImage: picture.image))) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle())
                }
                .accessibilityLabel("Share").accessibilityIdentifier("picture-share")
            }
            .padding(.horizontal, 16).padding(.top, 8)
        }
        .statusBarHidden(false)
    }
}

/// A scroll view that zooms its image with pinch and double tap.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = FitScroll()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 6
        scroll.showsHorizontalScrollIndicator = false; scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        scroll.addSubview(iv)
        context.coordinator.imageView = iv
        scroll.fitted = iv
        context.coordinator.scroll = scroll
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        iv.addGestureRecognizer(tap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {}

    /// Keeps the image the size of the screen until it is zoomed (the bounds are only known after layout).
    final class FitScroll: UIScrollView {
        var fitted: UIView?
        override func layoutSubviews() {
            super.layoutSubviews()
            if zoomScale == 1, let v = fitted, v.frame != bounds { v.frame = bounds; contentSize = bounds.size }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var imageView: UIImageView?
        weak var scroll: UIScrollView?
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        func scrollViewDidZoom(_ s: UIScrollView) { zoomed = s.zoomScale; NSLog("HV picture: zoom %.2f", s.zoomScale) }
        var zoomed: CGFloat = 1
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let s = scroll else { return }
            if s.zoomScale > 1.01 { s.setZoomScale(1, animated: true); return }
            let p = g.location(in: imageView)
            let w = s.bounds.width / 3, h = s.bounds.height / 3
            s.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }
}

// MARK: - permission card

struct PermissionCard: View {
    @EnvironmentObject var model: AppModel
    let threadId: String
    let request: PermissionRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Waiting for your permission", systemImage: "hand.raised.fill").font(.headline).foregroundStyle(Color(.systemOrange))
            if let note = model.cardNotes[threadId], note.request == request.what {
                Text(note.text).font(.footnote.weight(.semibold)).foregroundStyle(Color(.systemRed))
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("card-changed")
            }
            Text(request.what.isEmpty ? "The agent is asking for permission." : request.what)
                .font(.system(.callout, design: .monospaced)).lineLimit(8).frame(maxWidth: .infinity, alignment: .leading)
            if request.canAnswer {
                HStack(spacing: 12) {
                    Button { model.answerPermission(allow: false) } label: { Text("Deny") }
                        .buttonStyle(OutlinedCapsule(height: 48)).contentShape(Capsule()).accessibilityIdentifier("card-deny")
                    Button { model.answerPermission(allow: true) } label: { Text("Allow") }
                        .buttonStyle(FilledCapsule(height: 48)).contentShape(Capsule()).accessibilityIdentifier("card-allow")
                }
                // one answer at a time: while one is on its way the buttons wait
                .disabled(model.answeringCard.contains(threadId)).opacity(model.answeringCard.contains(threadId) ? 0.5 : 1)
                Text("Speaking or typing a message means no: it answers Deny first. Only a tap on Allow allows.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("card-note")
            } else {
                Text("This one can only be answered in Herdr.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.systemOrange).opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permission-card")
    }
}

/// What is still loading or wrong, above a thread.
struct Notices: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            if let h = model.hearingNotice { line(h, model.hearing == .loading ? .orange : .red) }
            if let b = model.banner { line(b, .blue) }
        }
    }
    private func line(_ text: String, _ color: Color) -> some View {
        Text(text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 8).background(color.opacity(0.14))
    }
}

// MARK: - what the agent wrote

struct ScreenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let threadId: String
    @State private var text = ""
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    Text(text.isEmpty && !loading ? "The screen is empty." : text)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: text) { _, _ in proxy.scrollTo("end") }
            }
            .background(Theme.card)
            .overlay { if loading { ProgressView() } }
            .navigationTitle(model.thread(threadId)?.thread.name ?? "Screen").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Read-only: what the agent has written on its terminal.").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(10).background(.bar)
            }
        }
        .task { await load() }
    }
    private func load() async {
        loading = true
        text = (await model.screen(threadId)).trimmingCharacters(in: .whitespacesAndNewlines)
        loading = false
    }
}

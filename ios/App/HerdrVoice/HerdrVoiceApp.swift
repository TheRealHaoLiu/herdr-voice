import SwiftUI

@main
struct HerdrVoiceApp: App {
    @StateObject private var model = AppModel.shared
    @StateObject private var nav = Nav.shared
    @Environment(\.scenePhase) private var scene

    init() {
        #if DEBUG
        DebugScript.resetIfRequested()
        // the event log file starts with the launch; the names the person gave are known from the start and never written
        EventLogFile.shared.hide(Store.machines.map(\.name) + [Store.deviceName])
        hvLog("launch: debug build, iOS \(UIDevice.current.systemVersion), headset button \(Store.headsetButton ? "on" : "off")")
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(nav)
                .onAppear {
                    model.start()
                    #if DEBUG
                    DebugScript.runIfRequested()
                    #endif
                }
                .onOpenURL { model.handleURL($0) }
                .onChange(of: scene) { _, now in
                    switch now {
                    case .background: model.sceneChanged(background: true)
                    case .inactive: model.sceneInactive()
                    default: model.sceneChanged(background: false)
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav

    var body: some View {
        if model.mode == .client { ClientRootView() } else { standalone }
    }

    private var standalone: some View {
        NavigationStack(path: $nav.path) {
            Group {
                if model.machines.isEmpty { WelcomeView() } else { ThreadListView() }
            }
            .navigationDestination(for: String.self) { ThreadView(threadId: $0) }
        }
        .overlay(alignment: .top) {
            if let a = model.announcement { AnnouncementBannerView(banner: a).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .animation(.easeOut(duration: 0.2), value: model.announcement)
        .alert("Tell you when an agent needs you?", isPresented: $model.askNotifications) {
            Button("Allow notifications") { model.allowNotifications() }
            Button("Not now", role: .cancel) { model.declineNotifications() }
        } message: {
            Text("While the app is awake in the background it can send a notification when an agent asks for permission or makes an announcement. Each kind has its own switch in Settings. iOS asks next.")
        }
        .fullScreenCover(item: $model.viewing) { PictureViewer(picture: $0) }
        .sheet(item: $nav.sheet) { sheet in
            switch sheet {
            case .settings: SettingsView()
            case .addMachine: AddMachineView()
            case .handoff(let sample): HandoffView(sample: sample)
            case .screen(let id): ScreenView(threadId: id)
            case .key: KeySheet()
            case .newSession: NewSessionView()
            }
        }
    }
}

/// An announcement: what an agent said that must be heard wherever the person is. Tapping it opens its thread.
struct AnnouncementBannerView: View {
    @EnvironmentObject var model: AppModel
    let banner: AnnouncementBanner
    var body: some View {
        Button { model.openAnnouncement() } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "megaphone.fill").foregroundStyle(Color.accentColor).padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(banner.text).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { model.dismissAnnouncement() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(IconPress()).accessibilityLabel("Dismiss")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.horizontal, 12).padding(.top, 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Announcement from \(banner.name): \(banner.text)")
        .accessibilityHint("Opens that thread")
    }
}

/// First launch: the phone has a key, no machine yet.
struct WelcomeView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "waveform")
                    .font(.system(size: 34, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 72, height: 72).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
                    .padding(.top, 24)
                Text("Herdr Voice").font(.largeTitle.bold())
                Text("Talk to the coding agents running on your computers. This phone connects to each computer over SSH, so nothing in between needs to be set up.")
                    .font(.body).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 10) {
                    Text("This phone's key").font(.headline)
                    Text("It stays on this phone and is the only thing a computer needs to trust. You will add the line below to the account's ~/.ssh/authorized_keys.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    KeyCard()
                }
                .padding(16).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                Button { nav.sheet = .addMachine } label: { Text("Add a machine") }
                    .buttonStyle(FilledCapsule())
            }
            .padding(.horizontal, 20).padding(.bottom, 32)
        }
        .background(Theme.page)
        .navigationBarHidden(true)
    }
}

/// The public key on its own, for the Settings link and for a reminder in the add-machine flow.
struct KeySheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView { KeyCard().padding(20) }
                .background(Theme.page)
                .navigationTitle("This phone's key").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

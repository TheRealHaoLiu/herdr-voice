import SwiftUI
import HerdrVoiceCore

/// English follows the iPhone's own settings (a sample to hear it); Chinese is read with a voice chosen here.
struct VoicesView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Text("English is read in the voice chosen in the iPhone's settings: Settings, Accessibility, Read & Speak, Voices. To change it, change it there.")
                    .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("voices-help")
                Button { model.playEnglishSample() } label: { Label("Play an English sample", systemImage: "play.circle") }
                    .accessibilityIdentifier("english-voice-sample")
            } header: { Text("English voice") }
            Section { chineseVoices } header: { Text("Chinese voice") }
        }
        .navigationTitle("Voices").navigationBarTitleDisplayMode(.inline)
    }

    /// One voice row: a tap chooses it, the button beside it plays a sample.
    private func row(_ v: VoiceOption, chosen: Bool, detail: String, id: String, choose: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(action: choose) {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(v.name).font(.body).foregroundStyle(.primary)
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { model.playSample(v) } label: { Label("Play", systemImage: "play.circle").labelStyle(.iconOnly).font(.title2) }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel("Play a sample of \(v.name)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    /// The Chinese voices installed on the phone: the better ones first, one tap to choose, a button to hear each.
    @ViewBuilder private var chineseVoices: some View {
        let installed = ChineseVoices.list(Speaker.installedVoices())
        let current = model.effectiveChineseVoice
        Text("Reads Chinese in a reply.").font(.footnote).foregroundStyle(.secondary).id("chinese")
        if installed.isEmpty {
            Label("This phone has no Chinese voice. Chinese in a reply would not be read properly.", systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("no-chinese-voice")
        }
        ForEach(installed) { v in
            row(v, chosen: current?.id == v.id, detail: "\(v.kind) · \(v.qualityName)", id: "chinese-voice-\(v.id)") { model.chineseVoiceId = v.id }
        }
        Text("More voices are downloaded in the phone's own Settings app: Accessibility, then Spoken Content (newer iOS versions call it Read & Speak), then Voices, then Chinese. The menu names can differ a little between iOS versions. A voice marked Enhanced or Premium sounds better and is a larger download.")
            .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("chinese-voice-help")
    }
}

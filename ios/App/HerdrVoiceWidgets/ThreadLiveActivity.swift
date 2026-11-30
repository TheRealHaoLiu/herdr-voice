import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct HerdrVoiceWidgetsBundle: WidgetBundle {
    var body: some Widget { ThreadLiveActivity() }
}

private extension ThreadActivityAttributes.ContentState {
    var stateColor: Color {
        if paused { return .gray }
        switch state {
        case "blocked", "error": return .orange
        case "working": return .blue
        case "done": return .green
        default: return .secondary
        }
    }
    /// The island's small symbol.
    var icon: String {
        if speaking { return "waveform" }
        if permission != nil { return "hand.raised.fill" }
        return paused ? "pause.fill" : "bubble.left.fill"
    }
}

/// One button of the activity.
private struct Btn: Identifiable {
    enum Kind { case allow, deny, hush, stop }
    let kind: Kind
    var id: Kind { kind }
    var title: String {
        switch kind { case .allow: return "Allow"; case .deny: return "Deny"; case .hush: return "Hush"; case .stop: return "Stop" }
    }
    var symbol: String {
        switch kind { case .allow: return "checkmark"; case .deny: return "xmark"; case .hush: return "speaker.slash.fill"; case .stop: return "stop.fill" }
    }
    var tint: Color {
        switch kind { case .allow: return .green; case .deny: return .red; case .hush, .stop: return .gray }
    }
}

private extension ThreadActivityAttributes.ContentState {
    /// The buttons the activity shows, in two groups: the answer to a permission question, and the one more button. Allow
    /// and Deny come only where the app said the request is shown beside them.
    func answerButtons(island: Bool) -> [Btn] {
        guard permission != nil, island ? answersInIsland : answersOnLockScreen else { return [] }
        return [Btn(kind: .allow), Btn(kind: .deny)]
    }
    /// The request text, where Allow and Deny are offered.
    func request(island: Bool) -> String? { answerButtons(island: island).isEmpty ? nil : permission }
    var otherButtons: [Btn] {
        if extra == "hush" { return [Btn(kind: .hush)] }
        if extra == "stop" { return [Btn(kind: .stop)] }
        return []
    }
}

private struct ActionButton: View {
    let btn: Btn
    var iconOnly = false
    /// An answer is on its way: Allow and Deny cannot be pressed again.
    var answering = false

    private var label: some View {
        Label(btn.title, systemImage: btn.symbol)
            .labelStyle(CardLabelStyle(iconOnly: iconOnly))
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: !iconOnly, vertical: false)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
    }

    var body: some View {
        switch btn.kind {
        case .allow: Button(intent: AllowIntent()) { label }.buttonStyle(.borderedProminent).tint(btn.tint).disabled(answering)
        case .deny: Button(intent: DenyIntent()) { label }.buttonStyle(.borderedProminent).tint(btn.tint).disabled(answering)
        case .hush: Button(intent: HushIntent()) { label }.buttonStyle(.borderedProminent).tint(btn.tint)
        case .stop: Button(intent: StopAgentIntent()) { label }.buttonStyle(.borderedProminent).tint(btn.tint)
        }
    }
}

private struct CardLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon } else { HStack(spacing: 5) { configuration.icon; configuration.title } }
    }
}

/// The buttons. They go in one row with their labels when that fits; else in two rows (answers, then the rest); else as
/// symbols only (each still named for VoiceOver). A label is never cut short.
private struct Actions: View {
    let state: ThreadActivityAttributes.ContentState
    /// In the expanded island the height is short: two rows run off its bottom at any text size, so there it is one row,
    /// with labels when they fit and symbols only when not.
    var island = false

    private func row(_ buttons: [Btn], iconOnly: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(buttons) { ActionButton(btn: $0, iconOnly: iconOnly, answering: state.answering).accessibilityLabel($0.title) }
        }
    }

    var body: some View {
        let a = state.answerButtons(island: island), o = state.otherButtons
        if a.isEmpty && o.isEmpty { EmptyView() }
        else {
            ViewThatFits(in: .horizontal) {
                row(a + o, iconOnly: false)
                if !island {
                    VStack(spacing: 6) {
                        if !a.isEmpty { row(a, iconOnly: false) }
                        if !o.isEmpty { row(o, iconOnly: false) }
                    }
                }
                row(a + o, iconOnly: true)
            }
        }
    }
}

/// The waiting request, above Allow and Deny. Long text was cut by the app with its start kept; past `lines` the end is cut.
private struct RequestText: View {
    let text: String
    let lines: Int
    var body: some View {
        Text(text)
            .font(.system(.subheadline, design: .monospaced))
            .lineLimit(lines)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Asks: \(text)")
    }
}

private struct LockScreenView: View {
    let attributes: ThreadActivityAttributes
    let state: ThreadActivityAttributes.ContentState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(attributes.threadName).font(.headline).lineLimit(1)
            if let r = state.request(island: false) { RequestText(text: r, lines: 4) }
            Actions(state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .widgetURL(URL(string: state.openURL))
    }
}

struct ThreadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ThreadActivityAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Color(.secondarySystemBackground))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.threadName).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let r = context.state.request(island: true) { RequestText(text: r, lines: 2) }
                        Actions(state: context.state, island: true)
                    }
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                Image(systemName: context.state.icon).foregroundStyle(context.state.stateColor)
            } compactTrailing: {
                Text(context.attributes.threadName).font(.caption2.weight(.semibold)).lineLimit(1).frame(maxWidth: 64)
            } minimal: {
                Image(systemName: context.state.icon).foregroundStyle(context.state.stateColor)
            }
            .widgetURL(URL(string: context.state.openURL))
        }
    }
}

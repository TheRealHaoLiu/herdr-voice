import SwiftUI
import UIKit

/// The look: a messaging app on system colours (so light and dark follow the phone), blue accent.
enum Theme {
    static var page: Color { Color(.systemGroupedBackground) }
    static var card: Color { Color(.secondarySystemGroupedBackground) }
    static var line: Color { Color(.separator) }

    static func sectionColor(_ s: ThreadSection) -> Color {
        switch s {
        case .needsYou: return Color(.systemRed)
        case .starting: return Color(.systemBlue)
        case .done: return Color(.systemGreen)
        case .working: return Color(.systemOrange)
        case .idle: return Color(.systemGray)
        }
    }

    static func stateColor(_ state: String) -> Color {
        switch state {
        case "working": return Color(.systemOrange)
        case "starting": return Color(.systemBlue)
        case "blocked", "error": return Color(.systemRed)
        case "done": return Color(.systemGreen)
        default: return Color(.systemGray)
        }
    }
}

/// Screens that open over the thread list.
enum Sheet: Identifiable, Equatable {
    case settings, addMachine, handoff(sample: Bool), screen(String), key, newSession
    var id: String {
        switch self {
        case .settings: return "settings"
        case .addMachine: return "add"
        case .handoff(let s): return "handoff\(s)"
        case .screen(let t): return "screen\(t)"
        case .key: return "key"
        case .newSession: return "newsession"
        }
    }
}

/// Where the interface is: kept in one place so a debug script can drive it.
@MainActor
final class Nav: ObservableObject {
    static let shared = Nav()
    @Published var path: [String] = []
    @Published var sheet: Sheet?
    /// Debug driver only: a settings section to scroll to when the sheet opens.
    @Published var settingsScrollTo: String?
}

func timeText(_ ms: Int64) -> String {
    guard ms > 0 else { return "" }
    let d = Date(timeIntervalSince1970: Double(ms) / 1000)
    let cal = Calendar.current
    if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
    return d.formatted(date: .abbreviated, time: .omitted)
}

/// A white-on-accent filled capsule used for the main actions.
struct FilledCapsule: ButtonStyle {
    var color: Color = .accentColor
    var height: CGFloat = 52
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(color.opacity(configuration.isPressed ? 0.62 : 1), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(configuration.isPressed ? 0.9 : 0), lineWidth: 3))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// An icon button that shows it is pressed: it shrinks and dims while the finger is on it.
struct IconPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.45 : 1)
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct OutlinedCapsule: ButtonStyle {
    var height: CGFloat = 52
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.22 : 0), in: Capsule())
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().stroke(configuration.isPressed ? Color.accentColor : Color(.systemGray3), lineWidth: configuration.isPressed ? 3 : 1))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// The phone's public key with a copy button. Only the public line is ever shown.
struct KeyCard: View {
    @EnvironmentObject var model: AppModel
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let p = model.keyProblem {
                Text(p).foregroundStyle(.red)
            } else {
                Text(model.publicKeyLine)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    Text(model.fingerprint).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 12)
                    Button {
                        UIPasteboard.general.string = model.publicKeyLine
                        copied = true
                        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); copied = false }
                    } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(.bordered).controlSize(.regular)
                }
            }
        }
    }
}

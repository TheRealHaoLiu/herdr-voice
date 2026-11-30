import SwiftUI
import HerdrVoiceCore

// what a thread shows while its session starts and in its header.

/// A session whose program has started but not reported yet. When its screen is a question with a list of choices, the card
/// shows the question and the choices in the program's own words; a tap moves the program's selection there, checks it and
/// presses Enter. Nothing spoken or typed answers it. A screen that is not such a question is shown as it is, read-only.
struct StartCard: View {
    @EnvironmentObject var model: AppModel
    let threadId: String

    var body: some View {
        let screen = model.startScreens[threadId]
        let busy = model.answering.contains(threadId)
        VStack(alignment: .leading, spacing: 12) {
            switch screen {
            case .question(let q)?:
                Label("The agent program is asking", systemImage: "questionmark.bubble.fill").font(.headline).foregroundStyle(Color.accentColor)
                if !q.detail.isEmpty {
                    Text(q.detail.joined(separator: "\n")).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("start-detail")
                }
                Text(q.title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("start-question")
                VStack(spacing: 10) {
                    ForEach(Array(q.choices.enumerated()), id: \.offset) { i, choice in
                        Button { model.answerQuestion(threadId, choose: i) } label: {
                            HStack(spacing: 8) {
                                if i == q.selected { Image(systemName: "chevron.right.circle.fill").font(.footnote) }
                                Text(choice).multilineTextAlignment(.leading)
                            }
                        }
                        .buttonStyle(OutlinedCapsule(height: 48))
                        .contentShape(Capsule())
                        .accessibilityIdentifier("start-choice-\(i + 1)")
                    }
                }
                .disabled(busy)
                Text(busy ? "Moving the selection and checking it…" : "Tap a choice. The app moves the program's selection there, checks the screen, and only then presses Enter. Speaking or typing does not answer it.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let why = model.startNotes[threadId] {
                    Label(why, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("start-note")
                }
            case .other(let text)?:
                Label("This session is starting", systemImage: "hourglass").font(.headline).foregroundStyle(Color.accentColor)
                ScrollView {
                    Text(text).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(maxHeight: 150)
                .padding(10).background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("start-screen")
                Text("The app cannot read this as a question. The session waits for an answer at the machine, or goes on by itself.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("start-waits")
            case nil:
                HStack(spacing: 10) { ProgressView(); Text("Starting the agent program…").font(.subheadline).foregroundStyle(.secondary) }
            }
        }
        .padding(16)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14).padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("start-card")
    }
}

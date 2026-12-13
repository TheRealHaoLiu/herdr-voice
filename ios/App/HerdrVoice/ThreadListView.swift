import SwiftUI
import HerdrVoiceCore

struct ThreadListView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    @State private var deleting: ThreadRow?

    var body: some View {
        let rows = model.rows
        VStack(spacing: 0) {
            Picker("View", selection: $model.listMode) {
                ForEach(ThreadListMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 10)
            LinkNotices()
            List {
                switch model.listMode {
                case .status: statusSections(rows)
                case .hierarchy: hierarchySection(rows)
                }
                if model.listMode != .hierarchy { machinesWithoutSessions(rows) }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Theme.page)
        .navigationTitle("Herdr Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { MuteButton() }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { nav.sheet = .newSession } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New session").accessibilityIdentifier("new-session")
                Button { nav.sheet = .settings } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
            }
        }
        .confirmationDialog("Delete this thread's messages?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { row in
            Button("Delete for every device", role: .destructive) { Task { await model.deleteThread(row.id) } }
        } message: { _ in
            Text("Its messages and attached files are removed from the machine. The agent keeps running.")
        }
    }

    /// Machines that have no sessions, in every view: connected and empty, or why they cannot be reached (C11).
    @ViewBuilder private func machinesWithoutSessions(_ rows: [ThreadRow]) -> some View {
        let have = Set(rows.map(\.machineId))
        let empty = model.machines.filter { !have.contains($0.id) }
        if !empty.isEmpty {
            Section {
                ForEach(empty) { m in MachineRow(machine: m) }
            } header: { Text("Machines with no sessions").font(.subheadline.weight(.semibold)).textCase(nil) }
        }
    }

    @ViewBuilder private func statusSections(_ rows: [ThreadRow]) -> some View {
        ForEach(ThreadSection.allCases, id: \.self) { sec in
            let inSec = rows.filter { $0.section == sec }
            if !inSec.isEmpty {
                Section {
                    ForEach(inSec) { rowLink($0) }
                } header: { Text(sec.title).font(.subheadline.weight(.semibold)).textCase(nil) }
            }
        }
    }

    /// The tree: machine, Herdr space, tab, threads. Each level folds; the folds are remembered (C4).
    @ViewBuilder private func hierarchySection(_ rows: [ThreadRow]) -> some View {
        let nodes = HierarchyTree.nodes(machines: model.machines, rows: rows, folded: model.folded)
        Section {
            ForEach(nodes) { node in
                switch node.kind {
                case .thread(let r): rowLink(r, depth: node.depth)
                case .empty(let mid):
                    if let m = model.machine(mid) { MachineRow(machine: m, nested: true).listRowInsets(EdgeInsets(top: 4, leading: 16 + 22, bottom: 4, trailing: 16)) }
                default: groupRow(node)
                }
            }
        }
    }

    private func groupRow(_ node: TreeNode) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { model.toggleFold(node.id) } } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(node.isFolded ? 0 : 90)).frame(width: 14)
                Image(systemName: icon(node)).foregroundStyle(Color.accentColor).frame(width: 22)
                Text(node.title).font(node.depth == 0 ? .headline : .subheadline.weight(.semibold)).lineLimit(1)
                if case .machine(let mid) = node.kind, let m = model.machine(mid) {
                    Circle().fill(MachineRow.color(model.machineLine(m).tone)).frame(width: 8, height: 8)
                }
                Spacer(minLength: 8)
                if node.count > 0 {
                    Text("\(node.count)").font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 1).background(Color(.tertiarySystemFill), in: Capsule())
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 12 + CGFloat(node.depth) * 20, bottom: 6, trailing: 16))
        .accessibilityLabel("\(node.title), \(node.isFolded ? "folded" : "open"), \(node.count) sessions")
        .accessibilityHint("Folds or opens it")
        .accessibilityIdentifier("fold-\(node.id)")
    }

    private func icon(_ node: TreeNode) -> String {
        switch node.kind {
        case .machine: return "desktopcomputer"
        case .space: return "square.stack.3d.up"
        default: return "rectangle.stack"
        }
    }

    private func rowLink(_ row: ThreadRow, depth: Int = 0) -> some View {
        NavigationLink(value: row.id) { ThreadRowView(row: row) }
            .listRowInsets(depth == 0 ? nil : EdgeInsets(top: 6, leading: 12 + CGFloat(depth) * 20, bottom: 6, trailing: 16))
            // a swipe to the left: Heard first, so a full swipe marks every line heard; Delete behind it asks first
            .swipeActions(edge: .trailing) {
                if row.unheard > 0 { Button { model.markAllHeard(row.id) } label: { Label("Heard", systemImage: "checkmark") }.tint(.accentColor) }
                Button(role: .destructive) { deleting = row } label: { Label("Delete", systemImage: "trash") }
            }
            .swipeActions(edge: .leading) {
                Button { model.toggleFavourite(row.id) } label: {
                    Label(model.isFavourite(row.id) ? "Unstar" : "Star", systemImage: model.isFavourite(row.id) ? "star.slash" : "star")
                }.tint(.yellow)
            }
    }
}

/// A machine with no sessions: it says it is connected and empty, or says why it cannot be reached (C11).
struct MachineRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    let machine: SavedMachine
    var nested = false

    static func color(_ t: AppModel.Tone) -> Color {
        switch t { case .good: return .green; case .waiting: return .orange; case .bad: return .red }
    }

    var body: some View {
        let line = model.machineLine(machine)
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(Self.color(line.tone)).frame(width: 10, height: 10).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                if !nested { Text(machine.name).font(.headline).lineLimit(1) }
                Text(line.text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if line.tone == .bad, !isKeyProblem {
                    Button("Try again") { model.retry(machine.id) }.font(.subheadline.weight(.semibold)).padding(.top, 2)
                        .buttonStyle(.borderless)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { nav.sheet = .settings }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("machine-\(machine.name)")
    }

    private var isKeyProblem: Bool {
        switch model.status[machine.id] ?? .connecting { case .refused, .hostKeyChanged: return true; default: return false }
    }
}

struct ThreadRowView: View {
    @EnvironmentObject var model: AppModel
    let row: ThreadRow
    private var starred: Bool { model.isFavourite(row.id) }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(Theme.sectionColor(row.section)).frame(width: 10, height: 10).padding(.top, 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name).font(.headline).fontWeight(row.unheard > 0 ? .bold : .semibold).lineLimit(1)
                Text("\(row.machineName) · \(row.stateText)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let last = row.lastLine {
                    Text((last.who == .me ? "You: " : "") + last.words)
                        .font(.subheadline).lineLimit(2)
                        .foregroundStyle(row.unheard > 0 ? Color.primary : Color.secondary)
                        .padding(.top, 1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 6) {
                    Text(timeText(row.lastAt)).font(.footnote).foregroundStyle(.secondary)
                    Button { model.toggleFavourite(row.id) } label: {
                        Image(systemName: starred ? "star.fill" : "star").font(.body).foregroundStyle(starred ? Color.yellow : Color.secondary)
                            .frame(width: 30, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(starred ? "Take the star off" : "Star this thread")
                    .accessibilityIdentifier("row-star")
                }
                if row.unheard > 0 {
                    Text("\(row.unheard)").font(.footnote.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(Color.accentColor, in: Capsule())
                        .accessibilityLabel("\(row.unheard) not heard")
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

/// What is wrong with a machine's link, as a line above the list. A machine with no sessions says it in the list
/// itself (`MachineRow`), so only the machines that have sessions are repeated here.
struct LinkNotices: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    @Environment(\.openURL) private var openURL
    var body: some View {
        let have = Set(model.rows.map(\.machineId))
        let waiting = model.machines.filter { model.status[$0.id] == .localNetwork }
        VStack(spacing: 6) {
            if !waiting.isEmpty { LocalNetworkCard(names: waiting.map(\.name)) }
            ForEach(model.machines) { m in
                switch model.status[m.id] ?? .connecting {
                case .online, .connecting, .localNetwork: EmptyView()
                case .refused:
                    notice("\(m.name) does not accept this phone's key yet. Add the key shown in Settings to \(m.address).", .red)
                case .hostKeyChanged:
                    notice("\(m.name) presented a different host key than the one you accepted. Open Settings to review it.", .red)
                case .failed(let why):
                    if have.contains(m.id) { notice("\(m.name): \(why)", .orange) }
                }
            }
            if let h = model.hearingNotice { notice(h, model.hearing == .loading ? .orange : .red) }
            if let b = model.banner { notice(b, .blue) }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, model.machines.isEmpty ? 0 : 4)
    }
    private func notice(_ text: String, _ color: Color) -> some View {
        Text(text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .onTapGesture { nav.sheet = .settings }
    }
}

/// B1: the first connection failed the way it does while iOS has not allowed local network access. Says so, offers
/// Retry and the Settings page, and the app tries again by itself when it comes back to the front.
struct LocalNetworkCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    var names: [String]
    var onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Waiting for local network access", systemImage: "wifi.exclamationmark").font(.headline).foregroundStyle(Color(.systemOrange))
            Text(LocalNetwork.explanation).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if !names.isEmpty { Text("Not reached yet: \(names.joined(separator: ", "))").font(.footnote).foregroundStyle(.secondary) }
            HStack(spacing: 10) {
                Button { if let onRetry { onRetry() } else { model.wake() } } label: { Text("Retry") }
                    .buttonStyle(FilledCapsule(height: 44)).accessibilityIdentifier("local-network-retry")
                Button { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } } label: { Text("Open Settings") }
                    .buttonStyle(OutlinedCapsule(height: 44))
            }
        }
        .padding(14)
        .background(Color(.systemOrange).opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }
}

import SwiftUI
import HerdrVoiceCore

/// Adds the other machines herdr-core on the first one knows: pick, read, one confirmation screen, then Add.
struct HandoffView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// Sample data for screenshots: nothing is read or added.
    var sample = false

    enum Stage { case loading, pick, confirm, done }
    @State private var stage = Stage.loading
    @State private var candidates: [MachineView] = []
    @State private var picked: Set<String> = []
    @State private var items: [HandoffItem] = []
    @State private var problem: String?
    @State private var results: [String] = []
    @State private var working = false

    private var first: SavedMachine? { model.machines.first { model.status[$0.id] == .online } }

    var body: some View {
        NavigationStack {
            Form {
                switch stage {
                case .loading: Section { HStack { ProgressView(); Text("Asking \(first?.name ?? "the first machine") which machines it knows…").padding(.leading, 8) } }
                case .pick: pick
                case .confirm: confirm
                case .done: done
                }
                if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.subheadline) } }
            }
            .safeAreaInset(edge: .bottom) { if stage == .confirm { addBar } }
            .navigationTitle("Add other machines").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(stage == .done ? "Close" : "Cancel") { dismiss() } } }
            .disabled(working)
            .overlay { if working { ProgressView().controlSize(.large) } }
        }
        .task { await load() }
    }

    private var pick: some View {
        Group {
            Section {
                if candidates.isEmpty { Text("There are no other machines to add.").foregroundStyle(.secondary) }
                ForEach(candidates, id: \.name) { c in
                    Toggle(isOn: Binding(get: { picked.contains(c.name) }, set: { if $0 { picked.insert(c.name) } else { picked.remove(c.name) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).font(.body)
                            Text(c.host).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Known to \(first?.name ?? "the first machine")") } footer: {
                Text("Nothing is added yet. The next screen shows exactly what will change.")
            }
            Section { Button("Review") { Task { await review() } }.disabled(picked.isEmpty) }
        }
    }

    private var confirm: some View {
        Group {
            Section {
                Text("This phone's key will be added to the account shown for each machine, in its ~/.ssh/authorized_keys. A copy of the file as it was is kept next to it.")
                    .font(.subheadline)
            } header: { Text("Please check") }
            ForEach($items) { $item in
                Section {
                    Toggle(isOn: $item.selected) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.view.name).font(.headline)
                            if let d = item.discovery {
                                Text("Account \(d.account)").font(.subheadline)
                            }
                        }
                    }.disabled(item.discovery == nil)
                    if let d = item.discovery {
                        LabeledContent("Host") { Text(d.host).foregroundStyle(.secondary) }
                        LabeledContent("Addresses") { Text(d.addresses.isEmpty ? "none found" : d.addresses.joined(separator: "\n")).multilineTextAlignment(.trailing).foregroundStyle(.secondary) }
                        ForEach(d.hostKeys, id: \.fingerprint) { k in
                            LabeledContent(k.algorithm.replacingOccurrences(of: "ssh-", with: "")) {
                                Text(k.fingerprint).font(.system(.footnote, design: .monospaced)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let p = item.problem { Label(p, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red) }
                }
            }
            Section {
                Button("Back", role: .cancel) { stage = .pick }
            }
        }
    }

    /// The Add button stays in view under the list on the confirmation screen.
    private var addBar: some View {
        let n = items.filter { $0.selected && $0.discovery != nil }.count
        return Button { Task { await add() } } label: {
            Text("Add this phone's key to \(n) account\(n == 1 ? "" : "s")")
        }
        .buttonStyle(FilledCapsule())
        .disabled(n == 0).opacity(n == 0 ? 0.5 : 1)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private var done: some View {
        Section {
            ForEach(results, id: \.self) { Text($0).font(.subheadline) }
            Button("Done") { dismiss() }
        } header: { Text("Result") } footer: {
            Text("The phone now connects to each machine directly, with the host keys read above pinned. If none of a machine's addresses works from here, open it in Settings and enter one.")
        }
    }

    // MARK: steps

    private func load() async {
        if sample {
            candidates = []
            items = Self.sampleItems
            stage = .confirm
            return
        }
        guard let f = first else { problem = "Connect a machine first."; stage = .pick; return }
        do { candidates = try await model.handoffCandidates(via: f.id); picked = Set(candidates.map(\.name)); stage = .pick }
        catch { problem = plain(error); stage = .pick }
    }

    private func review() async {
        guard let f = first else { return }
        working = true; defer { working = false }
        var out: [HandoffItem] = []
        for c in candidates where picked.contains(c.name) { out.append(await model.discover(via: f.id, c)) }
        items = out; stage = .confirm
    }

    private func add() async {
        guard let f = first else { return }
        working = true; defer { working = false }
        results = await model.addThroughFirst(via: f.id, items: items)
        stage = .done
    }

    static var sampleItems: [HandoffItem] {
        func mv(_ n: String, _ h: String) -> MachineView {
            let json = #"{"name":"\#(n)","target":"\#(n)","id":"c-\#(n)","host":"\#(h)","version":"0.1.22","state":"online","via":true}"#
            return try! JSONDecoder().decode(MachineView.self, from: Data(json.utf8))
        }
        let key = "hostkey=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILkFXZ61qzjVtXFr09YTIxZ1o2Fq7bZ8KmXbXHX7hy6F"
        return [
            HandoffItem(view: mv("workstation", "workstation.example"),
                        discovery: KeyHandoff.parseDiscovery("account=user\nhost=workstation\naddr=192.0.2.21\n\(key)")),
            HandoffItem(view: mv("laptop", "laptop.example"),
                        discovery: KeyHandoff.parseDiscovery("account=user\nhost=laptop\naddr=192.0.2.34\naddr=198.51.100.7\n\(key)")),
            HandoffItem(view: mv("media-box", "media-box.example"), discovery: nil,
                        problem: "Could not read this machine through the first one.", selected: false),
        ]
    }
}

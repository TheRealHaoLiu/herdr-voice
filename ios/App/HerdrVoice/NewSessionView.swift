import SwiftUI
import HerdrVoiceCore

/// starts an agent in a new terminal on a machine: which machine, which folder (a recent one or a typed path that is
/// checked to exist), which agent program (the ones found on that machine), an optional name and an optional first message.
/// The agent is started in the program's ordinary permission mode: there is no choice here, and no flag, that turns
/// permission checks off.
struct NewSessionView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    @Environment(\.dismiss) private var dismiss

    @State private var machineId = ""
    @State private var folder = ""
    @State private var name = ""
    @State private var first = ""
    @State private var programId = ""
    @State private var programs: [FoundProgram] = []
    @State private var loadingPrograms = false
    @State private var programsProblem: String?
    @State private var recents: [String] = []
    @State private var placementChoice = "none"
    @State private var working = false
    @State private var problem: String?
    @FocusState private var folderFocus: Bool

    private var online: [SavedMachine] { model.machines.filter { model.status[$0.id] == .online } }
    private var layout: HerdrLayout? { model.layouts[machineId] }

    /// Choices for where the session goes in Herdr's window. Herdr's own guide documents that a terminal carrying
    /// `herdr.space` and `herdr.tab` labels shows up there and that an unknown id becomes a new space or tab; the choice is
    /// only offered where that machine has a Herdr window (its `herdr-app` note exists).
    private var placements: [(id: String, title: String)] {
        guard let l = layout else { return [] }
        return [("none", "Not placed in Herdr"), ("space", "In a new space")] + l.spaces.map { ("tab:" + $0.id, "In a new tab of \($0.name)") }
    }
    private func placement() -> Placement {
        if placementChoice == "space" { return .newSpace }
        if placementChoice.hasPrefix("tab:") { return .newTab(spaceId: String(placementChoice.dropFirst(4))) }
        return .none
    }

    var body: some View {
        NavigationStack {
            Form {
                if online.isEmpty {
                    Section { Text("No machine is connected. Open Settings to add one or wait for it to connect.").foregroundStyle(.secondary) }
                } else {
                    machineSection
                    folderSection
                    programSection
                    Section {
                        TextField("Optional, for example fix the login", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("session-name")
                    } header: { Text("Name") } footer: { Text("Shown in the list. Herdr allows lower case letters, digits, dash, underscore and dot; the rest is adjusted.") }
                    Section {
                        TextField("Optional: what should it do first?", text: $first, axis: .vertical).lineLimit(2...6)
                            .accessibilityIdentifier("session-first")
                    } header: { Text("First message") } footer: { Text("Sent once the agent has started, with the standing instruction for the voice.") }
                    if placements.count > 1 {
                        Section {
                            Picker("Where in Herdr", selection: $placementChoice) { ForEach(placements, id: \.id) { Text($0.title).tag($0.id) } }
                                .accessibilityIdentifier("session-placement")
                        } footer: { Text("Herdr's window shows a terminal that carries its space and tab labels. The app never writes Herdr's own note.") }
                    }
                    Section {
                        Text("The agent starts in its ordinary permission mode. A mode that skips permission checks is not offered.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let problem {
                        Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.subheadline)
                            .accessibilityIdentifier("session-problem") }
                    }
                    Section {
                        Button { Task { await start() } } label: { Text(working ? "Starting…" : "Start the session") }
                            .buttonStyle(FilledCapsule(height: 50))
                            .disabled(working || program == nil || folder.trimmingCharacters(in: .whitespaces).isEmpty)
                            .accessibilityIdentifier("session-start")
                    }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            .navigationTitle("New session").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .disabled(working)
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { if machineId.isEmpty { machineId = online.first?.id ?? "" } }
        .task(id: machineId) { await loadMachine() }
        #if DEBUG
        .task { await debugFill() }
        #endif
    }

    private var program: FoundProgram? { programs.first { $0.id == programId } ?? programs.first }

    private var machineSection: some View {
        Section {
            Picker("Machine", selection: $machineId) { ForEach(online) { Text($0.name).tag($0.id) } }
                .accessibilityIdentifier("session-machine")
        }
    }

    private var folderSection: some View {
        Section {
            TextField("~/work/project", text: $folder).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($folderFocus).accessibilityIdentifier("session-folder")
            if !recents.isEmpty {
                ForEach(recents.prefix(5), id: \.self) { f in
                    Button { folder = f; folderFocus = false } label: {
                        HStack {
                            Image(systemName: "folder").foregroundStyle(Color.accentColor)
                            Text(f).font(.system(.footnote, design: .monospaced)).lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 0)
                            if folder == f { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                    }.buttonStyle(.plain)
                }
            }
        } header: { Text("Folder") } footer: { Text("A recent folder, or type a path on that machine. It is checked to exist before anything starts.") }
    }

    private var programSection: some View {
        Section {
            if loadingPrograms { HStack { ProgressView(); Text("Looking for agent programs…").foregroundStyle(.secondary) } }
            else if programs.isEmpty {
                Text(programsProblem ?? "No agent program (Claude Code, Codex or opencode) was found on this machine.").foregroundStyle(.secondary)
            } else {
                Picker("Agent", selection: Binding(get: { program?.id ?? "" }, set: { programId = $0 })) {
                    ForEach(programs) { Text($0.program.title).tag($0.id) }
                }.accessibilityIdentifier("session-program")
            }
        } header: { Text("Agent program") }
    }

    private func loadMachine() async {
        guard !machineId.isEmpty, let vm = model.machineVM(machineId) else { return }
        loadingPrograms = true; programsProblem = nil; programs = []
        defer { loadingPrograms = false }
        do {
            programs = try await vm.programs()
            if !programs.contains(where: { $0.id == programId }) { programId = programs.first(where: { $0.program == .claudeCode })?.id ?? programs.first?.id ?? "" }
        } catch { programsProblem = plain(error) }
        let mine = Store.recentFolders[machineId] ?? []
        let seen = (try? await vm.recentFolders()) ?? []
        recents = (mine + seen.filter { !mine.contains($0) })
        if folder.isEmpty { folder = recents.first ?? "~" }
        if !placements.contains(where: { $0.id == placementChoice }) { placementChoice = "none" }
        hvLog("new session: \(programs.map(\.program.rawValue).joined(separator: ",")) found, \(recents.count) recent folders")
    }

    private func start() async {
        guard let program else { return }
        working = true; problem = nil
        defer { working = false }
        do {
            let tid = try await model.startSession(machineId: machineId, program: program, folder: folder, name: name,
                                                   firstMessage: first, placement: placement())
            nav.sheet = nil
            nav.path = [tid]
        } catch let e as VoiceMachine.SessionError {
            problem = e.description
        } catch { problem = plain(error) }
    }

    #if DEBUG
    /// The debug driver can fill the form: `-hv-newsession "<folder>|<name>|<first message>|<placement>"`.
    private func debugFill() async {
        guard let v = DebugScript.value("-hv-newsession") ?? DebugScript.pendingNewSession else { return }
        DebugScript.pendingNewSession = nil
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let p = v.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if p.count > 0, !p[0].isEmpty { folder = p[0] }
        if p.count > 1 { name = p[1] }
        if p.count > 2 { first = p[2] }
        if p.count > 3, !p[3].isEmpty { placementChoice = p[3] }
    }
    #endif
}

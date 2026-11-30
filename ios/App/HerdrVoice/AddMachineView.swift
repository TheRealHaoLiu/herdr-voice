import SwiftUI
import HerdrVoiceCore

/// Adds a machine by hand: address and account, the host key shown once and accepted, then this phone's key
/// to put in that account's authorized_keys, then a first sign-in to prove it works.
struct AddMachineView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var nav: Nav
    @Environment(\.dismiss) private var dismiss

    enum Step { case address, hostKey, key, done }
    @State private var step = Step.address
    @State private var address = ""
    @State private var user = ""
    @State private var hostKey: HostKeyInfo?
    @State private var working = false
    @State private var problem: String?
    @State private var hello: HelloInfo?
    /// The failure looks like missing local network access (B1): explained, with Retry; retried when the app comes back.
    @State private var blocked = false
    @Environment(\.scenePhase) private var scene

    private var endpoint: SSHEndpoint? {
        let a = address.trimmingCharacters(in: .whitespaces)
        let u = user.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !u.isEmpty else { return nil }
        var host = a, port = 22
        if let i = a.lastIndex(of: ":"), !a.contains("]"), a.filter({ $0 == ":" }).count == 1, let p = Int(a[a.index(after: i)...]) {
            host = String(a[..<i]); port = p
        }
        return SSHEndpoint(host: host, port: port, user: u)
    }

    var body: some View {
        NavigationStack {
            Form {
                switch step {
                case .address: addressStep
                case .hostKey: hostKeyStep
                case .key: keyStep
                case .done: doneStep
                }
                if blocked {
                    Section { LocalNetworkCard(names: [], onRetry: { Task { if step == .address { await probe() } else { await connect() } } }) }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                } else if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.subheadline) }
                }
            }
            .navigationTitle("Add a machine").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(step == .done ? "Close" : "Cancel") { dismiss() } } }
            .disabled(working)
            .overlay { if working { ProgressView().controlSize(.large) } }
            .onChange(of: scene) { _, now in
                // coming back to the app after the person answered the system's question: try again by itself
                if now == .active, blocked, !working { Task { if step == .address { await probe() } else { await connect() } } }
            }
        }
        #if DEBUG
        .task {
            guard let pre = DebugScript.addPrefill else { return }
            address = pre.address; user = pre.user
            if pre.step != "address" {
                await probe()
                if pre.step == "key" || pre.step == "connect" { step = .key }
                if pre.step == "connect" { await connect() }
            }
        }
        #endif
    }

    private var addressStep: some View {
        Group {
            Section {
                TextField("Address, e.g. example-host or 192.0.2.10", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Account name", text: $user)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("The computer") } footer: {
                Text("The account that runs herdr-core there. Add a port after the address if SSH is not on 22 (example-host:2222).")
            }
            Section {
                Button("Look at this machine") { Task { await probe() } }
                    .disabled(endpoint == nil)
            }
        }
    }

    private var hostKeyStep: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hostKey?.fingerprint ?? "").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Text(hostKey?.algorithm ?? "").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: { Text("This is the machine's host key") } footer: {
                Text("Compare it with what the machine shows for itself (ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub). If you accept, the phone will connect to nothing else at this address.")
            }
            Section {
                Button("Accept this host key") { step = .key; problem = nil }
                Button("Back", role: .cancel) { step = .address }
            }
        }
    }

    private var keyStep: some View {
        Group {
            Section {
                Text("Add this line to ~/.ssh/authorized_keys of \(user) on \(address). Make the folder if it is missing (mode 700) and the file mode 600.")
                    .font(.subheadline)
                KeyCard()
            } header: { Text("Let this phone in") }
            Section {
                Button("I added it: connect") { Task { await connect() } }
                Button("Back", role: .cancel) { step = .hostKey }
            }
        }
    }

    private var doneStep: some View {
        Group {
            Section {
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                Text("herdr-core \(hello?.version ?? "") on \(address).").font(.subheadline).foregroundStyle(.secondary)
            }
            Section {
                Button("Add the other machines through this one") { dismiss(); Task { try? await Task.sleep(nanoseconds: 400_000_000); nav.sheet = .handoff(sample: false) } }
                Button("Done") { dismiss() }
            } footer: { Text("herdr-core on this machine knows the other machines you use. The phone can add itself to them in one step.") }
        }
    }

    private func probe() async {
        guard let ep = endpoint else { return }
        working = true; problem = nil; blocked = false
        defer { working = false }
        do { hostKey = try await model.probeHostKey(ep); step = .hostKey }
        catch {
            if LocalNetwork.looksBlocked(error, host: ep.host) { blocked = true; hvLog("add machine: the connection failed like a missing local network permission (\(plain(error)))") }
            else { problem = "Could not reach \(ep.host): \(Unreachable.reason(error, host: ep.host))" }
        }
    }

    private func connect() async {
        guard let ep = endpoint, let key = hostKey else { return }
        working = true; problem = nil; blocked = false
        defer { working = false }
        do {
            let h = try await model.testConnection(ep, hostKey: key.line)
            hello = h
            model.addMachine(SavedMachine(id: UUID().uuidString, name: h.core.name.isEmpty ? ep.host : h.core.name, host: ep.host, port: ep.port,
                                          user: ep.user, hostKeys: [key.line], coreId: h.core.id))
            step = .done
        } catch SSHError.authenticationFailed {
            problem = "The machine did not accept this phone's key. Check that the line is in \(ep.user)'s ~/.ssh/authorized_keys, on one line."
        } catch {
            if LocalNetwork.looksBlocked(error, host: ep.host) { blocked = true } else { problem = Unreachable.reason(error, host: ep.host) }
        }
    }
}

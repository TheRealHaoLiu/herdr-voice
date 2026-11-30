import Foundation

/// The two channels to one machine's herdr-core over one SSH connection:
/// one for calls and one that carries the event subscription.
public actor MachineLink {
    /// `hc` is looked for on the remote PATH, then in ~/.local/bin.
    public static let defaultHcCommand = #"sh -c 'PATH="$PATH:$HOME/.local/bin"; exec hc connect'"#

    public nonisolated let endpoint: SSHEndpoint
    public nonisolated let hello: HelloInfo
    public nonisolated let connection: SSHConnection
    /// Calls: everything except the subscription.
    public nonisolated let api: HerdrAPI
    private let hcCommand: String
    private var eventsAPI: HerdrAPI?

    /// The machine's core id: with a terminal id it names a thread.
    public nonisolated var coreId: String { hello.core.id }

    private init(endpoint: SSHEndpoint, connection: SSHConnection, api: HerdrAPI, hello: HelloInfo, hcCommand: String) {
        self.endpoint = endpoint; self.connection = connection; self.api = api; self.hello = hello; self.hcCommand = hcCommand
    }

    /// Connects, checks the host key against `hostKeys` (OpenSSH public key lines) and says hello to herdr-core.
    public static func connect(endpoint: SSHEndpoint, identity: SSHIdentity, hostKeys: [String],
                               hcCommand: String = MachineLink.defaultHcCommand, timeout: Double = 15) async throws -> MachineLink {
        let conn = try await SSHConnection.connect(to: endpoint, identity: identity, hostKeys: hostKeys, timeout: timeout)
        do {
            let (api, hello) = try await openChannel(conn, hcCommand: hcCommand, timeout: timeout)
            return MachineLink(endpoint: endpoint, connection: conn, api: api, hello: hello, hcCommand: hcCommand)
        } catch {
            await conn.close()
            throw error
        }
    }

    static func openChannel(_ conn: SSHConnection, hcCommand: String, timeout: Double) async throws -> (HerdrAPI, HelloInfo) {
        let proc = try await conn.exec(hcCommand)
        let rpc = JSONRPCClient(process: proc)
        await rpc.start()
        let api = HerdrAPI(rpc)
        do {
            let hello = try await api.rpc.call("hello", ["generation": 1], timeout: timeout).decode(HelloInfo.self)
            return (api, hello)
        } catch {
            let err = proc.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            await rpc.close()
            if [126, 127].contains(proc.exitStatus ?? 0) || err.contains("not found") || err.contains("No such file") {
                throw SSHError.herdrNotFound(String(err.prefix(200)))
            }
            throw error
        }
    }

    /// Opens the second channel and subscribes it. The events stream ends when the channel does.
    public func subscribe() async throws -> (terminals: [Terminal], events: AsyncStream<HerdrEvent>) {
        let (api, _) = try await Self.openChannel(connection, hcCommand: hcCommand, timeout: 15)
        eventsAPI = api
        let terminals = try await api.subscribe()
        return (terminals, api.events)
    }

    public func close() async {
        if let e = eventsAPI { await e.rpc.close() }
        await api.rpc.close()
        await connection.close()
    }
}

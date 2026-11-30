import Foundation

/// The host commands and the note of each machine: this Mac (`nil`) and the machines herdr-core reaches.
public protocol HostDirectory: Sendable {
    func host(_ machine: String?) -> VoiceHostAccess
    func notes(_ machine: String?) -> NoteAccess
}

/// This Mac's commands run here; another machine's through `hc exec --on`; every note through `hc connect`.
public final class HerdrCoreHosts: HostDirectory, @unchecked Sendable {
    public let local: CommandRunner
    private let localHost: CommandVoiceHost
    private let connect: HCConnect
    private let remotes = Locked<[String: CommandVoiceHost]>([:])

    /// `localDataDir`: this Mac's herdr-voice folder when it is not `~/.local/share/herdr-voice`.
    public init(local: CommandRunner = LocalRunner(), localDataDir: String? = nil, connect: HCConnect = HCConnect()) {
        self.local = local
        self.localHost = CommandVoiceHost(runner: local, dataDir: localDataDir)
        self.connect = connect
    }

    public func host(_ machine: String?) -> VoiceHostAccess {
        guard let machine else { return localHost }
        let local = self.local
        return remotes.with { all in
            if let h = all[machine] { return h }
            let h = CommandVoiceHost(runner: HerdrCoreRunner(machine: machine, local: local))
            all[machine] = h
            return h
        }
    }

    public func notes(_ machine: String?) -> NoteAccess { HerdrCoreNotes(machine: machine, connect: connect) }
}

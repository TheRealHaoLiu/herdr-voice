import Foundation
import HerdrVoiceCore

/// An agent the person can talk to, as found when talking starts.
public struct FocusedAgent: Sendable, Equatable {
    public var address: TerminalAddress
    /// The name the person knows it by, for announcements; nil when herdr-core gave none.
    public var name: String?
    /// The agent waits on a permission request (the stop phrase answers it with Deny first, as a spoken message does).
    public var blockedOnPermission: Bool
    public init(address: TerminalAddress, name: String? = nil, blockedOnPermission: Bool = false) {
        self.address = address; self.name = name; self.blockedOnPermission = blockedOnPermission
    }
}

public enum FocusResult: Sendable, Equatable {
    case agent(FocusedAgent)
    /// Herdr's window cannot be asked (the app is not running, or `herdr-app` is not installed).
    case herdrNotRunning
    /// No pane has the focus, or the focused pane is not a terminal.
    case noFocus
    /// The focused terminal runs no agent herdr-core reports a status for.
    case notAgent(TerminalAddress)

    public var agent: FocusedAgent? { if case .agent(let a) = self { return a }; return nil }

    /// What the person hears when nothing can be sent.
    public var problem: String? {
        switch self {
        case .agent: return nil
        case .herdrNotRunning: return "Herdr is not running, so nothing was sent."
        case .noFocus: return "No terminal is selected in Herdr, so nothing was sent."
        case .notAgent: return "The terminal selected in Herdr is not an agent, so nothing was sent."
        }
    }
}

/// Which agent hears the person: asked at the moment talking starts.
public protocol FocusSource: Sendable {
    func focusedAgent() async -> FocusResult
    /// What runs at an address (for the names of threads found on disk); nil when it is not an agent or not known.
    func describe(_ address: TerminalAddress) async -> FocusedAgent?
}

extension FocusSource {
    public func describe(_ address: TerminalAddress) async -> FocusedAgent? { nil }
}

/// The terminal focused in the Herdr window: `herdr-app status` names the focused pane, `herdr-app ls` says which terminal
/// is in it (and on which machine), and `hc get` says whether an agent runs there.
public struct HerdrAppFocus: FocusSource {
    public var runner: CommandRunner
    public init(runner: CommandRunner) { self.runner = runner }

    public func focusedAgent() async -> FocusResult {
        guard let s = try? await runner.run(["herdr-app", "status"], input: nil, timeout: 4), s.ok,
              let status = Self.json(s.text) else { return .herdrNotRunning }
        var address: TerminalAddress?
        if let pane = status["focused_pane"]?.string,
           let l = try? await runner.run(["herdr-app", "ls"], input: nil, timeout: 4), l.ok, let layout = Self.json(l.text) {
            address = Self.terminal(inPane: pane, layout: layout)
        }
        if address == nil, let a = status["agent"]?.string { address = TerminalAddress(a) }
        guard let address else { return .noFocus }
        return await describe(address).map(FocusResult.agent) ?? .notAgent(address)
    }

    public func describe(_ address: TerminalAddress) async -> FocusedAgent? {
        guard let g = try? await runner.run(["hc", "get", "--json", address.description], input: nil, timeout: 8), g.ok,
              let t = Self.json(g.text) else { return nil }
        return Self.agent(address, from: t)
    }

    static func json(_ text: String) -> JSONValue? {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), v.object != nil else { return nil }
        return v
    }

    /// The terminal in a pane, from `herdr-app ls`: spaces, their tabs, their terminals (`pane`, `terminal`); a space of
    /// another machine names it in `machine`.
    public static func terminal(inPane pane: String, layout: JSONValue) -> TerminalAddress? {
        for space in layout["spaces"]?.array ?? [] {
            for tab in space["tabs"]?.array ?? [] {
                for term in tab["terminals"]?.array ?? [] where term["pane"]?.string == pane {
                    guard let tid = term["terminal"]?.string else { continue }
                    let machine = space["machine"]?.string
                    if tid.contains("/") { return TerminalAddress(tid) }
                    return TerminalAddress(machine: (machine?.isEmpty ?? true) ? nil : machine, terminal: tid)
                }
            }
        }
        return nil
    }

    /// An agent when `hc get` reports a status object with the program in it (what `hear` itself requires).
    public static func agent(_ address: TerminalAddress, from t: JSONValue) -> FocusedAgent? {
        guard let st = t["status"], st.object != nil, let app = st["app"]?.string, !app.isEmpty else { return nil }
        let blocked = st["state"]?.string == "blocked" && st["kind"]?.string == "permission"
        var name = t["name"]?.string?.trimmingCharacters(in: .whitespaces)
        if name?.isEmpty ?? true {
            let folder = (t["cwd"]?.string ?? "").split(separator: "/").last.map(String.init)
            name = folder?.isEmpty == false ? folder : nil
        }
        return FocusedAgent(address: address, name: name, blockedOnPermission: blocked)
    }
}

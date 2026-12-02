import Foundation
import HerdrVoiceCore

/// How the panel names an agent: the space in the Herdr window that holds it, and its session name, as the agents list in
/// the Herdr window reads ("space · session"). When it does not fit, the space is what gets cut.
public struct AgentLabel: Equatable, Sendable {
    /// nil when not known (the agent was not found in `herdr-app ls`) or the space has no name.
    public var space: String?
    public var session: String
    public init(space: String? = nil, session: String) {
        let s = space?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.space = (s?.isEmpty ?? true) ? nil : s
        self.session = session
    }
    /// The whole label in one line.
    public var text: String { space.map { "\($0) · \(session)" } ?? session }
}

/// An agent the person can talk to, as found when talking starts or when the focus is followed.
public struct FocusedAgent: Sendable, Equatable {
    public var address: TerminalAddress
    /// Its session name (`HerdrAppFocus.sessionName`: `hc get`'s name, else its title, else its folder), as announcements
    /// say it; nil when herdr-core gave none.
    public var name: String?
    /// The agent waits on a permission request (the stop phrase answers it with Deny first, as a spoken message does).
    public var blockedOnPermission: Bool
    /// The agent is in the middle of a task (herdr-core's state `working`): a message sent now waits for its current step
    /// to end (the Core's `Delivery.of(status:)`).
    public var working: Bool
    /// herdr-core's count of the agent's finished turns; nil when it gave none.
    public var turn: Int?
    /// The name of the space in the Herdr window whose tab holds its terminal (`herdr-app ls`); nil when not known.
    public var space: String?
    /// The name of its tab when the agents list would show that name: a tab someone named (not a plain number, not the
    /// program's name) that holds no other agent. nil otherwise.
    public var tab: String?
    public init(address: TerminalAddress, name: String? = nil, blockedOnPermission: Bool = false, working: Bool = false,
                turn: Int? = nil, space: String? = nil, tab: String? = nil) {
        self.address = address; self.name = name; self.blockedOnPermission = blockedOnPermission
        self.working = working; self.turn = turn; self.space = space; self.tab = tab
    }

    /// How the panel names it: the space, then a named tab, else the session name, else the terminal id.
    public var label: AgentLabel { AgentLabel(space: space, session: tab ?? name ?? address.terminal) }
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

/// What `herdr-app status` alone says about the focus: one quick call, cheap enough to ask every second. Only when it
/// changes is the rest looked up (`FocusSource.look`).
public enum FocusGlance: Equatable, Sendable {
    case herdrNotRunning
    /// The focused pane and the terminal in it, as `status` names them (either may be nil).
    case focus(pane: String?, terminal: String?)
}

/// Which agent hears the person: asked at the moment talking starts, and followed while idle for the panel.
public protocol FocusSource: Sendable {
    func focusedAgent() async -> FocusResult
    /// What runs at an address (for the names of threads found on disk, and whether an agent a message waits for is still
    /// working); nil when it is not an agent or not known.
    func describe(_ address: TerminalAddress) async -> FocusedAgent?
    /// The cheap look at the focus (`herdr-app status` only).
    func glance() async -> FocusGlance
    /// The rest of the lookup for a glance: the terminal's place in the window and what runs there.
    func look(_ glance: FocusGlance) async -> FocusResult
}

extension FocusSource {
    public func describe(_ address: TerminalAddress) async -> FocusedAgent? { nil }
    /// A source that cannot glance: the follower looks again only on its slow refresh.
    public func glance() async -> FocusGlance { .focus(pane: nil, terminal: nil) }
    public func look(_ glance: FocusGlance) async -> FocusResult { await focusedAgent() }
}

/// The terminal focused in the Herdr window: `herdr-app status` names the focused pane, `herdr-app ls` says which terminal
/// is in it (on which machine, in which space and tab), and `hc get` says whether an agent runs there. All three only read.
public struct HerdrAppFocus: FocusSource {
    public var runner: CommandRunner
    public init(runner: CommandRunner) { self.runner = runner }

    public func focusedAgent() async -> FocusResult { await look(await glance()) }

    public func glance() async -> FocusGlance {
        guard let s = try? await runner.run(["herdr-app", "status"], input: nil, timeout: 4), s.ok,
              let status = Self.json(s.text) else { return .herdrNotRunning }
        return .focus(pane: Self.nonEmpty(status["focused_pane"]?.string), terminal: Self.nonEmpty(status["agent"]?.string))
    }

    public func look(_ glance: FocusGlance) async -> FocusResult {
        guard case .focus(let pane, let terminal) = glance else { return .herdrNotRunning }
        var place: Place?
        if let pane, let l = try? await runner.run(["herdr-app", "ls"], input: nil, timeout: 4), l.ok, let layout = Self.json(l.text) {
            place = Self.place(ofPane: pane, layout: layout)
        }
        if place == nil, let t = terminal, let a = TerminalAddress(t) { place = Place(address: a) }
        guard let place else { return .noFocus }
        guard var agent = await describe(place.address) else { return .notAgent(place.address) }
        agent.space = place.space
        agent.tab = place.tab
        return .agent(agent)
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

    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    /// Where a terminal is in the window.
    public struct Place: Equatable, Sendable {
        public var address: TerminalAddress
        public var space: String?
        public var tab: String?
    }

    /// The terminal in a pane, from `herdr-app ls`: spaces, their tabs, their terminals (`pane`, `terminal`); a space of
    /// another machine names it in `machine`.
    public static func terminal(inPane pane: String, layout: JSONValue) -> TerminalAddress? {
        place(ofPane: pane, layout: layout)?.address
    }

    /// The terminal in a pane with the name of its space, and its tab's name when the agents list would show it.
    public static func place(ofPane pane: String, layout: JSONValue) -> Place? {
        for space in layout["spaces"]?.array ?? [] {
            for tab in space["tabs"]?.array ?? [] {
                let terms = tab["terminals"]?.array ?? []
                for term in terms where term["pane"]?.string == pane {
                    guard let tid = term["terminal"]?.string else { continue }
                    let machine = space["machine"]?.string
                    let address = tid.contains("/") ? TerminalAddress(tid)
                        : TerminalAddress(machine: (machine?.isEmpty ?? true) ? nil : machine, terminal: tid)
                    guard let address else { return nil }
                    // the agents in the tab: the terminals `ls` reports a program for
                    let agents = terms.filter { !($0["app"]?.string ?? "").isEmpty }.count
                    return Place(address: address, space: nonEmpty(space["name"]?.string),
                                 tab: namedTab(tab["name"]?.string, agentsInTab: agents, app: term["app"]?.string))
                }
            }
        }
        return nil
    }

    /// The agents list (the Herdr window's `agents` mod) names a row by its tab when someone named the tab, unless the tab
    /// holds more than one agent or is named after the program. `ls` has no flag for a named tab: an automatic tab is
    /// called by its number, so a name that is only digits counts as not named.
    static func namedTab(_ name: String?, agentsInTab: Int, app: String?) -> String? {
        guard let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, agentsInTab <= 1,
              !n.allSatisfy(\.isNumber) else { return nil }
        if let app, !app.isEmpty {
            let key = app.lowercased()
            let l = n.lowercased()
            if l == key || l == key.replacingOccurrences(of: "-", with: " ") { return nil }
        }
        return n
    }

    /// An agent when `hc get` reports a status object with the program in it (what `hear` itself requires).
    public static func agent(_ address: TerminalAddress, from t: JSONValue) -> FocusedAgent? {
        guard let st = t["status"], st.object != nil, let app = st["app"]?.string, !app.isEmpty else { return nil }
        let blocked = st["state"]?.string == "blocked" && st["kind"]?.string == "permission"
        let working = Delivery.of(status: st["state"]?.string) == .waiting
        return FocusedAgent(address: address, name: sessionName(t, address: address, app: app), blockedOnPermission: blocked,
                            working: working, turn: t["turn"]?.int.map { Int($0) })
    }

    /// The session name: `hc get`'s `name`, else its `title` (the agent's own, cleaned as the agents list cleans it, when it
    /// says something), else the last folder of `cwd`; nil when none of them gives one.
    public static func sessionName(_ t: JSONValue, address: TerminalAddress, app: String?) -> String? {
        if let n = t["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { return n }
        if let raw = t["title"]?.string, let title = telling(raw, address: address, app: app) { return title }
        let folder = (t["cwd"]?.string ?? "").split(separator: "/").last.map(String.init)
        return folder?.isEmpty == false ? folder : nil
    }

    /// A title that says something, as the agents list decides it: without what an agent puts before it (a status glyph or
    /// spinner and the separator after it, a "[ ! ] " mark); not the terminal's id, not the program's name, not a path and
    /// not a user@host prompt. nil otherwise.
    static func telling(_ raw: String, address: TerminalAddress, app: String?) -> String? {
        let title = clean(raw)
        guard !title.isEmpty, title != address.terminal, title != address.description, !title.contains("@") else { return nil }
        if let app, title.lowercased() == app.lowercased() { return nil }
        // a path: tested on the title with only its leading glyphs gone (clean would take a leading ~ or / too)
        let bare = raw.unicodeScalars.drop { !(isLetterOrNumber($0) || $0 == "~" || $0 == "/") }
        if let first = bare.first, first == "~" || first == "/" { return nil }
        return title
    }

    /// What an agent puts before its title, taken off: "[ ! ] " and "[ . ] " marks, the status marks ✋ and ⏳ before a
    /// space, and any run of characters that are not a letter, a number, an opening bracket or quote, or an emoji shown as a
    /// picture.
    static func clean(_ raw: String) -> String {
        var s = Substring(raw)
        while true {
            if s.hasPrefix("[ ! ] ") || s.hasPrefix("[ . ] ") { s = s.dropFirst(6); continue }
            let scalars = Array(s.unicodeScalars.prefix(3))
            if let c = scalars.first, c == "✋" || c == "⏳" {
                let next = scalars.count > 1 && scalars[1] == "\u{FE0F}" ? 2 : 1
                if scalars.count > next, scalars[next].properties.isWhitespace {
                    s = Substring(s.unicodeScalars.dropFirst(next)); continue
                }
            }
            guard let c = s.unicodeScalars.first, !keeps(c) else { break }
            s = Substring(s.unicodeScalars.dropFirst())
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func keeps(_ c: Unicode.Scalar) -> Bool {
        if isLetterOrNumber(c) || c.properties.isEmojiPresentation { return true }
        switch c.properties.generalCategory {
        case .openPunctuation, .initialPunctuation: return true
        default: return false
        }
    }

    private static func isLetterOrNumber(_ c: Unicode.Scalar) -> Bool {
        c.properties.isAlphabetic || c.properties.numericType != nil
    }
}

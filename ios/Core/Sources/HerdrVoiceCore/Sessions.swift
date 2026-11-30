import Foundation

// Sessions. Pure rules with no interface and no network, so they can be tested:
// which agent programs there are, how a session's name is made, and what a question on the screen says.
// The machine calls are in `VoiceMachine`.

// MARK: - Agent programs

/// The agent programs the app knows how to start and to read. A mode that skips permission checks is not
/// something this type can express: nothing here ever adds an argument to the program's command.
public enum AgentProgram: String, CaseIterable, Sendable, Equatable {
    case claudeCode = "claude-code"
    case codex
    case opencode

    /// The command that starts it.
    public var command: String {
        switch self { case .claudeCode: return "claude"; case .codex: return "codex"; case .opencode: return "opencode" }
    }
    public var title: String {
        switch self { case .claudeCode: return "Claude Code"; case .codex: return "Codex"; case .opencode: return "opencode" }
    }

    /// From the word a program reports itself with (`status.app`).
    public init?(reported app: String?) {
        guard let a = app?.lowercased() else { return nil }
        switch a {
        case "claude-code", "claude", "claudecode": self = .claudeCode
        case "codex": self = .codex
        case "opencode": self = .opencode
        default: return nil
        }
    }

    /// Which program a terminal runs: the command it was started with, or what runs in it now.
    public static func detect(argv: [String], foreground: [String], name: String?) -> AgentProgram? {
        func program(_ word: String) -> AgentProgram? {
            let base = (word as NSString).lastPathComponent.lowercased()
            return allCases.first { $0.command == base }
        }
        for w in [argv.first, name, foreground.first].compactMap({ $0 }) { if let p = program(w) { return p } }
        return nil
    }
}

/// An agent program found on a machine.
public struct FoundProgram: Sendable, Equatable, Identifiable {
    public var program: AgentProgram
    /// Where it is, absolute.
    public var path: String
    public var id: String { program.rawValue }
    public init(program: AgentProgram, path: String) { self.program = program; self.path = path }
}

// MARK: - Starting a session

/// Where the new terminal goes in Herdr's window. herdr-core has no call for a space or a tab; Herdr's own guide
/// (`~/.config/herdr-app/AGENTS.md`, "The model: spaces, tabs, terminals") documents that a terminal carrying the labels
/// `herdr.space=<id>` and `herdr.tab=<id>` shows up there, and that an id Herdr does not know becomes a new space or
/// tab. So a placement is two labels, and the app never writes Herdr's own note.
public enum Placement: Sendable, Equatable {
    /// Not placed: the terminal exists in herdr-core and the app, and Herdr's window does not show it.
    case none
    case newSpace
    case newTab(spaceId: String)

    /// The labels to put on the terminal (empty for `.none`). `fresh` makes the id of the new space or tab.
    public func labels(fresh: () -> String = { Placement.freshId() }) -> [String: String] {
        switch self {
        case .none: return [:]
        case .newSpace: return ["herdr.space": fresh(), "herdr.tab": fresh()]
        case .newTab(let space): return ["herdr.space": space, "herdr.tab": fresh()]
        }
    }
    public static func freshId() -> String { "hv" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(10)) }
}

public enum SessionName {
    /// herdr-core's rule: 1 to 32 of a to z, 0 to 9, `-`, `_`, `.`, unique among live terminals. The person's own words are
    /// made to fit (case lowered, spaces to `-`, other characters dropped); nil when nothing is left.
    public static func make(_ typed: String) -> String? {
        var out = ""
        for ch in typed.lowercased() {
            if ch == " " || ch == "\t" { if !out.hasSuffix("-") { out.append("-") } }
            else if ch.isASCII, ch.isLetter || ch.isNumber || "-_.".contains(ch) { out.append(ch) }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        out = String(out.prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        return out.isEmpty ? nil : out
    }
}

public enum FolderPath {
    /// A typed folder as an absolute path on a machine whose home is `home`: `~` and `~/x` are expanded; a relative
    /// path is taken from the home; trailing slashes are dropped. Nil when the text is empty.
    public static func resolve(_ typed: String, home: String) -> String? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t == "~" { t = home } else if t.hasPrefix("~/") { t = home + "/" + t.dropFirst(2) }
        else if !t.hasPrefix("/") { t = home + "/" + t }
        while t.count > 1 && t.hasSuffix("/") { t.removeLast() }
        return t
    }
}

// MARK: - A question on the screen of a session that has not reported yet

/// A question an agent program asks before it reports anything, with its choices, as the screen shows them.
public struct ScreenQuestion: Sendable, Equatable {
    public var title: String
    /// The lines above the question that belong to it, in order.
    public var detail: [String]
    public var choices: [String]
    /// Which choice carries the selection marker.
    public var selected: Int
    public init(title: String, detail: [String], choices: [String], selected: Int) {
        self.title = title; self.detail = detail; self.choices = choices; self.selected = selected
    }
}

public enum QuestionReader {
    static let markers: Set<Character> = ["❯", "›", ">", "▶", "➤", "→", "●", "◉"]

    private struct Row { var marker: Bool; var number: Int?; var text: String; var column: Int; var line: Int }

    /// Reads a question with a list of choices off a screen. Nil for a screen that is not one.
    public static func read(screen: String) -> ScreenQuestion? {
        let raw = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let lines = raw.map { clean($0) }
        // numbered choices: `1. text`, with a marker in front of the selected one
        var best: [Row]?
        var run: [Row] = []
        func close() { if run.count >= 2, isSequence(run), run.filter(\.marker).count == 1 { best = run }; run = [] }
        for (i, l) in lines.enumerated() {
            if let r = numbered(l, line: i, raw: raw[i]) { run.append(r) } else if !l.isEmpty { close() } else { /* a blank line may separate choices */ }
        }
        close()
        if best == nil {
            // unnumbered: the marker line and the lines under it, indented to the same text column
            run = []
            for (i, l) in lines.enumerated() {
                if let r = unnumbered(l, line: i, raw: raw[i]) { closeUn(&run, &best, lines); run = [r] }
                else if !run.isEmpty, !l.isEmpty, l.count < 90, indent(raw[i]) == run[0].column {
                    run.append(Row(marker: false, number: nil, text: l, column: run[0].column, line: i))
                } else { closeUn(&run, &best, lines) }
            }
            closeUn(&run, &best, lines)
        }
        guard let rows = best, let first = rows.first else { return nil }
        // what is above the first choice
        var above: [String] = []
        var i = first.line - 1
        while i >= 0 && above.count < 8 {
            let l = lines[i]
            if l.isEmpty { if !above.isEmpty && above.count >= 1 && above.last != "" { above.append("") }; i -= 1; continue }
            if isRule(raw[i]) { break }
            above.append(l); i -= 1
        }
        while above.last == "" { above.removeLast() }
        guard !above.isEmpty else { return nil }
        let ordered = Array(above.reversed()).filter { !$0.isEmpty }
        let ti = ordered.lastIndex(where: { $0.hasSuffix("?") }) ?? 0
        guard let selected = rows.firstIndex(where: \.marker) else { return nil }
        let q = ScreenQuestion(title: ordered[ti], detail: ordered.enumerated().filter { $0.offset != ti }.map(\.element), choices: rows.map(\.text), selected: selected)
        return q
    }

    private static func closeUn(_ run: inout [Row], _ best: inout [Row]?, _ lines: [String]) {
        defer { run = [] }
        guard run.count >= 2, run.first?.marker == true, run.dropFirst().allSatisfy({ !$0.marker }) else { return }
        // the question must be asked: the nearest non-empty line above ends with a question mark
        var i = run[0].line - 1
        while i >= 0 && lines[i].isEmpty { i -= 1 }
        guard i >= 0, lines[i].hasSuffix("?") else { return }
        best = run
    }

    private static func isSequence(_ rows: [Row]) -> Bool {
        for (i, r) in rows.enumerated() where r.number != i + 1 { return false }
        return true
    }

    private static func isRule(_ l: String) -> Bool {
        let t = l.trimmingCharacters(in: .whitespaces)
        return t.count >= 8 && t.unicodeScalars.allSatisfy { "─━═-_".unicodeScalars.contains($0) }
    }

    /// The line without a surrounding box and without spaces at its ends.
    static func clean(_ l: String) -> String {
        var t = l.trimmingCharacters(in: .whitespaces)
        for b in ["│", "┃", "|"] { if t.hasPrefix(b) { t.removeFirst() }; if t.hasSuffix(b) { t.removeLast() } }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func numbered(_ l: String, line: Int, raw: String) -> Row? {
        guard let re = try? NSRegularExpression(pattern: #"^(?:(\S)\s+)?(\d{1,2})[.)]\s+(\S.*)$"#),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let nr = Range(m.range(at: 2), in: l), let tr = Range(m.range(at: 3), in: l), let n = Int(l[nr]) else { return nil }
        var marker = false
        if let mr = Range(m.range(at: 1), in: l) {
            guard let c = l[mr].first, markers.contains(c) else { return nil }
            marker = true
        }
        return Row(marker: marker, number: n, text: String(l[tr]).trimmingCharacters(in: .whitespaces), column: 0, line: line)
    }

    private static func indent(_ raw: String) -> Int {
        var r = Substring(raw)
        let t = r.drop { $0 == " " }
        if let c = t.first, "│┃|".contains(c) { r = t.dropFirst() }
        return r.prefix { $0 == " " }.count
    }

    /// A line that starts with a selection marker and a space, with no number.
    private static func unnumbered(_ l: String, line: Int, raw: String) -> Row? {
        guard l.count > 2, l.count < 90, let c = l.first, markers.contains(c), l[l.index(after: l.startIndex)] == " " else { return nil }
        let text = String(l.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        // the other choices sit under the text, not under the marker
        return Row(marker: true, number: nil, text: text, column: indent(raw) + 2, line: line)
    }
}

/// How a tap on a choice is carried out: arrow keys to the choice, a check that the selection is where it should be,
/// and only then Enter.
public enum QuestionAnswer {
    /// The keys that move the selection from `from` to `to`.
    public static func moves(from: Int, to: Int) -> [String] {
        to >= from ? Array(repeating: "down", count: to - from) : Array(repeating: "up", count: from - to)
    }

    public enum Outcome: Equatable, Sendable {
        case confirmed
        case failed(String)
    }

    /// `shown` is the question the person tapped on. Reads the screen first (it must still be that question), moves the
    /// selection, reads again, and only when the marker is on the chosen row presses Enter.
    public static func run(choose index: Int, of shown: ScreenQuestion,
                           keys: ([String]) async throws -> Void, read: () async throws -> String,
                           settle: () async -> Void = { try? await Task.sleep(nanoseconds: 400_000_000) }) async -> Outcome {
        guard shown.choices.indices.contains(index) else { return .failed("That choice is not on the screen any more.") }
        do {
            guard let now = QuestionReader.read(screen: try await read()), now.choices == shown.choices else {
                return .failed("The question on the screen changed. Nothing was confirmed.")
            }
            let mv = moves(from: now.selected, to: index)
            if !mv.isEmpty { try await keys(mv) }
            var checked: ScreenQuestion?
            for _ in 0..<6 {
                await settle()
                checked = QuestionReader.read(screen: try await read())
                if checked?.selected == index, checked?.choices == shown.choices { break }
            }
            guard let c = checked, c.choices == shown.choices, c.selected == index else {
                return .failed("The selection did not move to \"\(shown.choices[index])\". Nothing was confirmed.")
            }
            try await keys(["enter"])
            return .confirmed
        } catch { return .failed(PlainError.message(error)) }
    }
}

/// What a session that has not reported yet shows: a question with choices, or a screen as it is.
public enum StartScreen: Sendable, Equatable {
    case question(ScreenQuestion)
    /// Not readable as a question: the text as it is, read-only.
    case other(String)

    public static func read(screen: String) -> StartScreen? {
        let trimmed = screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard trimmed.contains(where: { !$0.isEmpty }) else { return nil }
        if let q = QuestionReader.read(screen: screen) { return .question(q) }
        // the last lines of the screen, as they are
        let body = screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        var tail = body.suffix(24).map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        while tail.first?.isEmpty == true { tail.removeFirst() }
        while tail.last?.isEmpty == true { tail.removeLast() }
        return .other(tail.joined(separator: "\n"))
    }
}

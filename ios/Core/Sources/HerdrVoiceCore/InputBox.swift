import Foundation

/// What a session's input box holds, read off its screen.
public enum InputBox: Equatable, Sendable {
    /// The screen shows no input box (a dialog, a splash, a program that has none).
    case noBox
    case empty
    /// Text is sitting in the box. `own` says it starts with the prefix of this app's messages.
    case text(String, own: Bool)

    /// The prefix every message of the app starts with.
    public static let ownPrefix = "[voice"

    /// The text of the box when it holds a message of the app (one, or several joined), else nil.
    public var ownText: String? { if case .text(let t, true) = self { return t } else { return nil } }

    /// How many messages of the app are in the text (2 or more when they were joined into one line). A joined message
    /// follows the one before it with no space; the standing instruction's own mentions of the prefix have a space before.
    public static func messageCount(in text: String) -> Int {
        guard text.hasPrefix(ownPrefix) else { return 0 }
        let re = try? NSRegularExpression(pattern: #"(?<=\S)\[voice[;\]]"#)
        return 1 + (re?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0)
    }

    /// Reads the input box off a screen. The box is the text between the last two horizontal rules of the screen,
    /// its first line led by the prompt character (`❯` or `>`); a long message wraps onto lines indented under it.
    public static func read(screen: String) -> InputBox {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        func isRule(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.count >= 8 && t.allSatisfy { $0 == "─" || $0 == "━" || $0 == "—" || $0 == "-" } && t.contains { $0 == "─" || $0 == "━" }
        }
        let rules = lines.indices.filter { isRule(lines[$0]) }
        guard rules.count >= 2 else { return .noBox }
        let (top, bottom) = (rules[rules.count - 2], rules[rules.count - 1])
        let inner = Array(lines[(top + 1)..<bottom])
        guard let first = inner.first else { return .noBox }
        let f = first.trimmingCharacters(in: .whitespaces)
        guard f.hasPrefix("❯") || f.hasPrefix(">") else { return .noBox }
        var parts = [String(f.dropFirst()).trimmingCharacters(in: .whitespaces)]
        for l in inner.dropFirst() { parts.append(l.trimmingCharacters(in: .whitespaces)) }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " ")
        if text.isEmpty { return .empty }
        return .text(text, own: text.hasPrefix(ownPrefix))
    }
}

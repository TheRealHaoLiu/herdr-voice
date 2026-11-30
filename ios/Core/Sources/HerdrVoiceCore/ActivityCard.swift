import Foundation

/// What the lock-screen card (the Live Activity) and the Dynamic Island show of a waiting permission request. Allow is only
/// ever offered beside the request it answers, so nobody approves something the card did not show.
public enum ActivityCard {
    /// The ways the system draws the activity.
    public enum Presentation: String, CaseIterable, Sendable {
        case lockScreen, expandedIsland, compactIsland, minimalIsland
    }

    /// Whether a presentation has room for the request text. The compact and minimal island hold a symbol and a name.
    public static func showsRequest(_ p: Presentation) -> Bool { p == .lockScreen || p == .expandedIsland }

    /// Whether Allow and Deny may be offered there: only where the request is shown, and only when it has text to show.
    public static func offersAnswer(_ p: Presentation, request: String?) -> Bool {
        guard let request, !request.isEmpty else { return false }
        return showsRequest(p)
    }

    /// The request for reading on the card: without herdr-core's leading "approve", white space and control characters as
    /// single spaces, and when longer than `limit` characters cut there with an ellipsis, so the start is always seen. The
    /// cut falls between words when a space is near enough.
    public static func requestText(_ request: String, limit: Int = 160) -> String {
        let w = request.replacingOccurrences(of: #"^\s*approve\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        let words = w.split(whereSeparator: { c in c.isWhitespace || c.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control } })
        let text = words.joined(separator: " ")
        guard text.count > limit, limit > 0 else { return text }
        let head = text.prefix(limit)
        if let sp = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: sp) >= limit * 4 / 5 {
            return String(head[..<sp]) + "\u{2026}"
        }
        return String(head) + "\u{2026}"
    }
}

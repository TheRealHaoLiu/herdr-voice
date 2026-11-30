import Foundation

/// A terminal as herdr-core on this Mac addresses it: `t7` for one on this Mac, `machine/t7` for one on another machine
/// herdr-core is connected to. The thread of a terminal is keyed by this address in the helper.
public struct TerminalAddress: Hashable, Sendable, CustomStringConvertible {
    /// nil: this Mac.
    public var machine: String?
    /// The terminal id on its own machine (`t7`): what that machine's `hear` and `say` are given.
    public var terminal: String

    public init?(machine: String?, terminal: String) {
        guard Self.isSafeName(terminal), machine.map(Self.isSafeName) ?? true else { return nil }
        self.machine = machine.flatMap { $0.isEmpty ? nil : $0 }; self.terminal = terminal
    }

    /// Parses `t7` or `machine/t7`. Anything else is nil.
    public init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: self.init(machine: nil, terminal: parts[0])
        case 2: guard !parts[0].isEmpty else { return nil }; self.init(machine: parts[0], terminal: parts[1])
        default: return nil
        }
    }

    public var description: String { machine.map { "\($0)/\(terminal)" } ?? terminal }
    public var isLocal: Bool { machine == nil }

    /// What `hear` and `say` accept as an id, and never an option: letters, digits, `.`, `_`, `-`, not starting with `-`,
    /// not `.` or `..`, at most 64 characters.
    public static func isSafeName(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 64, s != ".", s != "..", !s.hasPrefix("-") else { return false }
        return s.unicodeScalars.allSatisfy { c in
            (c.value >= 48 && c.value <= 57) || (c.value >= 65 && c.value <= 90) || (c.value >= 97 && c.value <= 122) || "._-".unicodeScalars.contains(c)
        }
    }
}

import Foundation

// Favourite threads and moving between them with the headset's next and previous track. Pure rules: the list is thread ids in the order in which they were starred.

public enum FavouriteRound {
    public enum Direction: String, Sendable, Equatable { case next, previous }

    /// A star set or taken off: set appends (the order of starring is the order of the round), taken off removes. Never twice.
    public static func toggled(_ list: [String], id: String) -> [String] {
        if list.contains(id) { return list.filter { $0 != id } }
        return list + [id]
    }

    /// The favourites whose session is still there, in the order in which they were starred.
    public static func round(favourites: [String], alive: Set<String>) -> [String] {
        var seen = Set<String>()
        return favourites.filter { alive.contains($0) && seen.insert($0).inserted }
    }

    /// The thread to move to, or nil when there is no favourite whose session is still there. From a thread that is a favourite
    /// the round goes one step and goes round at the ends; from a thread that is not (or none) next is the first favourite
    /// and previous is the last.
    public static func target(favourites: [String], alive: Set<String>, current: String?, direction: Direction) -> String? {
        let list = round(favourites: favourites, alive: alive)
        guard !list.isEmpty else { return nil }
        guard let current, let i = list.firstIndex(of: current) else { return direction == .next ? list.first : list.last }
        switch direction {
        case .next: return list[(i + 1) % list.count]
        case .previous: return list[(i - 1 + list.count) % list.count]
        }
    }
}

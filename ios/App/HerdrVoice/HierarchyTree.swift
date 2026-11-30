import Foundation

/// One line of the Hierarchy view: machine, then Herdr space, then tab, then the threads (C4).
struct TreeNode: Identifiable, Equatable {
    enum Kind: Equatable {
        case machine(String)
        case space
        case tab
        case thread(ThreadRow)
        /// A machine with no sessions: says so, or why it cannot be reached (C11).
        case empty(String)
    }
    let id: String
    var depth: Int
    var title: String
    var kind: Kind
    /// How many threads are below this node (for a group).
    var count = 0
    var isFolded = false
    var isGroup: Bool {
        switch kind { case .machine, .space, .tab: return true; default: return false }
    }
}

/// Builds the visible lines of the tree. Spaces and tabs come from the `herdr-app` note (`HerdrLayout`); a thread
/// that the note does not place, or no note at all, leaves the threads directly under their machine.
enum HierarchyTree {
    static func nodes(machines: [SavedMachine], rows: [ThreadRow], folded: Set<String>) -> [TreeNode] {
        var out: [TreeNode] = []
        let byMachine = Dictionary(grouping: rows, by: \.machineId)
        for m in machines {
            let mine = byMachine[m.id] ?? []
            let mid = "m|" + m.id
            let isFolded = folded.contains(mid)
            out.append(TreeNode(id: mid, depth: 0, title: m.name, kind: .machine(m.id), count: mine.count, isFolded: isFolded))
            if isFolded { continue }
            if mine.isEmpty { out.append(TreeNode(id: "e|" + m.id, depth: 1, title: m.name, kind: .empty(m.id))); continue }

            let placed = mine.filter { $0.space != nil }
            let loose = mine.filter { $0.space == nil }
            let bySpace = Dictionary(grouping: placed, by: { $0.space ?? "" })
            let spaces = bySpace.keys.sorted { (bySpace[$0]!.map(\.order).min() ?? 0) < (bySpace[$1]!.map(\.order).min() ?? 0) }
            for space in spaces {
                let inSpace = bySpace[space]!
                let sid = "s|\(m.id)|\(space)"
                let sFolded = folded.contains(sid)
                out.append(TreeNode(id: sid, depth: 1, title: space.isEmpty ? "Space" : space, kind: .space, count: inSpace.count, isFolded: sFolded))
                if sFolded { continue }
                let byTab = Dictionary(grouping: inSpace, by: { $0.tab ?? "" })
                let tabs = byTab.keys.sorted { (byTab[$0]!.map(\.order).min() ?? 0) < (byTab[$1]!.map(\.order).min() ?? 0) }
                for tab in tabs {
                    let inTab = byTab[tab]!
                    let tid = "t|\(m.id)|\(space)|\(tab)"
                    let tFolded = folded.contains(tid)
                    out.append(TreeNode(id: tid, depth: 2, title: tab.isEmpty ? "Tab" : tab, kind: .tab, count: inTab.count, isFolded: tFolded))
                    if tFolded { continue }
                    for r in inTab { out.append(TreeNode(id: "r|" + r.id, depth: 3, title: r.name, kind: .thread(r))) }
                }
            }
            for r in loose { out.append(TreeNode(id: "r|" + r.id, depth: 1, title: r.name, kind: .thread(r))) }
        }
        return out
    }
}

import AppKit
import IslandCore

/// Child sessions (Claude runs started from inside another session) fold under their parent's row.
/// Links come from the process tree (Nesting, IslandCore), computed off main whenever the set of
/// sessions or their pids changes, and once a minute (housekeeping, which also re-checks kept links).
extension AppModel {
    static let nestQueue = DispatchQueue(label: "island.nesting", qos: .utility)

    private var nestNodesKey: String {
        store.ordered.map { "\($0.id)/\($0.pid ?? 0)/\($0.pid == nil ? $0.cwd ?? "" : "")" }.sorted().joined(separator: "|")
    }

    /// Called by refresh: starts a link pass when the sessions' (id, pid, folder) set changed.
    func updateNesting(force: Bool = false) {
        if nestLinks.keys.contains(where: { store.session($0) == nil }) {
            nestLinks = nestLinks.filter { store.session($0.key) != nil }
        }
        if nestExpanded.contains(where: { store.session($0) == nil }) { nestExpanded = nestExpanded.filter { store.session($0) != nil } }
        let nodes = store.ordered.map { Nesting.Node(id: $0.id, pid: $0.pid, cwd: $0.cwd) }
        let key = nestNodesKey
        guard nodes.count > 1 || !nestLinks.isEmpty, force || key != nestKey, !nestRunning else { return }
        nestKey = key
        nestRunning = true
        let withCwds = nodes.contains { $0.pid == nil }
        let pids = nodes.compactMap(\.pid)
        // GUI apps (regular or menu bar) stop the tree walk; listed here on main, cheap.
        let apps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }.map(\.processIdentifier))
        let old = nestLinks
        Self.nestQueue.async {
            var snap = ProcessTools.nestingSnapshot(withCwds: withCwds, sessionPids: pids)
            snap.apps = apps
            let fresh = Nesting.detailedLinks(nodes, snap)
            let kept = Nesting.keep(old: old, fresh: fresh, live: Set(nodes.map(\.id)), snap: snap)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in self?.applyNesting(kept) }
            }
        }
    }

    private func applyNesting(_ links: [String: Nesting.Link]) {
        nestRunning = false
        let merged = links.filter { store.session($0.key) != nil }
        if merged != nestLinks {
            for (c, l) in merged where nestLinks[c]?.parent != l.parent { IslandLog.write("nested session=\(c) under=\(l.parent)") }
            for c in nestLinks.keys where merged[c] == nil { IslandLog.write("unnested session=\(c)") }
            nestLinks = merged
            refresh()
            if answerRequests.contains(where: { isNestedChild($0.sessionId) }) { applyAnswerRequests(answerRequests) }
        }
        if nestNodesKey != nestKey { updateNesting() }   // sessions changed while we were working
    }

    /// Top-level sessions and each parent's children (Nesting.split), from the visible ordered list.
    func splitNested(_ all: [Session]) -> (top: [Session], children: [String: [Session]]) {
        guard !nestLinks.isEmpty else { foldedChildren = []; return (all, [:]) }
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Nesting.split(all.map(\.id), links: nestLinks.mapValues(\.parent))
        foldedChildren = Set(r.children.values.joined())
        return (r.top.compactMap { byId[$0] }, r.children.mapValues { $0.compactMap { byId[$0] } })
    }

    /// Folded under a visible parent right now (such a session never alerts).
    func isNestedChild(_ id: String) -> Bool { foldedChildren.contains(id) }

    func toggleNest(_ parentId: String) {
        if nestExpanded.contains(parentId) { nestExpanded.remove(parentId) } else { nestExpanded.insert(parentId) }
        onAnswersChange?()   // the shape follows the list's extra height
    }

    /// Extra list height for the helper lines under parents.
    var nestHeight: Double {
        sessions.reduce(0) { $0 + Nesting.height(children: children[$1.id]?.count ?? 0, expanded: nestExpanded.contains($1.id)) }
    }
}

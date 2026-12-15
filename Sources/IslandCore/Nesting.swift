import Foundation

/// Child sessions: a Claude Code session started from inside another session (a `claude -p` run a
/// chat launched with Bash, a helper CLI that runs Claude) is shown folded under that session's row
/// instead of as its own row. Pure: the app takes the process snapshot (sysctl, off main) and this
/// decides the links, so the rules are unit-tested.
///
/// The process tree decides: a session nests only if walking its real parent chain reaches another
/// session's process before reaching launchd or a GUI app (an app opened from a chat, e.g. Task
/// Autopilot or Terminal, inherits the chat's environment but is not its helper). The inherited
/// CLAUDE_CODE_SESSION_ID / CLAUDE_PID only pick which session owns that process (after a /clear one
/// process has had several ids); they are never trusted on their own. Preferring "not nested" over
/// "nested wrongly": a run whose shell exited (re-parented to launchd) shows as its own row.
public enum Nesting {
    /// One session as the linker sees it.
    public struct Node: Equatable, Sendable {
        public var id: String
        public var pid: Int32?
        public var cwd: String?
        public init(id: String, pid: Int32?, cwd: String?) { self.id = id; self.pid = pid; self.cwd = cwd }
    }

    /// The machine's processes at one moment: parent of each pid, and the working folder of each
    /// running Claude Code process (only those are candidates for pid-less sessions).
    public struct Snapshot: Equatable, Sendable {
        public var parent: [Int32: Int32]
        public var claudeCwds: [Int32: String]
        /// Session pid -> the parent ids it inherited in its environment (only for session pids).
        public var inherited: [Int32: Inherited]
        /// GUI apps (regular or menu-bar): a walk up the tree stops at one.
        public var apps: Set<Int32>
        /// Process start times (seconds since 1970), to tell a pid reused by a new process.
        public var starts: [Int32: Double]
        public init(parent: [Int32: Int32], claudeCwds: [Int32: String], inherited: [Int32: Inherited] = [:],
                    apps: Set<Int32> = [], starts: [Int32: Double] = [:]) {
            self.parent = parent; self.claudeCwds = claudeCwds; self.inherited = inherited
            self.apps = apps; self.starts = starts
        }
    }

    /// The two variables a Claude Code shell exports, as a child process inherited them.
    public struct Inherited: Equatable, Sendable {
        public var sessionId: String?
        public var pid: Int32?
        public init(sessionId: String?, pid: Int32?) { self.sessionId = sessionId; self.pid = pid }
    }

    /// Reads only CLAUDE_CODE_SESSION_ID and CLAUDE_PID out of a KERN_PROCARGS2 buffer (argc, exec
    /// path, argv, then the environment, all NUL-separated). Everything else in it, which can include
    /// secrets, is skipped and never kept. nil = neither present or the buffer is malformed.
    public static func inherited(procArgs b: [UInt8]) -> Inherited? {
        guard b.count > 4 else { return nil }
        let argc = Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
        guard argc >= 0, argc < 100_000 else { return nil }
        var i = 4
        func skipString() { while i < b.count && b[i] != 0 { i += 1 } }
        func skipNULs() { while i < b.count && b[i] == 0 { i += 1 } }
        skipString(); skipNULs()                       // exec path + alignment padding
        for _ in 0..<argc { guard i < b.count else { return nil }; skipString(); i += 1 }
        var sid: String?, pid: Int32?
        let keySid = Array("CLAUDE_CODE_SESSION_ID=".utf8), keyPid = Array("CLAUDE_PID=".utf8)
        while i < b.count, b[i] != 0 {
            let start = i
            skipString()
            let entry = b[start..<i]
            if entry.starts(with: keySid) {
                let v = String(decoding: entry.dropFirst(keySid.count), as: UTF8.self)
                if !v.isEmpty, v.count <= 128 { sid = v }
            } else if entry.starts(with: keyPid) {
                pid = Int32(String(decoding: entry.dropFirst(keyPid.count), as: UTF8.self))
            }
            i += 1
        }
        if let p = pid, p <= 1 { pid = nil }
        return sid == nil && pid == nil ? nil : Inherited(sessionId: sid, pid: pid)
    }

    /// Longest ancestor walk (a process tree is never this deep; guards against a cycle in bad data).
    static let maxHops = 64

    /// Session pids, including ones found for pid-less sessions: such a session gets the pid of the one
    /// running Claude process in its folder that no other session owns. Several candidates count
    /// only if they all lead to the same parent session (one is picked, the link is the same).
    public static func pids(_ nodes: [Node], _ snap: Snapshot) -> [String: Int32] {
        var out: [String: Int32] = [:]
        for n in nodes { if let p = n.pid { out[n.id] = p } }
        let owned = Set(out.values)
        let byPid = Dictionary(out.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        for n in nodes where n.pid == nil {
            guard let cwd = n.cwd, !cwd.isEmpty else { continue }
            let candidates = snap.claudeCwds.filter { $0.value == cwd && !owned.contains($0.key) }.keys.sorted()
            guard let first = candidates.first else { continue }
            if candidates.count == 1 { out[n.id] = first; continue }
            let parents = Set(candidates.map { nearestSession(above: $0, snap, byPid) ?? "" })
            if parents.count == 1, parents.first != "" { out[n.id] = first }
        }
        return out
    }

    /// The nearest ancestor process of `pid` (not `pid` itself) that is a session's, with its session;
    /// nil when the walk reaches launchd or a GUI app first.
    static func nearestSessionPid(above pid: Int32, _ snap: Snapshot, _ byPid: [Int32: String]) -> (pid: Int32, id: String)? {
        var cur = snap.parent[pid]
        var hops = 0
        while let p = cur, p > 1, hops < maxHops {
            if let s = byPid[p] { return (p, s) }
            if snap.apps.contains(p) { return nil }
            cur = snap.parent[p]
            hops += 1
        }
        return nil
    }

    static func nearestSession(above pid: Int32, _ snap: Snapshot, _ byPid: [Int32: String]) -> String? {
        nearestSessionPid(above: pid, snap, byPid)?.id
    }

    /// Never nested: Task Autopilot writes its runs' rows itself and wants them seen.
    public static func neverNests(_ id: String) -> Bool { id.hasPrefix("taskautopilot-") }

    /// A link with the parent's process identity, so a kept link can be checked later.
    public struct Link: Equatable, Sendable {
        public var parent: String
        public var parentPid: Int32
        public var parentStart: Double?
        public init(parent: String, parentPid: Int32, parentStart: Double?) {
            self.parent = parent; self.parentPid = parentPid; self.parentStart = parentStart
        }
    }

    /// child session id -> the top-level session it belongs under. A grandchild goes under the top
    /// (one level of nesting, like a mail thread). Sessions with no session above them are not listed.
    public static func links(_ nodes: [Node], _ snap: Snapshot) -> [String: String] {
        detailedLinks(nodes, snap).mapValues(\.parent)
    }

    public static func detailedLinks(_ nodes: [Node], _ snap: Snapshot) -> [String: Link] {
        let pid = pids(nodes, snap)
        // Several ids can share one process (after /clear); the inherited id picks among them when it
        // is one of that process's ids, else the smallest id (stable).
        let byPid = Dictionary(pid.map { ($0.value, $0.key) }, uniquingKeysWith: { a, b in min(a, b) })
        var direct: [String: (id: String, pid: Int32)] = [:]
        for (id, p) in pid where !neverNests(id) {
            guard let found = nearestSessionPid(above: p, snap, byPid) else { continue }
            var parent = found.id
            if let inh = snap.inherited[p], let s = inh.sessionId, pid[s] == found.pid, inh.pid == nil || inh.pid == found.pid {
                parent = s
            }
            if parent != id { direct[id] = (parent, found.pid) }
        }
        var out: [String: Link] = [:]
        for id in direct.keys {
            var top = direct[id]!
            var seen: Set<String> = [id]
            while let up = direct[top.id], !seen.contains(top.id) { seen.insert(top.id); top = up }
            if top.id != id { out[id] = Link(parent: top.id, parentPid: top.pid, parentStart: snap.starts[top.pid]) }
        }
        return out
    }

    /// Links to keep after a pass: the fresh ones, plus earlier ones the pass no longer finds (the
    /// child's shell exited) while child and parent sessions are both alive and the parent's process
    /// is still the same one (same pid AND start time; a reused pid is a different process).
    public static func keep(old: [String: Link], fresh: [String: Link], live: Set<String>, snap: Snapshot) -> [String: Link] {
        var out = fresh.filter { live.contains($0.key) }
        for (child, l) in old where out[child] == nil && live.contains(child) && live.contains(l.parent) && !neverNests(child) {
            guard let was = l.parentStart, let now = snap.starts[l.parentPid], was == now else { continue }
            out[child] = l
        }
        return out.filter { out[$0.value.parent] == nil }   // no chains / cycles: a parent is never itself nested
    }

    /// Rows from the visible sessions (in order): a child folds under its parent only while the parent
    /// is itself a visible row; a cleared or ended parent leaves its children as normal rows.
    public static func split(_ visible: [String], links: [String: String]) -> (top: [String], children: [String: [String]]) {
        let shown = Set(visible)
        var top: [String] = []
        var kids: [String: [String]] = [:]
        for id in visible {
            if let p = links[id], p != id, shown.contains(p), links[p] == nil { kids[p, default: []].append(id) } else { top.append(id) }
        }
        return (top, kids)
    }

    /// A running Claude Code process, by its short process name: "claude" (desktop app's copy, npm
    /// install) or a version number like "2.1.322" (the native installer names the binary that way).
    public static func isClaudeProcess(name: String) -> Bool {
        if name == "claude" { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// Height under a parent row: the summary line, plus one short line per helper when unfolded
    /// (at most `maxShown`, then "+N more").
    public static let lineHeight = 20.0
    public static let childHeight = 18.0
    public static let maxShown = 5
    public static func height(children n: Int, expanded: Bool) -> Double {
        guard n > 0 else { return 0 }
        guard expanded else { return lineHeight }
        return lineHeight + Double(min(n, maxShown) + (n > maxShown ? 1 : 0)) * childHeight + 4
    }

    /// "2 helper runs · 1 working" for the line under a parent row.
    public static func summary(_ states: [SessionState]) -> String {
        let n = states.count
        var s = n == 1 ? "1 helper run" : "\(n) helper runs"
        let needs = states.filter { $0 == .needsYou }.count
        let working = states.filter { $0 == .working }.count
        let done = states.filter { $0 == .done }.count
        if needs > 0 { s += " \u{00B7} \(needs) waiting" }
        if working > 0 { s += " \u{00B7} \(working) working" }
        else if needs == 0 && done == n { s += " \u{00B7} all finished" }
        return s
    }
}

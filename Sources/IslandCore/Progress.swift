import Foundation

public enum PlanStatus: String, Sendable {
    case pending, inProgress = "in_progress", completed

    init(_ raw: String?) {
        switch raw?.lowercased() {
        case "completed", "done", "complete": self = .completed
        case "in_progress", "in-progress", "active", "started": self = .inProgress
        default: self = .pending
        }
    }
}

public struct PlanItem: Equatable, Sendable {
    public var id: String
    public var content: String
    public var status: PlanStatus
    /// The turn in which this item was last created or updated (see ProgressTracker.turn).
    public var turn: Int = 0
    public init(id: String, content: String, status: PlanStatus, turn: Int = 0) {
        self.id = id; self.content = content; self.status = status; self.turn = turn
    }
}

/// Task-list progress for one session, fed by whichever list tool the session uses:
/// - CLI `TodoWrite {todos:[{content,status}]}` (full replace)
/// - CLI `TaskCreate {subject}` / `TaskUpdate {taskId,status}` (incremental)
/// - Desktop `mcp__ccd_turn__update_plan` with `{items:[{content,status}]}` (full replace),
///   `{advance:true}` or `{done:[1-based...], start:n}` (incremental)
///
/// Progress shown on dots / announced = the current turn only (one rule): the items created or updated
/// since the last prompt (`newTurn`), while the turn is open (until Stop, `endTurn`). TodoWrite and
/// update_plan resend / address the whole plan, so such a write marks every item as this turn's.
/// The expanded row's bar still shows the whole list (`done` / `total`).
public struct ProgressTracker: Equatable, Sendable {
    public private(set) var items: [PlanItem] = []
    /// Turn counter, bumped on every prompt.
    public private(set) var turn = 0
    /// Between a prompt and Stop. Late list updates after Stop still update the items, silently.
    public private(set) var turnOpen = false
    /// When this turn's items all became completed (the dot's green moment), nil otherwise.
    public private(set) var completedAt: Date?
    /// The list came from the desktop app's `update_plan`. The app itself checks off the step in
    /// progress when the reply ends normally, without any tool call saying so: `endTurn(finished:)`
    /// mirrors that. TodoWrite / Task lists are not auto-completed (they say so themselves).
    public private(set) var fromDesktopPlan = false

    public init(items: [PlanItem] = []) { self.items = items }

    /// Most placeholder steps we will invent for `update_plan {done,start}` without a known list.
    public static let maxPlaceholders = 50

    public var total: Int { items.count }
    public var done: Int { items.filter { $0.status == .completed }.count }
    public var current: String? { items.first { $0.status == .inProgress }?.content }
    /// "3 of 6" or nil when there is no list.
    public var label: String? { items.isEmpty ? nil : "\(done) of \(total)" }

    /// This turn's items (created or updated since the last prompt).
    public var turnTotal: Int { items.filter { $0.turn == turn }.count }
    public var turnDone: Int { items.filter { $0.turn == turn && $0.status == .completed }.count }
    /// Progress to show: an open turn that touched at least one item.
    public var hasCurrent: Bool { turnOpen && turnTotal > 0 }
    /// Show the list on the row only while it belongs to the latest request (made or updated since
    /// the last prompt), as the desktop app shows a plan only under the reply that made it. A later
    /// request that never touches the plan hides it, so an old "4 of 5" never sits under "Finished".
    public var isLatest: Bool { turnTotal > 0 }

    public mutating func newTurn() { turn += 1; turnOpen = true; completedAt = nil }
    /// `finished`: the reply ended normally (Stop), not by Esc / an error.
    public mutating func endTurn(finished: Bool = false) {
        if finished, fromDesktopPlan {
            for i in items.indices where items[i].status == .inProgress { items[i].status = .completed }
        }
        turnOpen = false
    }
    /// A wake-up turn (a helper's report, no user prompt) continues the turn before it: its items
    /// stay "this turn's", so the plan step and progress pie carry on.
    public mutating func resumeTurn() { if turn > 0 { turnOpen = true } }

    public static func isListTool(_ tool: String) -> Bool {
        tool == "TodoWrite" || tool == "TaskCreate" || tool == "TaskUpdate" || tool.hasSuffix("update_plan")
    }

    /// Applies one list-tool call. Returns true if it was a list tool.
    /// `now` stamps the green moment when this turn's items all complete (only while the turn is open).
    @discardableResult
    public mutating func apply(tool: String, input: JSONObject, createdTaskId: String? = nil, now: Date = Date()) -> Bool {
        guard applyItems(tool: tool, input: input, createdTaskId: createdTaskId) else { return false }
        if turnOpen {
            let complete = turnTotal > 0 && turnDone == turnTotal
            if !complete { completedAt = nil } else if completedAt == nil { completedAt = now }
        }
        return true
    }

    private mutating func touchAll() { for i in items.indices { items[i].turn = turn } }

    private mutating func applyItems(tool: String, input: JSONObject, createdTaskId: String?) -> Bool {
        switch tool {
        case "TodoWrite":
            fromDesktopPlan = false
            guard let todos = input["todos"] as? [JSONObject] else { return true }
            items = Self.list(todos)
            touchAll()
        case "TaskCreate":
            fromDesktopPlan = false
            let subject = (input["subject"] as? String) ?? (input["description"] as? String) ?? "Task"
            let id = createdTaskId ?? String(items.count + 1)
            if let i = items.firstIndex(where: { $0.id == id }) { items[i].content = subject; items[i].turn = turn }
            else { items.append(PlanItem(id: id, content: subject, status: .pending, turn: turn)) }
        case "TaskUpdate":
            let id = (input["taskId"] as? String) ?? (input["taskId"] as? NSNumber)?.stringValue
            guard let id, let i = items.firstIndex(where: { $0.id == id }) else { return true }
            if let status = input["status"] as? String {
                if status == "deleted" { items.remove(at: i); return true }
                items[i].status = PlanStatus(status)
            }
            if let subject = input["subject"] as? String { items[i].content = subject }
            items[i].turn = turn
        default:
            guard tool.hasSuffix("update_plan") else { return false }
            fromDesktopPlan = true
            defer { touchAll() }   // every update_plan form addresses the whole plan
            if let list = input["items"] as? [JSONObject] {
                items = Self.list(list)
            } else if (input["advance"] as? Bool) == true {
                advance()
            } else if input["done"] != nil || input["start"] != nil {
                let doneIdx = (input["done"] as? [NSNumber])?.map { $0.intValue } ?? []
                let start = (input["start"] as? NSNumber)?.intValue
                // A list we never saw (set before we started watching) gets placeholders, but only up
                // to `maxPlaceholders`; a known list is never grown. Out-of-range indices are ignored.
                let need = items.isEmpty ? min(max(doneIdx.max() ?? 0, start ?? 0), Self.maxPlaceholders) : 0
                while items.count < need {
                    items.append(PlanItem(id: String(items.count + 1), content: "Step \(items.count + 1)", status: .pending))
                }
                for n in doneIdx where n >= 1 && n <= items.count { items[n - 1].status = .completed }
                if let s = start, s >= 1, s <= items.count {
                    for i in items.indices where items[i].status == .inProgress && i != s - 1 { items[i].status = .completed }
                    items[s - 1].status = .inProgress
                }
            }
        }
        return true
    }

    private mutating func advance() {
        if let i = items.firstIndex(where: { $0.status == .inProgress }) {
            items[i].status = .completed
            if let n = items[(i + 1)...].firstIndex(where: { $0.status == .pending }) { items[n].status = .inProgress }
        } else if let n = items.firstIndex(where: { $0.status == .pending }) {
            items[n].status = .inProgress
        }
    }

    private static func list(_ raw: [JSONObject]) -> [PlanItem] {
        raw.enumerated().map { i, t in
            PlanItem(id: (t["id"] as? String) ?? String(i + 1),
                     content: (t["content"] as? String) ?? (t["subject"] as? String) ?? (t["activeForm"] as? String) ?? "Step \(i + 1)",
                     status: PlanStatus(t["status"] as? String))
        }
    }
}

/// Human labels and estimate keys for a tool call.
public enum StepLabel {
    /// A one-line, non-empty string from a tool input field.
    static func plain(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        let line = s.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.isEmpty ? nil : line
    }

    public static func label(tool: String, input: JSONObject?) -> String {
        let input = input ?? [:]
        func file(_ key: String = "file_path") -> String? {
            (input[key] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
        }
        switch tool {
        case "Bash":
            // Claude writes a plain-words description for each command ("Run the tests"); show that,
            // never the raw shell text.
            if let d = plain(input["description"]) { return clip(d, 60) }
            return "Running a command"
        case "Edit", "MultiEdit": return "Editing " + (file() ?? "a file")
        case "Write": return "Writing " + (file() ?? "a file")
        case "NotebookEdit": return "Editing " + (file("notebook_path") ?? "a notebook")
        case "Read": return "Reading " + (file() ?? "a file")
        case "Grep": return "Searching the code"
        case "Glob": return "Finding files"
        case "WebFetch":
            let host = (input["url"] as? String).flatMap { URL(string: $0)?.host } ?? "the web"
            return "Fetching " + host
        case "WebSearch": return "Searching the web"
        case "Task", "Agent":
            return "Helper: " + clip(plain(input["description"]) ?? "working on a piece", 50)
        case "AskUserQuestion": return "Asking you a question"
        case "ExitPlanMode": return "Plan ready for review"
        case "TodoWrite", "TaskCreate", "TaskUpdate": return "Updating task list"
        default:
            if tool.hasSuffix("update_plan") { return "Updating task list" }
            if tool.hasPrefix("mcp__") {
                let parts = tool.components(separatedBy: "__")
                let server = parts.count > 1 ? parts[1].lowercased() : ""
                if server.contains("chrome") { return "Working in Chrome" }
                if server.contains("browser") { return "Working in the browser" }
                if server.contains("computer") { return "Using your Mac" }
                if server.contains("artifact") { return "Publishing a page" }
                let words = (parts.last ?? tool).replacingOccurrences(of: "_", with: " ")
                return "Using " + words
            }
            return "Using " + tool
        }
    }

    /// Estimate history key: tool name, plus the command word of a Bash command
    /// (so `npm test` and `npm run build` share "Bash:npm", and `git status` is "Bash:git").
    /// Setup is skipped to find the real command: `VAR=value` assignments (alone or as prefixes),
    /// `cd` / `export` / `source` segments, and `env` / `time` / `nohup` / `exec` / `command` wrappers.
    public static func estimateKey(tool: String, input: JSONObject?) -> String {
        guard tool == "Bash", let cmd = input?["command"] as? String else { return tool }
        let setup: Set<String> = ["cd", "pushd", "popd", "export", "unset", "set", "source", ".", "local", "true", ":"]
        let wrappers: Set<String> = ["env", "time", "nohup", "exec", "command", "builtin"]
        for segment in cmd.components(separatedBy: CharacterSet(charactersIn: ";|&\n")) {
            var words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            while let w = words.first, isAssignment(w) || wrappers.contains(w) || (w.hasPrefix("-") && w.count > 1) {
                words.removeFirst()
            }
            guard var first = words.first, !setup.contains(first) else { continue }
            first = first.trimmingCharacters(in: CharacterSet(charactersIn: "\"'(){}"))
            let name = URL(fileURLWithPath: first).lastPathComponent
            if !name.isEmpty && !setup.contains(name) { return "Bash:\(name)" }
        }
        return "Bash"
    }

    /// `NAME=value` with a shell identifier before the `=`.
    static func isAssignment(_ w: String) -> Bool {
        guard let eq = w.firstIndex(of: "="), eq != w.startIndex else { return false }
        let name = w[..<eq]
        return name.first.map { $0 == "_" || $0.isLetter } == true && name.allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    static func clip(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)) + "\u{2026}"
    }
}

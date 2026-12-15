import Foundation

public enum SessionState: String, Sendable, Comparable {
    case needsYou, working, done, idle

    /// Sort / attention priority: needs-you first, then just-finished (done relaxes to idle after
    /// `doneToIdle`, so every done row is recent), then working, then idle.
    public var priority: Int {
        switch self { case .needsYou: 0; case .done: 1; case .working: 2; case .idle: 3 }
    }
    public static func < (a: Self, b: Self) -> Bool { a.priority < b.priority }
}

public enum Entrypoint: String, Sendable {
    case cli, desktop, unknown
}

public struct Session: Identifiable, Sendable {
    public let id: String
    public var cwd: String?
    public var title: String?          // desktop session name from ~/.claude/sessions/<pid>.json
    public var firstPrompt: String?
    public var state: SessionState = .idle
    public var stateSince: Date
    public var stepLabel: String = "Starting"
    public var stepStartedAt: Date
    public var stepKey: String?        // estimate key while a tool runs
    /// Background helpers the last finished reply left running (0 = none). While > 0 the session stays
    /// "working" and is exempt from the stuck-working rule (helpers can run quietly for a long time).
    public var helpers = 0
    public var progress = ProgressTracker()
    public var lastEventAt: Date
    public var pid: Int32?
    public var transcriptPath: String?
    public var entrypoint: Entrypoint = .unknown
    /// Desktop app's own id for the session (e.g. "local_6c36..."), used for its deep link.
    public var hostSessionId: String?
    public var hasHookEvents = false
    public var attentionReason: String?
    /// Text of the question when needs-you came from AskUserQuestion.
    public var question: String?
    /// Final assistant message from the Stop hook payload, if Claude Code sent one.
    public var lastMessage: String?
    /// The step that was running when the session stopped (for the "Finished · <step>" fallback).
    public var lastStep: String?
    /// The last tool result was an error (Clawd sweats); cleared by the next successful tool.
    public var lastToolFailed = false
    /// When the current (or last) request started: the prompt that began it. nil = not seen.
    public var requestStartedAt: Date?
    /// How long the last finished request took (prompt to the reply's end), frozen at that moment.
    public var lastRequestSeconds: Double?
    var pendingTools: [String: (key: String, label: String, start: Date)] = [:]
    /// A turn is under way: a prompt or a tool of the chat itself was seen and no Stop / interruption since.
    public var turnOpen = false
    /// Last event from the chat itself (helper events do not count): the registry "idle" check
    /// compares against this.
    public var lastTurnEventAt: Date
    /// The last turn was stopped by the user (Esc / Stop / a rejected tool) rather than finishing.
    /// Such a turn ends quietly: Idle, no alert, no celebration. Cleared by the next prompt.
    public var interrupted = false
    /// Open asks: who is waiting on the user (the chat itself, "main", or a helper's agent id), oldest
    /// first. The row is "Needs you" while any is open (reason / question from the newest one).
    public internal(set) var asks: [Ask] = []
    /// The chat's own state, as it would be without asks (working / done / idle). `state` is derived:
    /// needs-you while asks are open, else this; `stateSince` likewise (so a restore is no new finish).
    public internal(set) var baseState: SessionState = .idle
    var baseSince: Date
    /// Helpers known to run in the background (from Stop's running list, until they report back).
    /// Their asks survive a Stop or an interruption of the chat; other helpers' asks do not.
    var backgroundHelpers: Set<String> = []
    /// The running request clock was started by a wake-up turn, not by the user: not a request of its
    /// own, so its time is not recorded in the request-time history.
    var wakeUpClock = false

    /// The text for the row's "what is it doing" line: while working, the plan item in progress
    /// (when this turn has a task list) reads better than the tool of the moment; otherwise the step.
    public var displayStep: String {
        if state == .working, turnOpen, progress.hasCurrent, let c = progress.current, !c.isEmpty { return c }
        return stepLabel
    }

    /// The tool of the moment when `displayStep` shows a plan item instead (for a tooltip), else nil.
    public var toolDetail: String? {
        displayStep == stepLabel ? nil : stepLabel
    }

    public init(id: String, now: Date) {
        self.id = id
        stateSince = now
        stepStartedAt = now
        lastEventAt = now
        lastTurnEventAt = now
        baseSince = now
    }

    /// Who asked: the chat itself.
    public static let mainAsker = "main"

    /// Needs-you only because helpers asked (the chat itself is not waiting on the user).
    public var onlyHelpersAsk: Bool {
        !asks.isEmpty && !asks.contains { $0.who == Self.mainAsker }
    }

    public var folderName: String {
        guard let cwd, !cwd.isEmpty else { return "?" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// Session name: the desktop title if known, else the first prompt, else the folder.
    public var displayName: String {
        if let t = title, !t.isEmpty { return t }
        if let p = firstPrompt, !p.isEmpty { return p }
        return folderName
    }
}

public struct StateChange: Equatable, Sendable {
    public let sessionId: String
    public let from: SessionState?
    public let to: SessionState?   // nil = removed
    /// The last open ask closed and the row went back to the chat's own, unchanged state: not a new
    /// finish (no done alert, chime, celebration or finish count).
    public var restored = false
    public init(sessionId: String, from: SessionState?, to: SessionState?, restored: Bool = false) {
        self.sessionId = sessionId; self.from = from; self.to = to; self.restored = restored
    }
}

/// Someone waiting on the user: the chat itself (`Session.mainAsker`) or a helper (its agent id).
public struct Ask: Equatable, Sendable {
    public var who: String
    public var reason: String
    public var question: String?
    public var since: Date
    /// An on-screen dialog (permission, question card). False for a reply that ends on a question,
    /// which stays until the user answers whatever Claude Code says about dialogs.
    public var dialog = true
}

/// Snapshot of ~/.claude/sessions/<pid>.json (written by Claude Code itself for every live session,
/// desktop and CLI alike).
public struct RegistryEntry: Equatable, Sendable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String?
    public var entrypoint: String?
    public var name: String?
    public var status: String?
    public var updatedAt: Date?
    public var hostSessionId: String?
    /// When `status` last changed (`statusUpdatedAt`; falls back to `updatedAt`).
    public var statusAt: Date?

    public init(pid: Int32, sessionId: String, cwd: String? = nil, entrypoint: String? = nil,
                name: String? = nil, status: String? = nil, updatedAt: Date? = nil, hostSessionId: String? = nil) {
        self.pid = pid; self.sessionId = sessionId; self.cwd = cwd; self.entrypoint = entrypoint
        self.name = name; self.status = status; self.updatedAt = updatedAt; self.hostSessionId = hostSessionId
        self.statusAt = updatedAt
    }

    public static func parse(_ data: Data) -> RegistryEntry? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject,
              let pid = (o["pid"] as? NSNumber)?.int32Value,
              let sid = o["sessionId"] as? String else { return nil }
        let upd = (o["updatedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        var r = RegistryEntry(pid: pid, sessionId: sid, cwd: o["cwd"] as? String,
                              entrypoint: o["entrypoint"] as? String, name: o["name"] as? String,
                              status: o["status"] as? String, updatedAt: upd,
                              hostSessionId: o["hostSessionId"] as? String)
        if let st = (o["statusUpdatedAt"] as? NSNumber) { r.statusAt = Date(timeIntervalSince1970: st.doubleValue / 1000) }
        return r
    }
}

/// The per-session state machine. Not thread safe: drive it from one queue (the app uses main).
public final class SessionStore {
    public struct Config: Sendable {
        /// Ghost rules (see DECISIONS.md).
        public var unknownPidTTL: TimeInterval = 30 * 60      // no pid known: drop after 30 min silence
        public var maxSilence: TimeInterval = 6 * 3600         // drop anything silent this long
        public var doneToIdle: TimeInterval = 10 * 60          // "done" relaxes to "idle"
        public var stuckWorkingToIdle: TimeInterval = 20 * 60  // working, no tool running, no events
        public var registryFreshness: TimeInterval = 15 * 60   // registry-only sessions must be this fresh
        public var registryGrace: TimeInterval = 120            // fallback session missing from registry
        /// A hook session whose registry entry has said "idle" this long, after its last own event,
        /// with no Stop: the turn was interrupted (Esc, Stop button, a rejected tool).
        public var interruptGrace: TimeInterval = 15
        public init() {}
    }

    public private(set) var sessions: [String: Session] = [:]
    /// Tombstones: session id -> when it ended. Fallback sources may not resurrect an ended session
    /// unless they show activity after the end. Bounded (count and age).
    public private(set) var ended: [String: Date] = [:]
    static let maxTombstones = 500
    static let tombstoneTTL: TimeInterval = 24 * 3600
    /// Session ids in the latest ~/.claude/sessions scan (nil until the first scan).
    public private(set) var liveRegistryIds: Set<String>?
    public var history: EstimateHistory
    /// Whole-request durations per folder (for "time left"); persisted by the app like `history`.
    public var requests: RequestHistory = RequestHistory()
    public var config: Config
    /// Set whenever `history` changes, so the app can persist it.
    public private(set) var historyDirty = false

    public init(history: EstimateHistory = EstimateHistory(), config: Config = Config()) {
        self.history = history
        self.config = config
    }

    public func markHistorySaved() { historyDirty = false }

    /// needs-you pinned on top, then just finished, working, idle; newest activity first within a group.
    public var ordered: [Session] {
        sessions.values.sorted {
            $0.state != $1.state ? $0.state < $1.state : $0.lastEventAt > $1.lastEventAt
        }
    }

    public func session(_ id: String) -> Session? { sessions[id] }

    // MARK: Gate

    /// The one rule for whether a source may touch session `id` with news from time `at`:
    /// - hook events always count (authoritative; they also revive an ended session, e.g. a resume);
    /// - fallbacks never revive an ended session with news from before (or at) its end;
    /// - transcripts are ignored once a session reports through hooks. Registry entries still attach
    ///   pid / title / deep-link id to hook sessions (applyRegistry keeps them from driving state).
    public func accepts(sessionId id: String, origin: EventOrigin, at: Date?) -> Bool {
        if origin == .hook { return true }
        if let endedAt = ended[id], (at ?? .distantPast) <= endedAt { return false }
        return origin == .registry || sessions[id]?.hasHookEvents != true
    }

    /// For the transcript watcher (which runs off the main thread): session id -> skip the
    /// transcript while its file is not modified after this date. Mirrors `accepts` for transcripts.
    public var transcriptSkip: [String: Date] {
        var out = ended
        for (id, s) in sessions where s.hasHookEvents { out[id] = .distantFuture }
        return out
    }

    // MARK: Events

    @discardableResult
    public func apply(_ e: HookEvent) -> [StateChange] {
        let now = e.receivedAt
        if e.kind == .sessionEnd {
            return remove(e.sessionId, at: now).map { [$0] } ?? []
        }
        guard accepts(sessionId: e.sessionId, origin: e.origin, at: now) else { return [] }
        ended.removeValue(forKey: e.sessionId)
        var s = sessions[e.sessionId] ?? Session(id: e.sessionId, now: now)
        let isNew = sessions[e.sessionId] == nil
        if e.origin == .hook { s.hasHookEvents = true }

        let before: SessionState? = isNew ? nil : s.state
        let baseBefore = s.baseState
        s.lastEventAt = max(s.lastEventAt, now)
        if let c = e.cwd, !c.isEmpty { s.cwd = c }
        if let t = e.transcriptPath { s.transcriptPath = t }
        if let p = e.pid { s.pid = p }

        // Events fired inside a helper (subagent) are the helper's, not the chat's turn: they keep the
        // session alive but never change its step, plan, running tools or state, except that a helper
        // asking for permission or with a question still needs the user.
        if e.agentId != nil, e.origin == .hook {
            applyHelper(&s, e, isNew: isNew, now)
            return finish(&s, before: before, baseBefore: baseBefore)
        }
        // (Notifications are not turn activity: the 60 s "waiting for your input" nudge comes after the turn.)
        if e.kind != .notification && e.kind != .other { s.lastTurnEventAt = max(s.lastTurnEventAt, now) }
        // The chat's own next step closes its own ask (it got its answer, or moved on without one).
        if [.userPromptSubmit, .preToolUse, .postToolUse, .postToolUseFailure, .stop].contains(e.kind) {
            closeAsk(&s, Session.mainAsker)
        }
        // A wake-up is a helper reporting back: that helper is not waiting on the user any more.
        if e.isWakeUp, let p = e.prompt {
            for id in Self.taskIds(p) { closeAsk(&s, id); s.backgroundHelpers.remove(id) }
        }

        // A task-list update that arrives after Stop belongs to the finished turn: update the list
        // silently, no state change (it must not look like the session started working again).
        if e.kind == .preToolUse || e.kind == .postToolUse || e.kind == .postToolUseFailure, s.baseState == .done,
           let tool = e.toolName, ProgressTracker.isListTool(tool) {
            let applyHere = e.kind == .preToolUse ? e.origin != .hook : e.origin == .hook
            if applyHere, let input = e.toolInput {
                s.progress.apply(tool: tool, input: input, createdTaskId: e.createdTaskId, now: now)
            }
            return finish(&s, before: before, baseBefore: baseBefore)
        }

        switch e.kind {
        case .sessionStart:
            if isNew || e.source == "startup" || e.source == "clear" { set(&s, .idle, now) }
            step(&s, "Ready", now)
        case .userPromptSubmit where e.isWakeUp:
            // A helper's report woke the chat up: the same piece of work carries on. Keep the name,
            // the plan (and its progress), and the request clock unless that request already ended.
            s.turnOpen = true
            s.interrupted = false
            s.progress.resumeTurn()
            if s.requestStartedAt == nil || s.lastRequestSeconds != nil {
                s.requestStartedAt = now
                s.lastRequestSeconds = nil
                s.wakeUpClock = true
            }
            set(&s, .working, now)
            step(&s, "Thinking\u{2026}", now)
        case .userPromptSubmit:
            if s.firstPrompt == nil, let p = e.prompt { s.firstPrompt = Self.snippet(p) }
            s.lastMessage = nil
            s.lastToolFailed = false         // a new turn starts without the old error
            s.progress.newTurn()             // progress = only what this turn creates / updates
            s.requestStartedAt = now
            s.lastRequestSeconds = nil
            s.wakeUpClock = false
            s.turnOpen = true
            s.interrupted = false
            set(&s, .working, now)
            step(&s, "Thinking\u{2026}", now)
        case .preToolUse:
            let tool = e.toolName ?? "tool"
            let label = StepLabel.label(tool: tool, input: e.toolInput)
            s.turnOpen = true
            step(&s, label, now)
            set(&s, .working, now)
            if tool == "AskUserQuestion" || tool == "ExitPlanMode" {
                openAsk(&s, Session.mainAsker, tool == "AskUserQuestion" ? "Has a question for you" : "Plan ready for your review",
                        question: tool == "AskUserQuestion" ? LastMessage.question(from: e.toolInput) : nil, now)
            } else {
                if !ProgressTracker.isListTool(tool) {
                    let key = StepLabel.estimateKey(tool: tool, input: e.toolInput)
                    s.stepKey = key
                    s.pendingTools[e.toolUseId ?? "?"] = (key, label, now)
                }
            }
            // Transcript fallback has no PostToolUse with a task id, so apply list tools here.
            if e.origin != .hook, ProgressTracker.isListTool(tool), let input = e.toolInput {
                s.progress.apply(tool: tool, input: input, now: now)
            }
        case .postToolUseFailure where e.isInterrupt:
            // The user stopped the turn while this tool ran: no Stop will come.
            endInterrupted(&s, now)
        case .postToolUse, .postToolUseFailure:
            let tool = e.toolName ?? "tool"
            s.turnOpen = true
            s.lastToolFailed = e.toolError || e.kind == .postToolUseFailure
            if let pending = s.pendingTools.removeValue(forKey: e.toolUseId ?? "?") {
                let secs = e.durationMs.map { $0 / 1000 } ?? now.timeIntervalSince(pending.start)
                history.record(key: pending.key, seconds: secs)
                historyDirty = true
            }
            if e.origin == .hook, ProgressTracker.isListTool(tool), let input = e.toolInput {
                s.progress.apply(tool: tool, input: input, createdTaskId: e.createdTaskId, now: now)
            }
            set(&s, .working, now)
            // Parallel tools: while another one still runs, keep showing it rather than "Thinking…".
            let running = s.pendingTools.values.max { $0.start < $1.start }
            step(&s, e.stepLabel ?? running?.label ?? "Thinking\u{2026}", now)
            if e.stepLabel == nil, let running { s.stepKey = running.key; s.stepStartedAt = running.start }
        case .permissionRequest:
            // AskUserQuestion / ExitPlanMode also pass through the permission step; their PreToolUse
            // already said what they want ("Has a question for you"), which reads better.
            let isQuestionTool = ["AskUserQuestion", "ExitPlanMode"].contains(e.toolName ?? "")
            if !(isQuestionTool && s.asks.contains { $0.who == Session.mainAsker }) {
                openAsk(&s, Session.mainAsker, "Wants permission" + (e.toolName.map { ": \($0)" } ?? ""), question: nil, now)
            }
        case .notification:
            if Self.notificationNeedsYou(type: e.notificationType, message: e.message) {
                // A reminder for a dialog already counted (we cannot tell whose): nothing new.
                if s.asks.isEmpty { openAsk(&s, Session.mainAsker, e.message ?? "Needs your attention", question: nil, now) }
            } else if e.notificationType == "idle_prompt" {
                // Claude Code only sends this when no request runs, no dialog is open and no helper runs
                // in the background, ~60 s after the turn ended (checked in the 2.1.345 binary). So no
                // dialog is waiting: close every dialog ask (a helper that was Esc'd or killed never
                // says so), silently. A reply ending on a question still waits for the user.
                s.asks.removeAll { $0.dialog }
                s.backgroundHelpers.removeAll()
                // And a turn we still think runs ended without a Stop (Esc, a rejected tool, an API error).
                if s.turnOpen, s.helpers == 0 { endInterrupted(&s, now) }
            }
        case .stop where e.closingQuestion != nil:
            s.backgroundHelpers.formUnion(e.backgroundTasks.map(\.id))
            // The reply ends by asking the user something: waiting on them, not finished.
            s.helpers = e.backgroundTasks.count
            s.pendingTools.removeAll()
            s.lastToolFailed = false
            if let m = e.lastAssistantMessage { s.lastMessage = m }
            s.progress.endTurn(finished: true)
            endRequest(&s, e)
            s.turnOpen = false
            set(&s, .done, now)
            openAsk(&s, Session.mainAsker, "Asked you a question", question: e.closingQuestion, now)
            if let i = s.asks.firstIndex(where: { $0.who == Session.mainAsker }) { s.asks[i].dialog = false }
            step(&s, "Waiting for your answer", now)
        case .stop where !e.backgroundTasks.isEmpty:
            // The reply ended but helpers it started are still running: not finished yet.
            s.pendingTools.removeAll()
            if let m = e.lastAssistantMessage { s.lastMessage = m }
            s.helpers = e.backgroundTasks.count
            s.backgroundHelpers.formUnion(e.backgroundTasks.map(\.id))
            s.turnOpen = false
            closeForegroundHelperAsks(&s)
            set(&s, .working, now)
            step(&s, BackgroundTasks.summary(e.backgroundTasks) ?? "Waiting on helpers", now)
        case .stop:
            s.helpers = 0
            s.pendingTools.removeAll()
            s.lastToolFailed = false
            if let m = e.lastAssistantMessage { s.lastMessage = m }
            if s.baseState != .done { s.lastStep = s.stepLabel }
            // Nothing is left running, so no foreground helper can still be waiting on the user. Helpers
            // we saw launched in the background keep their asks (the running list may have missed one).
            closeForegroundHelperAsks(&s)
            s.progress.endTurn(finished: true)
            s.turnOpen = false
            endRequest(&s, e)
            set(&s, .done, now)
            step(&s, "Finished", now)
        case .subagentStop, .sessionEnd, .other:
            break
        }
        return finish(&s, before: before, baseBefore: baseBefore)
    }

    /// Derives the shown state from the chat's own state and the open asks, stores the session and
    /// reports the change. A change out of needs-you to an unchanged own state is a restore.
    private func finish(_ s: inout Session, before: SessionState?, baseBefore: SessionState) -> [StateChange] {
        derive(&s)
        sessions[s.id] = s
        guard before != s.state else { return [] }
        let restored = before == .needsYou && s.state != .needsYou && s.baseState == baseBefore
        return [StateChange(sessionId: s.id, from: before, to: s.state, restored: restored)]
    }

    private func derive(_ s: inout Session) {
        let st: SessionState = s.asks.isEmpty ? s.baseState : .needsYou
        if s.state != st {
            s.state = st
            s.stateSince = s.asks.isEmpty ? s.baseSince : (s.asks.map(\.since).min() ?? s.baseSince)
        }
        s.attentionReason = s.asks.last?.reason
        s.question = s.asks.last?.question
    }

    /// Opens (or updates, keeping its start) the ask of `who`.
    private func openAsk(_ s: inout Session, _ who: String, _ reason: String, question: String?, _ now: Date) {
        if let i = s.asks.firstIndex(where: { $0.who == who }) {
            s.asks[i].reason = reason
            s.asks[i].question = question
        } else {
            s.asks.append(Ask(who: who, reason: reason, question: question, since: now))
        }
    }

    private func closeAsk(_ s: inout Session, _ who: String) {
        s.asks.removeAll { $0.who == who }
    }

    /// Closes the asks of helpers not known to run in the background: once the chat's turn is over
    /// (Stop, Esc) a foreground helper is gone with it, and it sends no further event to say so.
    private func closeForegroundHelperAsks(_ s: inout Session) {
        s.asks.removeAll { $0.who != Session.mainAsker && !s.backgroundHelpers.contains($0.who) }
    }

    /// The `<task-id>`s in a task-notification prompt.
    static func taskIds(_ text: String) -> [String] {
        var out: [String] = []
        var rest = text[...]
        while let a = rest.range(of: "<task-id>"), let b = rest.range(of: "</task-id>", range: a.upperBound..<rest.endIndex) {
            out.append(rest[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines))
            rest = rest[b.upperBound...]
        }
        return out
    }

    /// An event from inside a helper (it carries `agent_id`). Keeps the session alive; only a helper
    /// that needs the user (permission, a question) changes the row, and the row goes back to what it
    /// showed once that helper carries on.
    private func applyHelper(_ s: inout Session, _ e: HookEvent, isNew: Bool, _ now: Date) {
        guard let who = e.agentId else { return }
        let tool = e.toolName ?? ""
        switch e.kind {
        case .permissionRequest:
            openAsk(&s, who, "A helper wants permission" + (e.toolName.map { ": \($0)" } ?? ""), question: nil, now)
        case .preToolUse where tool == "AskUserQuestion":
            openAsk(&s, who, "A helper has a question for you", question: LastMessage.question(from: e.toolInput), now)
        case .notification:
            if Self.notificationNeedsYou(type: e.notificationType, message: e.message), !s.asks.contains(where: { $0.who == who }) {
                openAsk(&s, who, e.message ?? "A helper needs your attention", question: nil, now)
            }
        case .preToolUse, .postToolUse, .postToolUseFailure, .subagentStop, .stop:
            // This helper got its answer and moved on (or finished): only its own ask closes.
            closeAsk(&s, who)
            if isNew {
                // First news of this session comes from a helper: it is busy, we just do not know with what.
                set(&s, .working, now)
                step(&s, "A helper is working", now)
            }
        default:
            break
        }
    }

    /// The user stopped the turn (Esc, the Stop button, a rejected tool): Claude Code sends no Stop.
    /// End it quietly: Idle, no alert, no celebration, nothing recorded as a finished request.
    private func endInterrupted(_ s: inout Session, _ now: Date) {
        s.turnOpen = false
        s.interrupted = true
        s.pendingTools.removeAll()
        closeAsk(&s, Session.mainAsker)   // the chat's own dialog went with the turn
        closeForegroundHelperAsks(&s)     // and so did foreground helpers (they send nothing more)
        if s.baseState != .done && s.baseState != .idle { s.lastStep = s.stepLabel }
        // The request is over, unfinished: freeze its clock without recording it, so a later
        // wake-up starts a fresh clock instead of continuing this one.
        if let start = s.requestStartedAt, s.lastRequestSeconds == nil {
            s.lastRequestSeconds = max(0, now.timeIntervalSince(start))
        }
        s.progress.endTurn()
        set(&s, .idle, now)
        step(&s, "Stopped", now)
    }

    /// Permission prompts and questions are "needs you"; the 60s "waiting for your input" idle nudge
    /// is not (the session already showed done when it stopped).
    static func notificationNeedsYou(type: String?, message: String?) -> Bool {
        switch type {
        case "permission_prompt", "elicitation_dialog": return true
        case "idle_prompt", "auth_success": return false
        default:
            let m = (message ?? "").lowercased()
            if m.contains("waiting for your input") { return false }
            return m.contains("permission") || m.contains("needs your") || m.contains("approve")
        }
    }

    // MARK: Registry (~/.claude/sessions/*.json)

    /// Attaches pid / title / entrypoint, and drives state for sessions that never sent a hook.
    @discardableResult
    public func applyRegistry(_ entries: [RegistryEntry], now: Date = Date()) -> [StateChange] {
        var out: [StateChange] = []
        liveRegistryIds = Set(entries.map(\.sessionId))
        for r in entries {
            guard accepts(sessionId: r.sessionId, origin: .registry, at: r.updatedAt) else { continue }
            let existing = sessions[r.sessionId]
            if existing == nil {
                // Only adopt sessions that are busy or touched recently; hours-old idle tabs stay out.
                let fresh = r.updatedAt.map { now.timeIntervalSince($0) < config.registryFreshness } ?? false
                guard r.status == "busy" || fresh else { continue }
            }
            var s = existing ?? Session(id: r.sessionId, now: r.updatedAt ?? now)
            let before: SessionState? = existing?.state
            let baseBefore = s.baseState
            s.pid = r.pid
            if let c = r.cwd, s.cwd == nil { s.cwd = c }
            if let n = r.name, !n.isEmpty { s.title = n }
            if let h = r.hostSessionId { s.hostSessionId = h }
            s.entrypoint = r.entrypoint == "claude-desktop" ? .desktop : (r.entrypoint == nil ? s.entrypoint : .cli)
            if let wait = Self.interruptWait(s, r, now: now, grace: config.interruptGrace), wait <= 0 {
                // Claude Code went idle after the chat's last event and no Stop followed: interrupted.
                endInterrupted(&s, now)
            }
            if !s.hasHookEvents, let st = r.status {
                let lower = st.lowercased()
                if lower == "busy" {
                    if s.asks.isEmpty && s.baseState != .working { set(&s, .working, now); step(&s, "Working", now) }
                } else if lower.contains("wait") || lower.contains("input") || lower.contains("perm") {
                    if s.asks.isEmpty { openAsk(&s, Session.mainAsker, "Needs your attention", question: nil, now) }
                } else if lower == "idle", s.baseState == .working || existing == nil {
                    set(&s, existing == nil ? .idle : .done, now)
                    step(&s, existing == nil ? "Ready" : "Finished", now)
                }
                if lower == "busy" || lower == "idle" { closeAsk(&s, Session.mainAsker) }
                if let u = r.updatedAt { s.lastEventAt = max(s.lastEventAt, u) }
            }
            out += finish(&s, before: before, baseBefore: baseBefore)
        }
        return out
    }

    /// Seconds until the registry entry shows that hook session `s` was interrupted (<= 0: it was),
    /// or nil when it does not look interrupted: the turn is open, no helpers are left running,
    /// and Claude Code reports "idle" since after the chat's last own event.
    static func interruptWait(_ s: Session, _ r: RegistryEntry, now: Date, grace: TimeInterval) -> TimeInterval? {
        // Never while anyone waits on the user: what the registry says during a dialog is unverified.
        guard s.hasHookEvents, s.turnOpen, s.helpers == 0, s.asks.isEmpty, r.status?.lowercased() == "idle",
              s.baseState == .working,
              let at = r.statusAt ?? r.updatedAt, at > s.lastTurnEventAt else { return nil }
        return grace - now.timeIntervalSince(at)
    }

    /// When to look at these registry entries again to catch an interrupted turn (the registry file
    /// does not change again once idle), or nil when none is pending.
    public func interruptRecheck(_ entries: [RegistryEntry], now: Date = Date()) -> TimeInterval? {
        entries.compactMap { r in sessions[r.sessionId].flatMap { Self.interruptWait($0, r, now: now, grace: config.interruptGrace) } }
            .filter { $0 > 0 }.min()
    }

    // MARK: Housekeeping

    /// Removes ghosts: dead pid, or silent too long. Returns removed ids.
    @discardableResult
    public func expireGhosts(now: Date = Date(), isAlive: (Int32) -> Bool) -> [String] {
        var removed: [String] = []
        for (id, s) in sessions {
            let silent = now.timeIntervalSince(s.lastEventAt)
            let dead: Bool
            if let pid = s.pid { dead = !isAlive(pid) }
            else { dead = silent > config.unknownPidTTL }
            // Fallback-only sessions must still be listed in ~/.claude/sessions (after a short grace,
            // since a transcript line can land before the registry file does).
            let fallbackOnly = accepts(sessionId: id, origin: .transcript, at: now)
            let unlisted = fallbackOnly && liveRegistryIds.map { !$0.contains(id) } == true
                && silent > config.registryGrace
            if dead || unlisted || silent > config.maxSilence {
                remove(id, at: now)
                removed.append(id)
            }
        }
        return removed
    }

    /// Time-based relaxations (no alerts): done -> idle, stuck working -> idle.
    @discardableResult
    public func relax(now: Date = Date()) -> [StateChange] {
        var out: [StateChange] = []
        for (_, var s) in sessions {
            let silent = now.timeIntervalSince(s.lastEventAt)
            var to: SessionState?
            if s.baseState == .done && now.timeIntervalSince(s.baseSince) > config.doneToIdle { to = .idle }
            if s.baseState == .working && s.asks.isEmpty && s.pendingTools.isEmpty && s.helpers == 0
                && silent > config.stuckWorkingToIdle { to = .idle }
            if let to {
                let from = s.state, baseBefore = s.baseState
                set(&s, to, now)
                if s.asks.isEmpty { step(&s, "Idle", now) }
                out += finish(&s, before: from, baseBefore: baseBefore)
            }
        }
        return out
    }

    // MARK: helpers

    /// The only way sessions leave: always leaves a tombstone, so fallbacks cannot resurrect them.
    @discardableResult
    private func remove(_ id: String, at now: Date) -> StateChange? {
        tombstone(id, at: now)
        guard let old = sessions.removeValue(forKey: id) else { return nil }
        return StateChange(sessionId: id, from: old.state, to: nil)
    }

    private func tombstone(_ id: String, at now: Date) {
        ended[id] = now
        ended = ended.filter { now.timeIntervalSince($0.value) < Self.tombstoneTTL }
        if ended.count > Self.maxTombstones {
            for (k, _) in ended.sorted(by: { $0.value < $1.value }).prefix(ended.count - Self.maxTombstones) {
                ended.removeValue(forKey: k)
            }
        }
    }

    /// The reply ended (finished, or ended by asking the user): freeze the request's length and, for
    /// live hook events (not transcript replays, which would count old requests again), remember it.
    private func endRequest(_ s: inout Session, _ e: HookEvent) {
        guard let start = s.requestStartedAt, s.lastRequestSeconds == nil else { return }
        let took = e.receivedAt.timeIntervalSince(start)
        guard took >= 0 else { return }
        s.lastRequestSeconds = took
        if e.origin == .hook, !s.wakeUpClock, let cwd = s.cwd {
            requests.record(folder: cwd, seconds: took)
            requestsDirty = true
        }
    }

    /// Set whenever `requests` changes, so the app can persist it.
    public private(set) var requestsDirty = false
    public func markRequestsSaved() { requestsDirty = false }

    /// Time left for a working session's request (nil = no basis for a guess).
    public func timeLeft(for s: Session, now: Date = Date()) -> TimeLeft? {
        // A wake-up's fresh clock measures no request of its own: no basis for "time left".
        guard s.state == .working, !s.wakeUpClock else { return nil }
        let elapsed = now.timeIntervalSince(s.requestStartedAt ?? s.stateSince)
        let cur = s.progress.hasCurrent
        let stepLeft = s.stepKey.flatMap { history.median(key: $0) }.map { $0 - now.timeIntervalSince(s.stepStartedAt) }
        return TimeLeft.estimate(elapsed: elapsed, done: cur ? s.progress.turnDone : 0, total: cur ? s.progress.turnTotal : 0,
                                 folderMedian: requests.median(folder: s.cwd), stepRemaining: stepLeft)
    }

    /// Sets the chat's own state (never needs-you: that comes from open asks). `finish` derives the row.
    private func set(_ s: inout Session, _ st: SessionState, _ now: Date) {
        precondition(st != .needsYou, "needs-you is derived from asks")
        if s.baseState != st { s.baseState = st; s.baseSince = now }
    }

    private func step(_ s: inout Session, _ label: String, _ now: Date) {
        s.stepLabel = label
        s.stepStartedAt = now
        s.stepKey = nil   // a new step; preToolUse sets the key for the tool that is starting
    }

    static func snippet(_ prompt: String) -> String {
        let one = prompt.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return StepLabel.clip(one, 60)
    }

    /// Estimate text for a session's current step (nil when no history).
    public func estimate(for s: Session, now: Date = Date()) -> String? {
        guard s.state == .working else { return nil }
        return history.estimateText(key: s.stepKey, elapsed: now.timeIntervalSince(s.stepStartedAt))
    }
}

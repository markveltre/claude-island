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
    var pendingTools: [String: (key: String, start: Date)] = [:]

    public init(id: String, now: Date) {
        self.id = id
        stateSince = now
        stepStartedAt = now
        lastEventAt = now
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

    public init(pid: Int32, sessionId: String, cwd: String? = nil, entrypoint: String? = nil,
                name: String? = nil, status: String? = nil, updatedAt: Date? = nil, hostSessionId: String? = nil) {
        self.pid = pid; self.sessionId = sessionId; self.cwd = cwd; self.entrypoint = entrypoint
        self.name = name; self.status = status; self.updatedAt = updatedAt; self.hostSessionId = hostSessionId
    }

    public static func parse(_ data: Data) -> RegistryEntry? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject,
              let pid = (o["pid"] as? NSNumber)?.int32Value,
              let sid = o["sessionId"] as? String else { return nil }
        let upd = (o["updatedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return RegistryEntry(pid: pid, sessionId: sid, cwd: o["cwd"] as? String,
                             entrypoint: o["entrypoint"] as? String, name: o["name"] as? String,
                             status: o["status"] as? String, updatedAt: upd,
                             hostSessionId: o["hostSessionId"] as? String)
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
        s.lastEventAt = max(s.lastEventAt, now)
        if let c = e.cwd, !c.isEmpty { s.cwd = c }
        if let t = e.transcriptPath { s.transcriptPath = t }
        if let p = e.pid { s.pid = p }

        // A task-list update that arrives after Stop belongs to the finished turn: update the list
        // silently, no state change (it must not look like the session started working again).
        if e.kind == .preToolUse || e.kind == .postToolUse || e.kind == .postToolUseFailure, s.state == .done,
           let tool = e.toolName, ProgressTracker.isListTool(tool) {
            let applyHere = e.kind == .preToolUse ? e.origin != .hook : e.origin == .hook
            if applyHere, let input = e.toolInput {
                s.progress.apply(tool: tool, input: input, createdTaskId: e.createdTaskId, now: now)
            }
            sessions[s.id] = s
            return []
        }

        switch e.kind {
        case .sessionStart:
            if isNew || e.source == "startup" || e.source == "clear" { set(&s, .idle, now) }
            step(&s, "Ready", now)
        case .userPromptSubmit:
            if s.firstPrompt == nil, let p = e.prompt { s.firstPrompt = Self.snippet(p) }
            s.lastMessage = nil
            s.lastToolFailed = false         // a new turn starts without the old error
            s.progress.newTurn()             // progress = only what this turn creates / updates
            s.attentionReason = nil
            set(&s, .working, now)
            step(&s, "Thinking\u{2026}", now)
        case .preToolUse:
            let tool = e.toolName ?? "tool"
            step(&s, StepLabel.label(tool: tool, input: e.toolInput), now)
            if tool == "AskUserQuestion" || tool == "ExitPlanMode" {
                s.attentionReason = tool == "AskUserQuestion" ? "Has a question for you" : "Plan ready for your review"
                set(&s, .needsYou, now)
                s.question = tool == "AskUserQuestion" ? LastMessage.question(from: e.toolInput) : nil
            } else {
                s.attentionReason = nil
                set(&s, .working, now)
                if !ProgressTracker.isListTool(tool) {
                    let key = StepLabel.estimateKey(tool: tool, input: e.toolInput)
                    s.stepKey = key
                    s.pendingTools[e.toolUseId ?? "?"] = (key, now)
                }
            }
            // Transcript fallback has no PostToolUse with a task id, so apply list tools here.
            if e.origin != .hook, ProgressTracker.isListTool(tool), let input = e.toolInput {
                s.progress.apply(tool: tool, input: input, now: now)
            }
        case .postToolUse, .postToolUseFailure:
            let tool = e.toolName ?? "tool"
            s.lastToolFailed = e.toolError || e.kind == .postToolUseFailure
            if let pending = s.pendingTools.removeValue(forKey: e.toolUseId ?? "?") {
                let secs = e.durationMs.map { $0 / 1000 } ?? now.timeIntervalSince(pending.start)
                history.record(key: pending.key, seconds: secs)
                historyDirty = true
            }
            if e.origin == .hook, ProgressTracker.isListTool(tool), let input = e.toolInput {
                s.progress.apply(tool: tool, input: input, createdTaskId: e.createdTaskId, now: now)
            }
            s.attentionReason = nil
            set(&s, .working, now)
            step(&s, e.stepLabel ?? "Thinking\u{2026}", now)
        case .permissionRequest:
            s.attentionReason = "Wants permission" + (e.toolName.map { ": \($0)" } ?? "")
            set(&s, .needsYou, now)
        case .notification:
            if Self.notificationNeedsYou(type: e.notificationType, message: e.message) {
                s.attentionReason = e.message ?? "Needs your attention"
                set(&s, .needsYou, now)
            }
        case .stop where e.closingQuestion != nil:
            // The reply ends by asking the user something: waiting on them, not finished.
            s.helpers = e.backgroundTasks.count
            s.pendingTools.removeAll()
            s.lastToolFailed = false
            if let m = e.lastAssistantMessage { s.lastMessage = m }
            s.progress.endTurn()
            s.attentionReason = "Asked you a question"
            set(&s, .needsYou, now)
            s.question = e.closingQuestion
            step(&s, "Waiting for your answer", now)
        case .stop where !e.backgroundTasks.isEmpty:
            // The reply ended but helpers it started are still running: not finished yet.
            s.pendingTools.removeAll()
            s.attentionReason = nil
            if let m = e.lastAssistantMessage { s.lastMessage = m }
            s.helpers = e.backgroundTasks.count
            set(&s, .working, now)
            step(&s, BackgroundTasks.summary(e.backgroundTasks) ?? "Waiting on helpers", now)
        case .stop:
            s.helpers = 0
            s.pendingTools.removeAll()
            s.lastToolFailed = false
            s.attentionReason = nil
            if let m = e.lastAssistantMessage { s.lastMessage = m }
            if s.state != .done { s.lastStep = s.stepLabel }
            s.progress.endTurn()
            set(&s, .done, now)
            step(&s, "Finished", now)
        case .subagentStop, .sessionEnd, .other:
            break
        }
        sessions[s.id] = s
        return before == s.state ? [] : [StateChange(sessionId: s.id, from: before, to: s.state)]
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
            s.pid = r.pid
            if let c = r.cwd, s.cwd == nil { s.cwd = c }
            if let n = r.name, !n.isEmpty { s.title = n }
            if let h = r.hostSessionId { s.hostSessionId = h }
            s.entrypoint = r.entrypoint == "claude-desktop" ? .desktop : (r.entrypoint == nil ? s.entrypoint : .cli)
            if !s.hasHookEvents, let st = r.status {
                let lower = st.lowercased()
                if lower == "busy" {
                    if s.state != .needsYou && s.state != .working { set(&s, .working, now); step(&s, "Working", now) }
                } else if lower.contains("wait") || lower.contains("input") || lower.contains("perm") {
                    s.attentionReason = s.attentionReason ?? "Needs your attention"
                    set(&s, .needsYou, now)
                } else if lower == "idle", s.state == .working || existing == nil {
                    set(&s, existing == nil ? .idle : .done, now)
                    step(&s, existing == nil ? "Ready" : "Finished", now)
                }
                if let u = r.updatedAt { s.lastEventAt = max(s.lastEventAt, u) }
            }
            sessions[s.id] = s
            if before != s.state { out.append(StateChange(sessionId: s.id, from: before, to: s.state)) }
        }
        return out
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
        for (id, var s) in sessions {
            let silent = now.timeIntervalSince(s.lastEventAt)
            var to: SessionState?
            if s.state == .done && now.timeIntervalSince(s.stateSince) > config.doneToIdle { to = .idle }
            if s.state == .working && s.pendingTools.isEmpty && s.helpers == 0 && silent > config.stuckWorkingToIdle { to = .idle }
            if let to {
                let from = s.state
                set(&s, to, now)
                step(&s, "Idle", now)
                sessions[id] = s
                out.append(StateChange(sessionId: id, from: from, to: to))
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

    private func set(_ s: inout Session, _ st: SessionState, _ now: Date) {
        if s.state != st { s.state = st; s.stateSince = now }
        if st != .needsYou { s.question = nil }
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

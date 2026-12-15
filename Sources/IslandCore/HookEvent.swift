import Foundation

public typealias JSONObject = [String: Any]

/// Where an event came from. Hook events are authoritative; transcript/registry events are
/// fallbacks for sessions that never reached us through a hook (see SessionStore.accepts).
public enum EventOrigin: String, Sendable {
    case hook, transcript, registry
}

public enum EventKind: String, Sendable {
    case sessionStart = "SessionStart"
    case userPromptSubmit = "UserPromptSubmit"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    /// Claude Code 2.1.x: fires instead of PostToolUse when a tool fails (payload has `error`).
    case postToolUseFailure = "PostToolUseFailure"
    case notification = "Notification"
    case permissionRequest = "PermissionRequest"
    case stop = "Stop"
    case subagentStop = "SubagentStop"
    case sessionEnd = "SessionEnd"
    case other
}

/// One normalized Claude Code event. Only the fields Claude Island uses are kept: large things such
/// as `tool_response` bodies are dropped at parse time (only a TaskCreate id survives).
public struct HookEvent: @unchecked Sendable {
    public var kind: EventKind
    public var rawName: String
    public var sessionId: String
    public var cwd: String?
    public var transcriptPath: String?
    public var toolName: String?
    public var toolInput: JSONObject?
    public var toolUseId: String?
    /// For TaskCreate: the id the tool assigned (from tool_response.task.id).
    public var createdTaskId: String?
    public var durationMs: Double?
    public var prompt: String?
    public var message: String?
    public var notificationType: String?
    public var source: String?
    public var pid: Int32?
    /// Stop: Claude Code's `last_assistant_message` (capped; never logged).
    public var lastAssistantMessage: String? = nil
    /// The tool result was an error (PostToolUseFailure, or tool_response / transcript tool_result is_error).
    public var toolError = false
    /// `island_step`: the step text for the row, sent by Task Autopilot with its PostToolUse events (Claude Code
    /// never sends it). Display only: one line, capped at `maxStepLabel`.
    public var stepLabel: String? = nil
    /// Stop: background helpers / commands the session started and has not heard back from (read from
    /// the transcript tail by the spool reader). Non-empty = the turn ended but the work has not.
    public var backgroundTasks: [BackgroundTasks.Task] = []
    /// Stop: the question the reply ends on (from the full reply, before capping), if any.
    public var closingQuestion: String? = nil
    /// `agent_id`: set by Claude Code only on events fired inside a helper (subagent). Such events
    /// belong to the helper, not to the chat's own turn (SessionStore keeps them off the parent row).
    public var agentId: String? = nil
    /// PostToolUseFailure `is_interrupt`: the user stopped the turn while this tool ran.
    public var isInterrupt = false
    public var receivedAt: Date
    public var origin: EventOrigin

    public init(kind: EventKind, rawName: String? = nil, sessionId: String, cwd: String? = nil,
                transcriptPath: String? = nil, toolName: String? = nil, toolInput: JSONObject? = nil,
                toolUseId: String? = nil, createdTaskId: String? = nil, durationMs: Double? = nil,
                prompt: String? = nil, message: String? = nil, notificationType: String? = nil,
                source: String? = nil, pid: Int32? = nil,
                receivedAt: Date = Date(), origin: EventOrigin = .hook) {
        self.kind = kind
        self.rawName = rawName ?? kind.rawValue
        self.sessionId = sessionId
        self.cwd = cwd
        self.transcriptPath = transcriptPath
        self.toolName = toolName
        self.toolInput = toolInput
        self.toolUseId = toolUseId
        self.createdTaskId = createdTaskId
        self.durationMs = durationMs
        self.prompt = prompt
        self.message = message
        self.notificationType = notificationType
        self.source = source
        self.pid = pid
        self.receivedAt = receivedAt
        self.origin = origin
    }

    /// Parses one spool file written by `hooks/island-hook`: the raw hook stdin, named
    /// `ev-<claude pid>-<hook pid>.json`. If the JSON does not parse (the hook cuts payloads
    /// at 8 MB), the top-level string fields are salvaged from the start of the file.
    public static func parseSpooled(_ data: Data, fileName: String, receivedAt: Date = Date()) -> HookEvent? {
        let parts = fileName.split(separator: "-")
        let pid = parts.count >= 2 ? Int32(parts[1]) : nil
        let validPid = (pid ?? 0) > 1 ? pid : nil
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject {
            return parsePayload(obj, pid: validPid, receivedAt: receivedAt)
        }
        return parsePayload(salvage(data), pid: validPid, receivedAt: receivedAt)
    }

    static let salvageKeys = ["session_id", "hook_event_name", "tool_name", "cwd", "transcript_path",
                              "tool_use_id", "notification_type", "message", "source", "agent_id"]
    private static let salvageRegex = try! NSRegularExpression(
        pattern: #""("# + salvageKeys.joined(separator: "|") + #")"\s*:\s*"((?:[^"\\]|\\.)*)""#)

    /// First occurrence of each known top-level string field in the first 64 KB (these keys come
    /// before tool_input/tool_response in Claude Code payloads). Best effort, never throws.
    static func salvage(_ data: Data) -> JSONObject {
        let head = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        var out: JSONObject = [:]
        let ns = head as NSString
        for m in salvageRegex.matches(in: head, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1))
            guard out[key] == nil else { continue }
            let raw = "\"" + ns.substring(with: m.range(at: 2)) + "\""
            if let v = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String {
                out[key] = v
            }
        }
        return out
    }

    /// A failure flag / message: true, a non-empty string, a non-empty object / array; not null /
    /// false / 0 / "" / {} / [].
    static func isFailure(_ v: Any?) -> Bool {
        switch v {
        case nil, is NSNull: false
        case let s as String: !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let n as NSNumber: n.boolValue
        case let d as [String: Any]: !d.isEmpty
        case let a as [Any]: !a.isEmpty
        default: true
        }
    }

    /// A UserPromptSubmit that is no user prompt but a helper's / background task's report waking
    /// the chat up (the prompt is the `<task-notification>` block). Claude Code's payload has no
    /// field for this (its optional `source` is only "poll_event"), so the prompt text decides.
    public var isWakeUp: Bool {
        guard kind == .userPromptSubmit, let p = prompt else { return false }
        return p.drop { $0.isWhitespace }.hasPrefix("<task-notification>")
    }

    /// Longest `island_step` kept (the row shows one line); Task Autopilot caps it at the same length.
    public static let maxStepLabel = 200

    /// Parses the JSON object Claude Code writes to a hook's stdin.
    public static func parsePayload(_ p: JSONObject, pid: Int32?, receivedAt: Date = Date(),
                                    origin: EventOrigin = .hook) -> HookEvent? {
        guard let sid = p["session_id"] as? String, !sid.isEmpty,
              let name = p["hook_event_name"] as? String else { return nil }
        let kind = EventKind(rawValue: name) ?? .other
        var e = HookEvent(kind: kind, rawName: name, sessionId: sid, receivedAt: receivedAt, origin: origin)
        e.pid = pid
        e.cwd = p["cwd"] as? String
        e.transcriptPath = p["transcript_path"] as? String
        e.toolName = p["tool_name"] as? String
        e.toolInput = p["tool_input"] as? JSONObject
        e.toolUseId = p["tool_use_id"] as? String
        e.durationMs = (p["duration_ms"] as? NSNumber)?.doubleValue
        e.prompt = p["prompt"] as? String
        e.message = p["message"] as? String
        e.notificationType = p["notification_type"] as? String
        e.source = p["source"] as? String
        if let a = p["agent_id"] as? String, !a.isEmpty { e.agentId = a }
        e.isInterrupt = kind == .postToolUseFailure && isFailure(p["is_interrupt"])
        if let full = p["last_assistant_message"] as? String {
            e.lastAssistantMessage = String(full.prefix(LastMessage.keepChars))
            e.closingQuestion = ClosingQuestion.find(String(full.suffix(2000)))
        }
        if let step = p["island_step"] as? String {
            let line = step.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !line.isEmpty { e.stepLabel = StepLabel.clip(line, maxStepLabel) }
        }
        if kind == .postToolUseFailure { e.toolError = true }
        if let resp = p["tool_response"] as? JSONObject,
           isFailure(resp["is_error"]) || isFailure(resp["error"]) {
            e.toolError = true
        }
        if let resp = p["tool_response"] as? JSONObject,
           let task = resp["task"] as? JSONObject {
            if let id = task["id"] as? String { e.createdTaskId = id }
            else if let n = task["id"] as? NSNumber { e.createdTaskId = n.stringValue }
        }
        return e
    }
}

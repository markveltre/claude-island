import Foundation

/// Background work a session started and has not heard back from yet: helper agents (the Agent /
/// Task tool, which now always runs them in the background) and shell commands run in the
/// background. Claude Code's Stop hook fires when the main turn ends even while these still run,
/// so a session is not really finished until each one has reported back. Read from the tail of the
/// session transcript, where each launch is a tool result naming the task id and each report is a
/// `<task-notification>` turn with that id and a final status.
public enum BackgroundTasks {
    public struct Task: Equatable, Sendable {
        public var id: String
        public var label: String
    }

    /// Launches older than this are ignored, so a task that never reported back (a crash, a lost
    /// notification) cannot keep a session "working" forever.
    public static let maxAge: TimeInterval = 6 * 3600

    /// Pending tasks, oldest first, from transcript lines (JSONL). Lines may start mid-file: a report
    /// whose launch is not in the text is ignored, and so is a launch older than `maxAge`.
    public static func pending(transcript: Data, now: Date = Date()) -> [Task] {
        var labels: [String: String] = [:]          // tool_use id -> plain label
        var open: [(id: String, label: String)] = []
        var closed = Set<String>()
        var oldLabels: [String: String] = [:]       // task id -> label of its first launch
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        for line in transcript.split(separator: UInt8(ascii: "\n")) {
            guard line.count < 4_000_000,
                  let d = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            // A report is queued the moment a task ends ("queue-operation"), then delivered either as its
            // own turn (a user entry with origin task-notification) or mid-reply (a queued_command attachment).
            let queued = (d["type"] as? String == "queue-operation" ? d["content"] as? String : nil)
                ?? ((d["attachment"] as? [String: Any]).flatMap { $0["type"] as? String == "queued_command" ? $0["prompt"] as? String : nil })
            if let queued, queued.contains("<task-notification>") {
                if let id = finished(queued) { closed.insert(id) }
                continue
            }
            guard
                  // Only real conversation entries: the transcript also stores copies of whole API
                  // requests ("api-request-blob"), which repeat old launches without their reports.
                  let type = d["type"] as? String, type == "user" || type == "assistant",
                  d["isSidechain"] as? Bool != true,
                  let msg = d["message"] as? [String: Any] else { continue }
            let at = (d["timestamp"] as? String).flatMap { iso.date(from: $0) }
            let content = msg["content"]

            if let origin = d["origin"] as? [String: Any], origin["kind"] as? String == "task-notification" {
                if let id = finished(Self.text(content)) { closed.insert(id) }
                continue
            }
            guard let blocks = content as? [[String: Any]] else { continue }
            for b in blocks {
                switch b["type"] as? String {
                case "tool_use":
                    guard let id = b["id"] as? String else { continue }
                    let input = b["input"] as? [String: Any] ?? [:]
                    let desc = (input["description"] as? String)?.split(separator: "\n").first
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    labels[id] = (desc?.isEmpty == false ? desc : nil) ?? ((b["name"] as? String) == "Bash" ? "A command" : "A helper")
                case "tool_result":
                    let body = Self.text(b["content"])
                    // TaskStop / KillShell: the task was stopped and may never send its own report.
                    if let id = stoppedId(body) { closed.insert(id); continue }
                    if let at, now.timeIntervalSince(at) > maxAge { continue }
                    if let taskId = launchedId(body) {
                        let label = (b["tool_use_id"] as? String).flatMap { labels[$0] } ?? "A helper"
                        open.removeAll { $0.id == taskId }
                        open.append((taskId, label))
                        oldLabels[taskId] = oldLabels[taskId] ?? label
                    } else if let taskId = resumedId(body) {
                        // SendMessage woke a helper up again (or queued work for it): it is running
                        // again even if it had reported back before, and it will report again.
                        let label = open.first { $0.id == taskId }?.label ?? oldLabels[taskId]
                            ?? (b["tool_use_id"] as? String).flatMap { labels[$0] } ?? "A helper"
                        closed.remove(taskId)
                        open.removeAll { $0.id == taskId }
                        open.append((taskId, label))
                    }
                default: continue
                }
            }
        }
        return open.filter { !closed.contains($0.id) }.map { Task(id: $0.id, label: $0.label) }
    }

    /// "Waiting on 2 helpers · Review the change" (the newest one named).
    public static func summary(_ tasks: [Task]) -> String? {
        guard let last = tasks.last else { return nil }
        let n = tasks.count
        return "Waiting on \(n) helper\(n == 1 ? "" : "s") \u{00B7} \(last.label)"
    }

    /// The task id of a `<task-notification>` that reports a task as over, or nil.
    static func finished(_ text: String) -> String? {
        guard let id = tag("task-id", in: text), let status = tag("status", in: text),
              ["completed", "failed", "killed", "stopped", "cancelled"].contains(status) else { return nil }
        return id
    }

    /// The task id in a tool result that started background work, or nil.
    static func launchedId(_ text: String) -> String? {
        if text.contains("Async agent launched"), let id = after("agentId: ", in: text) { return id }
        if let id = after("running in background with ID: ", in: text) { return id }
        if let id = after("moved to the background (ID: ", in: text) { return id }
        return nil
    }

    /// The helper id in a SendMessage result that (re)started it: `"resumedAgentId":"<id>"` (it had
    /// finished and was resumed) or "Message queued for delivery to <id>" (it gets more work), or nil.
    static func resumedId(_ text: String) -> String? {
        if let r = text.range(of: "\"resumedAgentId\"") {
            let rest = text[r.upperBound...].drop { $0 == " " || $0 == ":" || $0 == "\"" }
            let id = rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            if !id.isEmpty { return String(id) }
        }
        return after("Message queued for delivery to ", in: text)
    }

    /// The task id in a TaskStop / KillShell result ("Successfully stopped task: <id> (...)"), or nil.
    static func stoppedId(_ text: String) -> String? {
        after("Successfully stopped task: ", in: text)
    }

    private static func after(_ marker: String, in text: String) -> String? {
        guard let r = text.range(of: marker) else { return nil }
        let id = text[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return id.isEmpty ? nil : String(id)
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let a = text.range(of: "<\(name)>"), let b = text.range(of: "</\(name)>", range: a.upperBound..<text.endIndex)
        else { return nil }
        return text[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func text(_ content: Any?) -> String {
        if let s = content as? String { return s }
        guard let blocks = content as? [[String: Any]] else { return "" }
        return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    /// The last `maxBytes` of a transcript file, starting at a line boundary.
    public static func tail(path: String, maxBytes: Int = 2_000_000) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? h.seek(toOffset: start)
        guard var data = try? h.readToEnd() else { return nil }
        if start > 0, let nl = data.firstIndex(of: UInt8(ascii: "\n")) { data = data[(nl + 1)...] }
        return data
    }
}

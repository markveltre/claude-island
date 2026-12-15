import Foundation

/// Answering Claude's multiple-choice questions (AskUserQuestion) from the island.
///
/// `hooks/island-answer` runs as Claude Code's PermissionRequest hook for AskUserQuestion. It drops the
/// hook payload into `<support>/requests/q-<claude pid>-<hook pid>.json` and waits; the app shows the
/// options as buttons and, on a click, writes `q-….answer` holding the exact hook output to print.
/// The app withdraws a request (deletes the .json) when the question was answered elsewhere.
/// Everything here is pure (no files, no UI) so the formats are unit-tested.
public struct AnswerRequest: Identifiable, Sendable {
    public struct Option: Equatable, Sendable {
        public var label: String
        public var detail: String?
    }
    public struct Question: Equatable, Sendable {
        public var text: String
        public var header: String?
        public var options: [Option]
        public var multiSelect: Bool
    }

    /// File base name, `q-<claude pid>-<hook pid>`.
    public let id: String
    public let sessionId: String
    public let questions: [Question]
    /// When the request file appeared (its mtime).
    public let createdAt: Date
    /// The waiting hook process (from the file name); gone = the request is stale.
    public let hookPid: Int32?
    /// The tool input exactly as Claude sent it (key order kept): the answer must repeat it unchanged.
    let toolInput: OJSON

    public static let filePrefix = "q-"
    /// Most options per question / questions per call Claude Code allows (AskUserQuestion schema).
    public static let maxOptions = 4
    public static let maxQuestions = 4

    /// Parses a request file. nil = not a usable AskUserQuestion request (wrong tool, cut off at the
    /// hook's 1 MiB cap, a question with no choices): the app withdraws those and Claude asks in the chat.
    public static func parse(_ text: String, id: String, createdAt: Date) -> AnswerRequest? {
        guard let root = try? OJSON.parse(text), root.members != nil,
              root["tool_name"]?.stringValue == "AskUserQuestion",
              let sid = root["session_id"]?.stringValue, !sid.isEmpty,
              let input = root["tool_input"], input.members != nil,
              let qs = input["questions"]?.items, !qs.isEmpty, qs.count <= maxQuestions else { return nil }
        var questions: [Question] = []
        var seen = Set<String>()
        for q in qs {
            guard let t = q["question"]?.stringValue, !t.isEmpty, seen.insert(t).inserted else { return nil }
            // Newer kinds ("text", "number") have no buttons to offer: leave the whole call to the chat.
            if let kind = q["kind"]?.stringValue, kind != "choice" { return nil }
            let opts = (q["options"]?.items ?? []).compactMap { o -> Option? in
                guard let l = o["label"]?.stringValue, !l.isEmpty else { return nil }
                let d = o["description"]?.stringValue
                return Option(label: l, detail: d?.isEmpty == false ? d : nil)
            }
            guard opts.count >= 2, opts.count <= maxOptions, Set(opts.map(\.label)).count == opts.count else { return nil }
            questions.append(Question(text: t, header: q["header"]?.stringValue, options: opts,
                                      multiSelect: q["multiSelect"]?.boolValue == true))
        }
        let parts = id.split(separator: "-")
        let pid = parts.count == 3 ? Int32(parts[2]) : nil
        return AnswerRequest(id: id, sessionId: sid, questions: questions, createdAt: createdAt,
                             hookPid: (pid ?? 0) > 1 ? pid : nil, toolInput: input)
    }

    /// A valid request file name (`q-<digits>-<digits>.json`); anything else in the folder is ignored.
    public static func isRequestFile(_ name: String) -> Bool {
        guard name.hasPrefix(filePrefix), name.hasSuffix(".json") else { return false }
        let core = name.dropFirst(filePrefix.count).dropLast(5).split(separator: "-", omittingEmptySubsequences: false)
        return core.count == 2 && core.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    /// The hook's stdout for these answers (question text -> chosen labels), or nil if the answers
    /// don't fit the questions (every question answered, labels from its options, one label unless
    /// multiSelect). Shape (verified against Claude Code 2.1.322, see DECISIONS.md):
    /// `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow",
    ///   "updatedInput":{<the original tool_input, unchanged>,"answers":{"<question>":"<label>"}}}}}`
    /// Multi-select answers are a list of labels (Claude Code joins them with ", ").
    public func hookOutput(_ answers: [String: [String]]) -> String? {
        var out: [OJSON.Member] = []
        for q in questions {
            guard let picked = answers[q.text], !picked.isEmpty, Set(picked).count == picked.count,
                  picked.allSatisfy({ l in q.options.contains { $0.label == l } }) else { return nil }
            if q.multiSelect {
                // In the order the options are listed, whatever order they were clicked in.
                let ordered = q.options.map(\.label).filter(picked.contains)
                out.append(.init(q.text, .array(ordered.map { .string($0) })))
            } else {
                guard picked.count == 1 else { return nil }
                out.append(.init(q.text, .string(picked[0])))
            }
        }
        guard answers.count == questions.count else { return nil }
        var updated = toolInput
        updated.set("answers", .object(out))
        let root: OJSON = .object([.init("hookSpecificOutput", .object([
            .init("hookEventName", .string("PermissionRequest")),
            .init("decision", .object([.init("behavior", .string("allow")), .init("updatedInput", updated)])),
        ]))])
        // One line: strings escape their own newlines, so every raw newline is layout.
        return root.dumps(indent: 0).replacingOccurrences(of: "\n", with: "") + "\n"
    }

    /// Does this event mean the question is no longer waiting on the island? (Answered in the chat,
    /// Claude moved on, the turn or session ended.) Only events from after the request count: the
    /// AskUserQuestion PreToolUse / PermissionRequest that announced it arrive at the same moment.
    public static func withdraws(_ e: HookEvent, request: AnswerRequest) -> Bool {
        e.sessionId == request.sessionId && e.receivedAt >= request.createdAt && settles(e)
    }

    /// The event kinds that settle a session's waiting question (see `withdraws`).
    public static func settles(_ e: HookEvent) -> Bool {
        switch e.kind {
        case .postToolUse, .postToolUseFailure:
            // Other tools may finish alongside the question (Claude runs read-only tools in parallel).
            return e.toolName == "AskUserQuestion"
        case .userPromptSubmit, .stop, .sessionEnd:
            return true
        default:
            return false
        }
    }
}

/// What the owner has picked so far for one request (several questions are answered one at a time).
public struct AnswerDraft: Equatable, Sendable {
    public private(set) var picks: [String: [String]] = [:]
    /// Index of the question on screen.
    public private(set) var current = 0

    public init() {}

    public enum Outcome: Equatable, Sendable {
        /// Nothing to send yet (a toggle on a multi-select question, or moved to the next question).
        case pending
        /// Every question has an answer: send these.
        case complete([String: [String]])
    }

    /// Picks option `index` of the question on screen. Single choice: records it and moves on (or
    /// completes). Multi-select: toggles it; `submit()` moves on.
    public mutating func pick(_ index: Int, in r: AnswerRequest) -> Outcome {
        guard current < r.questions.count else { return .pending }
        let q = r.questions[current]
        guard index >= 0, index < q.options.count else { return .pending }
        let label = q.options[index].label
        if q.multiSelect {
            var cur = picks[q.text] ?? []
            if let i = cur.firstIndex(of: label) { cur.remove(at: i) } else { cur.append(label) }
            picks[q.text] = cur
            return .pending
        }
        picks[q.text] = [label]
        return advance(r)
    }

    /// "Send" on a multi-select question (needs at least one choice).
    public mutating func submit(in r: AnswerRequest) -> Outcome {
        guard current < r.questions.count, !(picks[r.questions[current].text] ?? []).isEmpty else { return .pending }
        return advance(r)
    }

    public func isPicked(_ label: String, in r: AnswerRequest) -> Bool {
        guard current < r.questions.count else { return false }
        return picks[r.questions[current].text]?.contains(label) == true
    }

    private mutating func advance(_ r: AnswerRequest) -> Outcome {
        current += 1
        return current >= r.questions.count ? .complete(picks) : .pending
    }
}

/// Heights of the answer panel under a needs-you row, shared by the view and the island's shape.
public enum AnswerLayout {
    public static let questionHeight: Double = 34   // header + question, up to 2 lines
    public static let buttonHeight: Double = 28
    public static let spacing: Double = 6
    public static let sendHeight: Double = 30
    public static let sentHeight: Double = 30
    /// Two buttons per row.
    public static func height(options: Int, multiSelect: Bool) -> Double {
        let rows = Double((max(options, 1) + 1) / 2)
        return questionHeight + rows * buttonHeight + (rows - 1) * spacing + (multiSelect ? sendHeight + spacing : 0) + 10
    }
    /// The tallest a panel gets (4 options, multi-select).
    public static let maxHeight = height(options: AnswerRequest.maxOptions, multiSelect: true)
}

/// When the plain 1-4 keys pick answers: only while the list is open because the owner clicked the
/// island (not hover, not the quick key, not a scripted open) and the app in front is still the one
/// that was in front at that click. Switching apps (⌘-Tab, a click elsewhere) hands the digits back.
public enum AnswerKeys {
    public static func active(expanded: Bool, pinned: Bool, clickedOpen: Bool,
                              frontAtClick: Int32?, frontNow: Int32?) -> Bool {
        expanded && pinned && clickedOpen && frontAtClick != nil && frontAtClick == frontNow
    }
}

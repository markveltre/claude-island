import Foundation

/// "What did Claude last say?" — from a session transcript's tail, for the hover preview and the
/// finished summary. Plain text only (markdown stripped); never logged.
public enum LastMessage {
    public static let tailBytes = 256 * 1024
    /// If the last 256 KB hold no complete assistant line (one huge reply), read further back, up to this.
    public static let maxTailBytes = 2 * 1024 * 1024
    /// Longest message text kept in memory (a preview shows ~4 lines; a summary one sentence).
    public static let keepChars = 4000

    /// AskUserQuestion input -> the (first) question text.
    public static func question(from input: JSONObject?) -> String? {
        guard let input else { return nil }
        if let qs = input["questions"] as? [JSONObject], let q = qs.first?["question"] as? String { return q }
        return input["question"] as? String
    }

    /// The last main-thread (non-sidechain) assistant text in `data`, a chunk of JSONL from the end of
    /// a transcript. `startsMidLine`: the chunk was cut, so its first line is partial and skipped.
    /// Claude Code writes each content block of a reply as its own line, so the last line with text
    /// is the final text block; a tool-use-only last turn falls back to the previous text.
    public static func lastAssistantText(in data: Data, startsMidLine: Bool) -> (text: String, at: Date?)? {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if startsMidLine, !lines.isEmpty { lines.removeFirst() }
        for line in lines.reversed() {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? JSONObject,
                  (o["type"] as? String) == "assistant", (o["isSidechain"] as? Bool) != true,
                  let msg = o["message"] as? JSONObject else { continue }
            let texts: [String]
            if let s = msg["content"] as? String { texts = [s] }
            else {
                texts = (msg["content"] as? [JSONObject] ?? []).compactMap {
                    ($0["type"] as? String) == "text" ? $0["text"] as? String : nil
                }
            }
            let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else { continue }
            return (String(joined.prefix(keepChars)), (o["timestamp"] as? String).flatMap(TranscriptParser.parseDate))
        }
        return nil
    }

    /// Reads the last `tailBytes` of a transcript file; if that finds nothing and the file is longer,
    /// doubles the window up to `maxTailBytes`.
    public static func read(path: String) -> (text: String, at: Date?)? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd() else { return nil }
        var window = UInt64(tailBytes)
        while true {
            let start = size > window ? size - window : 0
            try? fh.seek(toOffset: start)
            guard let data = try? fh.readToEnd() else { return nil }
            if let r = lastAssistantText(in: data, startsMidLine: start > 0) { return r }
            if start == 0 || window >= UInt64(maxTailBytes) { return nil }
            window = min(window * 2, UInt64(maxTailBytes))
        }
    }

    /// Markdown -> plain text, good enough for a one-glance preview: drops code fences, heading /
    /// list / quote markers, emphasis and inline-code marks, and turns [text](url) into text.
    public static func stripMarkdown(_ s: String) -> String {
        var out: [String] = []
        for raw in s.components(separatedBy: "\n") {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("```") || l.hasPrefix("~~~") { continue }
            if l.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" || $0 == "|" || $0 == ":" || $0 == " " }) && !l.isEmpty { continue }
            while let f = l.first, f == "#" || f == ">" { l.removeFirst(); l = l.trimmingCharacters(in: .whitespaces) }
            for p in ["- ", "* ", "+ "] where l.hasPrefix(p) { l = String(l.dropFirst(2)) }
            if let r = l.range(of: #"^\d+[.)] "#, options: .regularExpression) { l.removeSubrange(r) }
            l = l.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            l = l.replacingOccurrences(of: #"(\*\*|__|\*|`)"#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: "|", with: " ").trimmingCharacters(in: .whitespaces)
            if !l.isEmpty { out.append(l) }
        }
        return out.joined(separator: "\n")
    }

    /// First sentence (or line) of plain text, at most `max` characters with an ellipsis.
    public static func firstSentence(_ plain: String, max: Int = 70) -> String {
        let line = plain.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        var sentence = line
        // End at ". ", "! " or "? " (not inside e.g. "v1.2" or "e.g.x").
        if let r = line.range(of: #"[.!?](\s|$)"#, options: .regularExpression) {
            sentence = String(line[..<line.index(after: r.lowerBound)])
        }
        return clip(sentence.trimmingCharacters(in: .whitespaces), max)
    }

    /// Up to `lines` lines of about `width` characters each (soft-wrapped estimate), with an ellipsis.
    public static func preview(_ plain: String, lines: Int = 4, width: Int = 58) -> String {
        let flat = plain.replacingOccurrences(of: "\n", with: " ")
        return clip(flat, lines * width)
    }

    /// The finished summary for the bulge and the list row.
    public static func summary(lastMessage: String?, stepLabel: String?) -> String {
        if let m = lastMessage {
            let s = firstSentence(stripMarkdown(m))
            if !s.isEmpty { return s }
        }
        let step = (stepLabel ?? "").trimmingCharacters(in: .whitespaces)
        let generic = step.isEmpty || step.hasSuffix("\u{2026}") || ["Finished", "Ready", "Starting"].contains(step)
        return generic ? "Finished" : "Finished \u{00B7} \(step)"
    }

    static func clip(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}

/// The question a reply ends on ("Should I publish it to GitHub as v1.0.2?"), or nil. A turn that ends
/// on a question is waiting for the user, not finished. Only the reply's last line counts, so a
/// question asked mid-reply and then answered does not; code blocks never count.
public enum ClosingQuestion {
    public static func find(_ reply: String) -> String? {
        let lines = reply.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard var last = lines.last(where: { !$0.isEmpty }), !last.hasPrefix("```"),
              lines.filter({ $0.hasPrefix("```") }).count % 2 == 0 else { return nil }
        // Markdown dressing: quote / list markers, emphasis, inline code.
        while let f = last.first, ">-*+#".contains(f) { last.removeFirst(); last = last.trimmingCharacters(in: .whitespaces) }
        last = last.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " _*"))
        guard last.hasSuffix("?"), last.count >= 6 else { return nil }
        return StepLabel.clip(last, 200)
    }
}


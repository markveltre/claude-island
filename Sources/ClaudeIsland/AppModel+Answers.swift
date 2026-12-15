import Foundation
import IslandCore

/// Answering Claude's multiple-choice questions from the island (see IslandCore/Answers.swift and
/// hooks/island-answer). Main thread only.
extension AppModel {
    func startAnswers() {
        let w = AnswerWatcher { [weak self] rs in
            MainActor.assumeIsolated { self?.applyAnswerRequests(rs) }
        }
        w.start()
        answerWatcher = w
    }

    func applyAnswerRequests(_ rs: [AnswerRequest]) {
        let before = answerRequests.map(\.id)
        // A question read after the event that already settled it (the spool and the requests folder
        // are read separately) is withdrawn at once.
        var rs = rs
        rs.removeAll { r in
            guard let t = answerSettled[r.sessionId], t >= r.createdAt else { return false }
            AnswerWatcher.remove(r.id)
            IslandLog.write("answer withdrawn session=\(r.sessionId) request=\(r.id) (settled before it was read)")
            return true
        }
        // A helper run's question has no row to show on: let its hook go (Claude's own prompt stays).
        rs.removeAll { r in
            guard isNestedChild(r.sessionId) else { return false }
            AnswerWatcher.remove(r.id)
            IslandLog.write("answer withdrawn session=\(r.sessionId) request=\(r.id) (helper run)")
            return true
        }
        let added = rs.filter { r in !before.contains(r.id) }
        answerRequests = rs
        answerDrafts = answerDrafts.filter { d in rs.contains { $0.id == d.key } }
        for r in added { IslandLog.write("answer request session=\(r.sessionId) request=\(r.id) questions=\(r.questions.count)") }
        if before != rs.map(\.id) { onAnswersChange?() }
    }

    /// Events that settle a waiting question (answered in the chat, Claude moved on, turn ended):
    /// withdraw the request so its hook stops waiting.
    func withdrawAnswered(by events: [HookEvent]) {
        for e in events where AnswerRequest.settles(e) {
            answerSettled[e.sessionId] = max(answerSettled[e.sessionId] ?? .distantPast, e.receivedAt)
        }
        guard !answerRequests.isEmpty else { return }
        var gone: [String] = []
        for r in answerRequests where events.contains(where: { AnswerRequest.withdraws($0, request: r) }) {
            AnswerWatcher.remove(r.id)
            gone.append(r.id)
            IslandLog.write("answer withdrawn session=\(r.sessionId) request=\(r.id) (settled outside the island)")
        }
        guard !gone.isEmpty else { return }
        answerRequests.removeAll { gone.contains($0.id) }
        answerDrafts = answerDrafts.filter { !gone.contains($0.key) }
        onAnswersChange?()
    }

    /// The question waiting on this row (its oldest), if the island can answer it.
    func answerRequest(for s: Session) -> AnswerRequest? {
        guard s.state == .needsYou, answersSent[s.id] == nil else { return nil }
        return answerRequests.first { $0.sessionId == s.id }
    }

    func answerSent(for s: Session) -> Bool { s.state == .needsYou && answersSent[s.id] != nil }

    /// Extra height the answer panels add to the list (shape + scroll content).
    var answerPanelsHeight: Double {
        sessions.reduce(0) { sum, s in
            if let r = answerRequest(for: s), let q = r.questions[safe: answerDrafts[r.id]?.current ?? 0] {
                return sum + AnswerLayout.height(options: q.options.count, multiSelect: q.multiSelect)
            }
            return sum + (answerSent(for: s) ? AnswerLayout.sentHeight : 0)
        }
    }

    /// The request the 1-4 keys answer: the first row (top of the list) with a question.
    var keyboardAnswerTarget: AnswerRequest? {
        sessions.lazy.compactMap { self.answerRequest(for: $0) }.first
    }

    func pickAnswer(_ requestId: String, _ index: Int) {
        guard let r = answerRequests.first(where: { $0.id == requestId }) else { return }
        var d = answerDrafts[requestId] ?? AnswerDraft()
        let outcome = d.pick(index, in: r)
        answerDrafts[requestId] = d
        finish(r, outcome)
    }

    func submitAnswer(_ requestId: String) {
        guard let r = answerRequests.first(where: { $0.id == requestId }) else { return }
        var d = answerDrafts[requestId] ?? AnswerDraft()
        let outcome = d.submit(in: r)
        answerDrafts[requestId] = d
        finish(r, outcome)
    }

    /// A click on an answer button ("<request id>|<option index>" or "<request id>|send").
    func pressAnswerButton(_ key: String) {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        if parts[1] == "send" { submitAnswer(parts[0]) } else if let i = Int(parts[1]) { pickAnswer(parts[0], i) }
    }

    private func finish(_ r: AnswerRequest, _ outcome: AnswerDraft.Outcome) {
        guard case .complete(let picks) = outcome else { onAnswersChange?(); return }
        guard let out = r.hookOutput(picks), AnswerWatcher.writeAnswer(r.id, out) else {
            IslandLog.write("answer failed session=\(r.sessionId) request=\(r.id)")
            answerDrafts[r.id] = nil
            onAnswersChange?()
            return
        }
        IslandLog.write("answer sent session=\(r.sessionId) request=\(r.id)")   // never the text
        answersSent[r.sessionId] = Date()
        answerRequests.removeAll { $0.id == r.id }
        answerDrafts[r.id] = nil
        answerButtonFrames = answerButtonFrames.filter { !$0.key.hasPrefix(r.id + "|") }
        hoveredButton = nil
        onAnswersChange?()
        // The row says "Sent" until Claude's next event moves the session on (normally well under a second).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sentFor) { [weak self] in
            MainActor.assumeIsolated { self?.pruneSentAnswers() }
        }
    }

    static let sentFor: TimeInterval = 20

    func pruneSentAnswers() {
        let now = Date()
        let keep = answersSent.filter { id, at in
            now.timeIntervalSince(at) < Self.sentFor && store.session(id)?.state == .needsYou
        }
        if keep.count != answersSent.count { answersSent = keep; onAnswersChange?() }
        if answerButtonFrames.count > 40 { answerButtonFrames.removeAll() }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

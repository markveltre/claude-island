import XCTest
@testable import IslandCore

final class BackgroundTasksTests: XCTestCase {
    private func line(_ o: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
    }
    private func use(_ id: String, _ name: String, _ desc: String?) -> String {
        var input: [String: Any] = ["prompt": "x"]
        if let desc { input["description"] = desc }
        return line(["type": "assistant", "timestamp": "2026-12-14T23:00:00.000Z",
                     "message": ["content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }
    private func result(_ useId: String, _ text: String) -> String {
        line(["type": "user", "timestamp": "2026-12-14T23:00:01.000Z",
              "message": ["content": [["type": "tool_result", "tool_use_id": useId, "content": [["type": "text", "text": text]]]]]])
    }
    private func note(_ id: String, _ status: String) -> String {
        line(["type": "user", "timestamp": "2026-12-14T23:05:00.000Z", "origin": ["kind": "task-notification"],
              "message": ["content": "<task-notification>\n<task-id>\(id)</task-id>\n<status>\(status)</status>\n</task-notification>"]])
    }
    private let now = ISO8601DateFormatter().date(from: "2026-12-14T23:10:00Z")!

    func testAgentAndBackgroundCommandsStayPendingUntilReported() {
        let t = [use("u1", "Agent", "Review the change"),
                 result("u1", "Async agent launched successfully.\nagentId: a3410a18b9 (internal ID)"),
                 use("u2", "Bash", "Rebuild and test"),
                 result("u2", "Command running in background with ID: b02bsh0qy. Output is being written to: /x"),
                 use("u3", "Bash", "List files"), result("u3", "a\nb")].joined(separator: "\n")
        let p = BackgroundTasks.pending(transcript: Data(t.utf8), now: now)
        XCTAssertEqual(p.map(\.id), ["a3410a18b9", "b02bsh0qy"])
        XCTAssertEqual(BackgroundTasks.summary(p), "Waiting on 2 helpers \u{00B7} Rebuild and test")

        let done = t + "\n" + note("a3410a18b9", "completed") + "\n" + note("b02bsh0qy", "failed")
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(done.utf8), now: now), [])
    }

    func testCommandMovedToBackgroundCounts() {
        let t = [use("u1", "Bash", "Long build"),
                 result("u1", "Command was moved to the background (ID: bx9) so that a message could reach you")].joined(separator: "\n")
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(t.utf8), now: now).map(\.label), ["Long build"])
    }

    func testStaleLaunchesAndOrphanReportsAreIgnored() {
        let old = line(["type": "user", "timestamp": "2026-12-14T10:00:00.000Z",
                        "message": ["content": [["type": "tool_result", "tool_use_id": "u9", "content": "Async agent launched successfully.\nagentId: old1"]]]])
        let t = [old, note("never-launched", "completed"), "{not json", ""].joined(separator: "\n")
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(t.utf8), now: now), [])
    }

    func testStopWithHelpersKeepsSessionWorking() {
        let st = SessionStore()
        let t0 = Date()
        func ev(_ k: EventKind, _ dt: TimeInterval, bg: [BackgroundTasks.Task] = []) -> HookEvent {
            var e = HookEvent(kind: k, rawName: "\(k)", sessionId: "s1", receivedAt: t0.addingTimeInterval(dt))
            e.backgroundTasks = bg
            return e
        }
        st.apply(ev(.userPromptSubmit, 0))
        let changes = st.apply(ev(.stop, 5, bg: [.init(id: "a1", label: "Review the change")]))
        XCTAssertEqual(changes, [])
        XCTAssertEqual(st.session("s1")?.state, .working)
        XCTAssertEqual(st.session("s1")?.stepLabel, "Waiting on 1 helper \u{00B7} Review the change")
        // A long quiet wait does not count as stuck.
        XCTAssertEqual(st.relax(now: t0.addingTimeInterval(45 * 60)), [])
        XCTAssertEqual(st.session("s1")?.state, .working)
        XCTAssertEqual(st.apply(ev(.stop, 50 * 60)), [StateChange(sessionId: "s1", from: .working, to: .done)])
    }
}

final class ClosingQuestionTests: XCTestCase {
    func testFindsTheQuestionAReplyEndsOn() {
        XCTAssertEqual(ClosingQuestion.find("Built and tested.\n\nShould I install this on your Mac and publish it as v1.0.2?\n"),
                       "Should I install this on your Mac and publish it as v1.0.2?")
        XCTAssertEqual(ClosingQuestion.find("Done.\n> **Want me to merge it?**"), "Want me to merge it?")
        XCTAssertNil(ClosingQuestion.find("Why did it fail? The cache was stale.\nFixed and installed."))
        XCTAssertNil(ClosingQuestion.find("Example:\n```\nif x? {\n```"))
        XCTAssertNil(ClosingQuestion.find("ok?"))
    }

    func testStopOnAQuestionNeedsYou() {
        let st = SessionStore()
        let t0 = Date()
        var start = HookEvent(kind: .userPromptSubmit, sessionId: "s1", receivedAt: t0); start.prompt = "go"
        st.apply(start)
        var stop = HookEvent(kind: .stop, sessionId: "s1", receivedAt: t0.addingTimeInterval(5))
        stop.closingQuestion = "Should I publish it?"
        XCTAssertEqual(st.apply(stop), [StateChange(sessionId: "s1", from: .working, to: .needsYou)])
        XCTAssertEqual(st.session("s1")?.question, "Should I publish it?")
        XCTAssertEqual(st.session("s1")?.stepLabel, "Waiting for your answer")
    }
}

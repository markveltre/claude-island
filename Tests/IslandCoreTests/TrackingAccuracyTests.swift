import XCTest
@testable import IslandCore

/// Regression tests for the tracking-accuracy audit (2026-12-14): helper events, the plan step,
/// resumed / stopped helpers, interrupted turns, parallel tools.
final class TrackingAccuracyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 2_000_000)

    private func ev(_ k: EventKind, _ dt: TimeInterval, tool: String? = nil, input: JSONObject? = nil,
                    id: String? = nil, agent: String? = nil) -> HookEvent {
        var e = HookEvent(kind: k, sessionId: "s", receivedAt: t0.addingTimeInterval(dt))
        e.toolName = tool; e.toolInput = input; e.toolUseId = id ?? tool.map { "\($0)-\(dt)" }
        e.agentId = agent
        return e
    }
    private func at(_ dt: TimeInterval) -> Date { t0.addingTimeInterval(dt) }
    private func plan(_ st: SessionStore, _ dt: TimeInterval, _ items: [(String, String)]) {
        let input: JSONObject = ["items": items.map { ["content": $0.0, "status": $0.1] }]
        st.apply(ev(.preToolUse, dt, tool: "mcp__ccd_turn__update_plan", input: input, id: "p\(dt)"))
        st.apply(ev(.postToolUse, dt, tool: "mcp__ccd_turn__update_plan", input: input, id: "p\(dt)"))
    }

    // MARK: 1. Helper events stay off the chat's row

    func testParsesAgentIdAndInterrupt() {
        let h = HookEvent.parseSpooled(Data(#"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/a/b.swift"},"tool_use_id":"t1","agent_id":"a1b2"}"#.utf8), fileName: "ev-77-1.json")!
        XCTAssertEqual(h.agentId, "a1b2")
        let m = HookEvent.parseSpooled(Data(#"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Read"}"#.utf8), fileName: "ev-77-1.json")!
        XCTAssertNil(m.agentId)
        let i = HookEvent.parseSpooled(Data(#"{"session_id":"s","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_use_id":"t","error":"Interrupted","is_interrupt":true}"#.utf8), fileName: "ev-77-1.json")!
        XCTAssertTrue(i.isInterrupt)
        let f = HookEvent.parseSpooled(Data(#"{"session_id":"s","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_use_id":"t","error":"exit 1","is_interrupt":false}"#.utf8), fileName: "ev-77-1.json")!
        XCTAssertFalse(f.isInterrupt)
    }

    func testHelperToolsDoNotTouchParentStepStateToolsOrPlan() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        plan(st, 1, [("Write the tests", "in_progress"), ("Ship it", "pending")])
        st.apply(ev(.preToolUse, 2, tool: "Bash", input: ["description": "Run the tests"], id: "main1"))
        // A helper reads, edits and even writes its own plan meanwhile.
        st.apply(ev(.preToolUse, 3, tool: "Read", input: ["file_path": "/x/Other.swift"], id: "h1", agent: "ag1"))
        st.apply(ev(.postToolUse, 4, tool: "Read", input: ["file_path": "/x/Other.swift"], id: "h1", agent: "ag1"))
        st.apply(ev(.preToolUse, 5, tool: "TodoWrite", input: ["todos": [["content": "helper item", "status": "in_progress"]]], id: "h2", agent: "ag1"))
        st.apply(ev(.postToolUse, 6, tool: "TodoWrite", input: ["todos": [["content": "helper item", "status": "in_progress"]]], id: "h2", agent: "ag1"))
        let s = st.session("s")!
        XCTAssertEqual(s.stepLabel, "Run the tests")
        XCTAssertEqual(s.progress.current, "Write the tests")
        XCTAssertEqual(s.progress.total, 2)
        XCTAssertEqual(s.pendingTools.count, 1)
        XCTAssertEqual(s.lastEventAt, at(6), "helper events still count as activity")
        XCTAssertEqual(s.lastTurnEventAt, at(2))
    }

    func testHelperEventsAfterStopDoNotRestartTheParent() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        var stop = ev(.stop, 5); stop.backgroundTasks = [.init(id: "ag1", label: "Review")]
        st.apply(stop)
        XCTAssertEqual(st.session("s")?.stepLabel, "Waiting on 1 helper \u{00B7} Review")
        let changes = st.apply(ev(.postToolUse, 6, tool: "Edit", input: ["file_path": "/a/b.swift"], id: "h", agent: "ag1"))
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(st.session("s")?.stepLabel, "Waiting on 1 helper \u{00B7} Review")
        // And a finished chat stays finished while a helper still works.
        let st2 = SessionStore()
        st2.apply(ev(.userPromptSubmit, 0)); st2.apply(ev(.stop, 5))
        XCTAssertTrue(st2.apply(ev(.preToolUse, 6, tool: "Bash", id: "h", agent: "ag2")).isEmpty)
        XCTAssertEqual(st2.session("s")?.state, .done)
    }

    func testHelperPermissionStillNeedsYouAndRowComesBack() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 1, tool: "Bash", input: ["description": "Build it"], id: "m"))
        let ch = st.apply(ev(.permissionRequest, 2, tool: "Write", id: "h", agent: "ag1"))
        XCTAssertEqual(ch.first?.to, .needsYou)
        XCTAssertEqual(st.session("s")?.attentionReason, "A helper wants permission: Write")
        // The helper's tool then runs (the user said yes): the row goes back to what it showed.
        st.apply(ev(.postToolUse, 3, tool: "Write", id: "h", agent: "ag1"))
        XCTAssertEqual(st.session("s")?.state, .working)
        XCTAssertEqual(st.session("s")?.stepLabel, "Build it")
        XCTAssertNil(st.session("s")?.attentionReason)
        // A helper's question also needs you.
        st.apply(ev(.preToolUse, 4, tool: "AskUserQuestion", input: ["questions": [["question": "Which one?"]]], id: "q", agent: "ag1"))
        XCTAssertEqual(st.session("s")?.state, .needsYou)
        XCTAssertEqual(st.session("s")?.attentionReason, "A helper has a question for you")
    }

    func testFirstNewsFromAHelperShowsWorking() {
        let st = SessionStore()
        st.apply(ev(.preToolUse, 1, tool: "Read", id: "h", agent: "ag1"))
        XCTAssertEqual(st.session("s")?.state, .working)
        XCTAssertEqual(st.session("s")?.stepLabel, "A helper is working")
    }

    // MARK: 2. The plan step

    func testDisplayStepShowsPlanItemWhileWorking() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        XCTAssertEqual(st.session("s")?.displayStep, "Thinking\u{2026}")
        plan(st, 1, [("Fix the parser", "in_progress"), ("Add tests", "pending")])
        st.apply(ev(.preToolUse, 2, tool: "Read", input: ["file_path": "/a/Parser.swift"], id: "r"))
        var s = st.session("s")!
        XCTAssertEqual(s.displayStep, "Fix the parser")
        XCTAssertEqual(s.toolDetail, s.stepLabel)
        XCTAssertNotEqual(s.toolDetail, nil)
        plan(st, 3, [("Fix the parser", "completed"), ("Add tests", "in_progress")])
        XCTAssertEqual(st.session("s")?.displayStep, "Add tests")
        // Needs you / finished: not the plan.
        st.apply(ev(.stop, 4))
        s = st.session("s")!
        XCTAssertEqual(s.displayStep, "Finished")
        XCTAssertNil(s.toolDetail)
    }

    func testDisplayStepWithoutPlanIsTheStep() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 1, tool: "Bash", input: ["description": "Run the tests"], id: "b"))
        XCTAssertEqual(st.session("s")?.displayStep, "Run the tests")
        XCTAssertNil(st.session("s")?.toolDetail)
    }

    // MARK: 3 / 4a. Resumed and stopped helpers

    private func line(_ o: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
    }
    private func use(_ id: String, _ name: String, _ desc: String?, _ ts: String) -> String {
        var input: [String: Any] = ["prompt": "x"]
        if let desc { input["description"] = desc }
        return line(["type": "assistant", "timestamp": ts,
                     "message": ["content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }
    private func result(_ useId: String, _ text: String, _ ts: String) -> String {
        line(["type": "user", "timestamp": ts,
              "message": ["content": [["type": "tool_result", "tool_use_id": useId, "content": [["type": "text", "text": text]]]]]])
    }
    private func note(_ id: String, _ status: String, _ ts: String) -> String {
        line(["type": "user", "timestamp": ts, "origin": ["kind": "task-notification"],
              "message": ["content": "<task-notification>\n<task-id>\(id)</task-id>\n<status>\(status)</status>\n</task-notification>"]])
    }
    private let now = ISO8601DateFormatter().date(from: "2026-12-14T23:30:00Z")!

    func testResumedHelperCountsAgainUntilItReportsAgain() {
        // Shapes from real transcripts (Claude Code 2.1.345).
        let launched = [use("u1", "Agent", "Audit the change", "2026-12-14T23:00:00.000Z"),
                        result("u1", "Async agent launched successfully.\nagentId: add18ff96eb83d6b8 (internal ID)", "2026-12-14T23:00:01.000Z"),
                        note("add18ff96eb83d6b8", "completed", "2026-12-14T23:05:00.000Z")]
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(launched.joined(separator: "\n").utf8), now: now), [])
        let resumed = launched + [use("u2", "SendMessage", nil, "2026-12-14T23:06:00.000Z"),
                                  result("u2", #"{"success":true,"message":"Resuming agent add18ff","resumedAgentId":"add18ff96eb83d6b8","pin":{"id":"add18ff96eb83d6b8"}}"#, "2026-12-14T23:06:01.000Z")]
        let p = BackgroundTasks.pending(transcript: Data(resumed.joined(separator: "\n").utf8), now: now)
        XCTAssertEqual(p, [.init(id: "add18ff96eb83d6b8", label: "Audit the change")])
        let again = resumed + [note("add18ff96eb83d6b8", "completed", "2026-12-14T23:10:00.000Z")]
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(again.joined(separator: "\n").utf8), now: now), [])
    }

    func testQueuedMessageReopensAFinishedHelper() {
        let t = [use("u1", "Agent", "Build it", "2026-12-14T23:00:00.000Z"),
                 result("u1", "Async agent launched successfully.\nagentId: a77 (internal ID)", "2026-12-14T23:00:01.000Z"),
                 note("a77", "completed", "2026-12-14T23:01:00.000Z"),
                 use("u2", "SendMessage", nil, "2026-12-14T23:02:00.000Z"),
                 result("u2", #"{"success":true,"message":"Message queued for delivery to a77 at its next tool round. If it finishes first, it is resumed with the message and notifies again, so wait for that notification before resending."}"#, "2026-12-14T23:02:01.000Z")]
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(t.joined(separator: "\n").utf8), now: now).map(\.id), ["a77"])
        XCTAssertEqual(BackgroundTasks.resumedId("Message queued for delivery to a77 at its next tool round"), "a77")
        XCTAssertEqual(BackgroundTasks.resumedId(#"{"resumedAgentId": "a88"}"#), "a88")
        XCTAssertNil(BackgroundTasks.resumedId("nothing here"))
    }

    func testStoppedTaskIsClosed() {
        let t = [use("u1", "Bash", "Watch for changes", "2026-12-14T23:00:00.000Z"),
                 result("u1", "Command running in background with ID: b21vaiam4. Output is being written to: /x", "2026-12-14T23:00:01.000Z"),
                 use("u2", "TaskStop", nil, "2026-12-14T23:01:00.000Z"),
                 result("u2", #"{"message":"Successfully stopped task: b21vaiam4 (cd ~/x && sleep 180)","task_id":"b21vaiam4"}"#, "2026-12-14T23:01:01.000Z")]
        XCTAssertEqual(BackgroundTasks.pending(transcript: Data(t.joined(separator: "\n").utf8), now: now), [])
        XCTAssertNil(BackgroundTasks.stoppedId("Successfully stopped task: <id>"), "the tool's own doc text is no id")
    }

    // MARK: 4b. Interrupted / rejected turns

    func testInterruptDuringToolEndsTurnQuietly() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        plan(st, 1, [("Do it", "in_progress")])
        st.apply(ev(.preToolUse, 2, tool: "Bash", input: ["description": "Long build"], id: "b"))
        var stop = ev(.postToolUseFailure, 30, tool: "Bash", id: "b"); stop.isInterrupt = true
        let ch = st.apply(stop)
        XCTAssertEqual(ch.first?.to, .idle, "idle, not done: no alert")
        let s = st.session("s")!
        XCTAssertTrue(s.interrupted)
        XCTAssertFalse(s.turnOpen)
        XCTAssertTrue(s.pendingTools.isEmpty)
        XCTAssertFalse(s.progress.hasCurrent)
        XCTAssertEqual(s.lastRequestSeconds, 30, "the clock stops")
        XCTAssertEqual(st.requests.samples.count, 0, "but an interrupted request is not recorded")
        // The next prompt starts fresh.
        st.apply(ev(.userPromptSubmit, 100))
        XCTAssertFalse(st.session("s")!.interrupted)
        XCTAssertEqual(st.session("s")?.state, .working)
    }

    private func reg(_ status: String, _ dt: TimeInterval) -> RegistryEntry {
        var r = RegistryEntry(pid: 4242, sessionId: "s", status: status, updatedAt: at(dt))
        r.statusAt = at(dt)
        return r
    }

    func testRegistryIdleWithoutStopEndsTurnAfterGrace() {
        // Esc while Claude was mid-tool (no is_interrupt hook): the tool stays "running", so the
        // stuck rule never fires. Claude Code's registry says idle; no Stop follows.
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 2, tool: "Edit", input: ["file_path": "/a/b.swift"], id: "e"))
        XCTAssertTrue(st.applyRegistry([reg("idle", 5)], now: at(6)).isEmpty, "inside the grace: maybe a Stop is on its way")
        XCTAssertEqual(st.interruptRecheck([reg("idle", 5)], now: at(6))!, 14, accuracy: 0.01)
        let ch = st.applyRegistry([reg("idle", 5)], now: at(21))
        XCTAssertEqual(ch.first?.to, .idle)
        XCTAssertTrue(st.session("s")!.interrupted)
        XCTAssertNil(st.interruptRecheck([reg("idle", 5)], now: at(22)))
    }

    func testRejectedPermissionEndsTurnQuietly() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 1, tool: "Bash", id: "b"))
        st.apply(ev(.permissionRequest, 2, tool: "Bash", id: "b"))
        XCTAssertTrue(st.applyRegistry([reg("waiting", 2)], now: at(30)).isEmpty)
        // While the chat's own dialog may be open the registry is not trusted ("waiting" is unverified).
        XCTAssertTrue(st.applyRegistry([reg("idle", 40)], now: at(60)).isEmpty)
        XCTAssertEqual(st.session("s")?.state, .needsYou)
        // Claude Code's "waiting for your input" nudge (~60 s after it went idle) says the turn is over.
        var n = ev(.notification, 100); n.notificationType = "idle_prompt"
        XCTAssertEqual(st.apply(n).first?.to, .idle)
        XCTAssertTrue(st.session("s")!.interrupted)
    }

    func testRegistryIdleDoesNotEndNormalOrFinishedTurns() {
        // Busy: nothing. Idle older than the last event: nothing (stale file).
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 10))
        st.applyRegistry([reg("busy", 11)], now: at(100))
        st.applyRegistry([reg("idle", 5)], now: at(100))
        XCTAssertEqual(st.session("s")?.state, .working)
        // After a Stop the turn is closed: a closing question stays "needs you", done stays done.
        var q = ev(.stop, 20); q.closingQuestion = "Want me to ship it?"
        st.apply(q)
        st.applyRegistry([reg("idle", 21)], now: at(100))
        XCTAssertEqual(st.session("s")?.state, .needsYou)
        // Waiting on helpers: the registry is not the judge.
        st.apply(ev(.userPromptSubmit, 200))
        var h = ev(.stop, 210); h.backgroundTasks = [.init(id: "a", label: "A helper")]
        st.apply(h)
        st.applyRegistry([reg("idle", 211)], now: at(400))
        XCTAssertEqual(st.session("s")?.state, .working)
        // Plain case: idle after the last event, past the grace.
        let st2 = SessionStore()
        st2.apply(ev(.userPromptSubmit, 0))
        st2.apply(ev(.preToolUse, 1, tool: "Bash", id: "b"))
        XCTAssertEqual(st2.applyRegistry([reg("idle", 10)], now: at(30)).first?.to, .idle)
        // ...and the idle nudge after a finished turn changes nothing.
        let st3 = SessionStore()
        st3.apply(ev(.userPromptSubmit, 0)); st3.apply(ev(.stop, 5))
        var n = ev(.notification, 70); n.notificationType = "idle_prompt"
        XCTAssertTrue(st3.apply(n).isEmpty)
        XCTAssertEqual(st3.session("s")?.state, .done)
    }

    func testHelperActivityDoesNotHideAnInterrupt() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 1, tool: "Bash", id: "b"))
        st.apply(ev(.preToolUse, 30, tool: "Read", id: "h", agent: "ag1"))   // after the interrupt
        XCTAssertEqual(st.applyRegistry([reg("idle", 10)], now: at(40)).first?.to, .idle)
    }

    func testInterruptedTurnIsNoCelebration() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 1, tool: "Bash", id: "b"))
        var c = CelebrationTracker()
        _ = c.update(Array(st.sessions.values), now: at(1))
        var i = ev(.postToolUseFailure, 400, tool: "Bash", id: "b"); i.isInterrupt = true
        st.apply(i)
        // Another session finishing in the same window would otherwise make it "2 sessions".
        var other = Session(id: "o", now: at(0)); other.state = .done; other.stateSince = at(390)
        XCTAssertFalse(c.update(Array(st.sessions.values), now: at(401)))
        XCTAssertFalse(c.update(Array(st.sessions.values) + [other], now: at(402)))
    }

    // MARK: Wake-up turns (a helper's report, no user prompt)

    private func ups(_ dt: TimeInterval, _ prompt: String) -> HookEvent {
        var e = ev(.userPromptSubmit, dt); e.prompt = prompt; e.cwd = "/x/Proj"; return e
    }
    private let wake = "<task-notification>\n<task-id>ag1</task-id>\n<status>completed</status>\n</task-notification>"

    func testWakeUpDetection() {
        XCTAssertTrue(ups(0, wake).isWakeUp)
        XCTAssertTrue(ups(0, "  \n" + wake).isWakeUp)
        XCTAssertFalse(ups(0, "Please look at <task-notification> handling").isWakeUp)
        XCTAssertFalse(ev(.preToolUse, 0).isWakeUp)
    }

    func testOldPlanHidesAfterALaterRequestWithoutOne() {
        let st = SessionStore()
        st.apply(ups(0, "Ship the updater"))
        plan(st, 1, [("A", "completed"), ("B", "completed"), ("C", "completed"), ("D", "in_progress"), ("E", "pending")])
        st.apply(ev(.stop, 10))
        XCTAssertEqual(st.session("s")?.progress.label, "4 of 5")
        XCTAssertTrue(st.session("s")!.progress.isLatest, "still that reply's plan: shown")
        st.apply(ups(20, "Give me my GitHub link"))
        st.apply(ev(.stop, 30))
        XCTAssertFalse(st.session("s")!.progress.isLatest, "a later reply with no plan hides the old one")
        st.apply(ups(40, "Next thing"))
        plan(st, 41, [("X", "in_progress")])
        XCTAssertTrue(st.session("s")!.progress.isLatest, "a new plan shows again")
    }

    func testWakeUpTurnKeepsPlanNameAndRequest() {
        let st = SessionStore()
        st.apply(ups(0, "Build the settings page"))
        plan(st, 1, [("Write the view", "completed"), ("Wire it up", "in_progress"), ("Test", "pending")])
        var stop = ev(.stop, 10); stop.backgroundTasks = [.init(id: "ag1", label: "Review")]; stop.cwd = "/x/Proj"
        st.apply(stop)
        XCTAssertEqual(st.session("s")?.displayStep, "Waiting on 1 helper \u{00B7} Review", "between turns: the helpers")
        // The helper reports back: a wake-up turn.
        st.apply(ups(100, wake))
        st.apply(ev(.preToolUse, 101, tool: "Read", input: ["file_path": "/x/Proj/View.swift"], id: "r"))
        var s = st.session("s")!
        XCTAssertEqual(s.displayStep, "Wire it up", "the plan carries on")
        XCTAssertTrue(s.progress.hasCurrent, "and so does its pie")
        XCTAssertEqual(s.progress.turnDone, 1)
        XCTAssertEqual(s.firstPrompt, "Build the settings page")
        XCTAssertEqual(s.requestStartedAt, at(0), "same request, same clock")
        var done = ev(.stop, 200); done.cwd = "/x/Proj"
        st.apply(done)
        s = st.session("s")!
        XCTAssertEqual(s.lastRequestSeconds, 200, "one request: prompt to the real finish")
        XCTAssertEqual(st.requests.samples.values.first?.count, 1)
        // A late report after the request finished: a fresh clock, but no request of its own.
        st.apply(ups(300, wake))
        XCTAssertEqual(st.session("s")?.requestStartedAt, at(300))
        // The finished reply checked off its step in progress (as the desktop app does), so the
        // late report has no step left to carry on.
        XCTAssertEqual(st.session("s")?.progress.label, "2 of 3")
        XCTAssertNotEqual(st.session("s")?.displayStep, "Wire it up")
        var late = ev(.stop, 320); late.cwd = "/x/Proj"
        st.apply(late)
        XCTAssertEqual(st.session("s")?.lastRequestSeconds, 20)
        XCTAssertEqual(st.requests.samples.values.first?.count, 1, "wake-up turns are not recorded")
        // A real prompt starts over: only its own plan.
        st.apply(ups(400, "Now the dark mode"))
        st.apply(ev(.preToolUse, 401, tool: "Read", input: ["file_path": "/x/Proj/Theme.swift"], id: "t"))
        XCTAssertEqual(st.session("s")?.displayStep, "Reading Theme.swift")
        XCTAssertFalse(st.session("s")!.progress.hasCurrent)
        var end = ev(.stop, 410); end.cwd = "/x/Proj"
        st.apply(end)
        XCTAssertEqual(st.requests.samples.values.first?.count, 2)
        XCTAssertFalse(st.session("s")!.progress.isLatest, "the old plan's \"2 of 3\" no longer shows under Finished")
    }

    func testWakeUpFirstSeenHasNoPlanAndNoName() {
        let st = SessionStore()
        st.apply(ups(0, wake))
        let s = st.session("s")!
        XCTAssertNil(s.firstPrompt)
        XCTAssertEqual(s.state, .working)
        XCTAssertFalse(s.progress.hasCurrent)
    }

    // MARK: Audit round 5: open asks per asker (P1-P4)

    private func pev(_ k: EventKind, _ dt: TimeInterval, tool: String? = nil, id: String? = nil,
                     agent: String? = nil, prompt: String? = nil) -> HookEvent {
        var e = ev(k, dt, tool: tool, id: id, agent: agent); e.prompt = prompt; e.cwd = "/x/proj"; return e
    }

    /// P1: the chat finished; a leftover helper asks; the owner says yes. Back to Finished, but as a
    /// restore: no second done alert / chime / finish count, the finish time unchanged.
    func testP1HelperAskWhileDoneRestoresQuietly() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi")); st.apply(pev(.stop, 5))
        let a = st.apply(pev(.permissionRequest, 10, tool: "Write", id: "h", agent: "ag"))
        XCTAssertEqual(a, [StateChange(sessionId: "s", from: .done, to: .needsYou)])
        let b = st.apply(pev(.postToolUse, 20, tool: "Write", id: "h", agent: "ag"))
        XCTAssertEqual(b, [StateChange(sessionId: "s", from: .needsYou, to: .done, restored: true)])
        XCTAssertEqual(st.session("s")?.stateSince, at(5), "still finished since the real Stop")
        // No second celebration episode either.
        var c = CelebrationTracker()
        let done = st.session("s")!
        XCTAssertFalse(c.update([done], now: at(6)))
        var asking = done; asking.state = .needsYou; asking.asks = [Ask(who: "ag", reason: "x", question: nil, since: at(10))]
        XCTAssertFalse(c.update([asking], now: at(10)))
        XCTAssertFalse(c.update([done], now: at(20)))
    }

    /// P2: two helpers ask at once; answering the first keeps the row on the second.
    func testP2TwoHelpersAsk() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        st.apply(pev(.preToolUse, 1, tool: "Agent", id: "A")); st.apply(pev(.preToolUse, 1, tool: "Agent", id: "B"))
        st.apply(pev(.permissionRequest, 2, tool: "Write", id: "ha", agent: "a"))
        st.apply(pev(.permissionRequest, 3, tool: "Bash", id: "hb", agent: "b"))
        st.apply(pev(.postToolUse, 10, tool: "Write", id: "ha", agent: "a"))
        var s = st.session("s")!
        XCTAssertEqual(s.state, .needsYou)
        XCTAssertEqual(s.attentionReason, "A helper wants permission: Bash")
        XCTAssertEqual(s.stateSince, at(2), "waiting since the first ask")
        let ch = st.apply(pev(.postToolUse, 12, tool: "Bash", id: "hb", agent: "b"))
        s = st.session("s")!
        XCTAssertEqual(s.state, .working)
        XCTAssertEqual(ch.first?.restored, true)
    }

    /// P3: interrupted, then a wake-up an hour later: a fresh clock, nothing recorded.
    func testP3InterruptThenWakeUp() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        st.apply(pev(.preToolUse, 1, tool: "Bash", id: "b"))
        var x = pev(.postToolUseFailure, 30, tool: "Bash", id: "b"); x.isInterrupt = true; st.apply(x)
        st.apply(pev(.userPromptSubmit, 3600, prompt: "<task-notification>\n<task-id>x</task-id>"))
        XCTAssertEqual(st.session("s")?.requestStartedAt, at(3600))
        XCTAssertNil(st.timeLeft(for: st.session("s")!, now: at(3601)), "no time-left guess on a wake-up's clock")
        st.apply(pev(.stop, 3630))
        XCTAssertEqual(st.session("s")?.lastRequestSeconds, 30)
        XCTAssertTrue(st.requests.samples.isEmpty)
    }

    /// P4: a helper asks, then the chat itself asks; answering the helper keeps the chat's dialog.
    func testP4ParentAskSurvivesHelperAnswer() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        st.apply(pev(.permissionRequest, 2, tool: "Write", id: "ha", agent: "a"))
        st.apply(pev(.permissionRequest, 3, tool: "Bash", id: "pb"))
        st.apply(pev(.postToolUse, 10, tool: "Write", id: "ha", agent: "a"))
        var s = st.session("s")!
        XCTAssertEqual(s.state, .needsYou)
        XCTAssertEqual(s.attentionReason, "Wants permission: Bash")
        // The chat's own tool then runs: its ask closes too.
        st.apply(pev(.postToolUse, 12, tool: "Bash", id: "pb"))
        s = st.session("s")!
        XCTAssertEqual(s.state, .working)
        XCTAssertTrue(s.asks.isEmpty)
    }

    func testHelperAskClosesOnItsReportOrWhenNothingRuns() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        st.apply(pev(.permissionRequest, 2, tool: "Write", id: "h", agent: "ag1"))
        var stop = pev(.stop, 5); stop.backgroundTasks = [.init(id: "ag1", label: "Review")]
        st.apply(stop)
        XCTAssertEqual(st.session("s")?.state, .needsYou, "the helper still waits")
        st.apply(pev(.userPromptSubmit, 50, prompt: "<task-notification>\n<task-id>ag1</task-id>\n<status>completed</status>\n</task-notification>"))
        XCTAssertEqual(st.session("s")?.state, .working, "its report closed its ask")
        // A helper ask left over when the chat finishes with nothing running is closed by that Stop.
        st.apply(pev(.permissionRequest, 60, tool: "Bash", id: "h2", agent: "ag2"))
        XCTAssertEqual(st.apply(pev(.stop, 70)).first?.to, .done)
        // And a helper's own SubagentStop closes its ask.
        st.apply(pev(.userPromptSubmit, 80, prompt: "again"))
        st.apply(pev(.permissionRequest, 81, tool: "Bash", id: "h3", agent: "ag3"))
        st.apply(pev(.subagentStop, 82, agent: "ag3"))
        XCTAssertEqual(st.session("s")?.state, .working)
    }

    func testRegistryNeverInterruptsWhileAHelperAsks() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        st.apply(pev(.permissionRequest, 2, tool: "Write", id: "h", agent: "ag"))
        XCTAssertTrue(st.applyRegistry([reg("idle", 5)], now: at(60)).isEmpty)
        XCTAssertNil(st.interruptRecheck([reg("idle", 5)], now: at(6)))
    }

    // MARK: Audit round 6: asks of helpers that never speak again

    private func idleNudge(_ dt: TimeInterval) -> HookEvent {
        var n = pev(.notification, dt); n.notificationType = "idle_prompt"; return n
    }

    /// Probe A: a foreground helper asks, the user presses Esc; the helper sends nothing more.
    func testR6AEscClosesForegroundHelperAsk() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi")); st.apply(pev(.preToolUse, 1, tool: "Task", id: "t"))
        st.apply(pev(.permissionRequest, 5, tool: "Write", id: "w", agent: "ag"))
        var x = pev(.postToolUseFailure, 10, tool: "Task", id: "t"); x.isInterrupt = true
        XCTAssertEqual(st.apply(x).first?.to, .idle)
        XCTAssertTrue(st.session("s")!.asks.isEmpty)
        XCTAssertTrue(st.apply(idleNudge(70)).isEmpty)
        st.apply(pev(.userPromptSubmit, 5000, prompt: "next")); st.apply(pev(.preToolUse, 5001, tool: "Bash", id: "b"))
        XCTAssertEqual(st.session("s")?.state, .working)
        XCTAssertNil(st.session("s")?.attentionReason)
        st.apply(pev(.postToolUse, 5002, tool: "Bash", id: "b"))
        XCTAssertEqual(st.apply(pev(.stop, 5003)), [StateChange(sessionId: "s", from: .working, to: .done)])
    }

    /// Probe C: the chat finished, a helper asks, then dies without a word. The idle nudge (no dialog
    /// can be open) closes the ask silently: back to Finished as a restore.
    func testR6CIdleNudgeClosesEveryDialogAsk() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi")); st.apply(pev(.stop, 5))
        st.apply(pev(.permissionRequest, 10, tool: "Write", id: "w", agent: "ag"))
        XCTAssertEqual(st.session("s")?.state, .needsYou)
        XCTAssertEqual(st.apply(idleNudge(100)), [StateChange(sessionId: "s", from: .needsYou, to: .done, restored: true)])
        _ = st.relax(now: at(99_999))
        XCTAssertEqual(st.session("s")?.state, .idle)
    }

    func testIdleNudgeKeepsAReplyEndingOnAQuestion() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        var q = pev(.stop, 5); q.closingQuestion = "Ship it?"
        st.apply(q)
        XCTAssertTrue(st.apply(idleNudge(65)).isEmpty)
        XCTAssertEqual(st.session("s")?.attentionReason, "Asked you a question")
    }

    func testStopKeepsAsksOfBackgroundHelpersOnly() {
        let st = SessionStore()
        st.apply(pev(.userPromptSubmit, 0, prompt: "hi"))
        st.apply(pev(.permissionRequest, 2, tool: "Write", id: "w", agent: "bg"))
        st.apply(pev(.permissionRequest, 3, tool: "Edit", id: "e", agent: "fg"))
        var stop = pev(.stop, 5); stop.backgroundTasks = [.init(id: "bg", label: "Review")]
        st.apply(stop)
        XCTAssertEqual(st.session("s")!.asks.map(\.who), ["bg"], "the foreground helper ended with the turn")
        // A later plain Stop (the running list missed it) still keeps the known background helper's ask.
        st.apply(pev(.userPromptSubmit, 10, prompt: "more")); st.apply(pev(.stop, 12))
        XCTAssertEqual(st.session("s")!.asks.map(\.who), ["bg"])
        // Its report closes it.
        st.apply(pev(.userPromptSubmit, 20, prompt: "<task-notification>\n<task-id>bg</task-id>\n<status>completed</status>\n</task-notification>"))
        XCTAssertTrue(st.session("s")!.asks.isEmpty)
    }

    // MARK: Minor: parallel tools

    func testPostToolKeepsLabelOfToolStillRunning() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        st.apply(ev(.preToolUse, 1, tool: "Bash", input: ["description": "Run the tests"], id: "a"))
        st.apply(ev(.preToolUse, 2, tool: "Read", input: ["file_path": "/a/b.swift"], id: "b"))
        st.apply(ev(.postToolUse, 3, tool: "Read", input: ["file_path": "/a/b.swift"], id: "b"))
        XCTAssertEqual(st.session("s")?.stepLabel, "Run the tests")
        XCTAssertEqual(st.session("s")?.stepStartedAt, at(1))
        st.apply(ev(.postToolUse, 9, tool: "Bash", input: ["description": "Run the tests"], id: "a"))
        XCTAssertEqual(st.session("s")?.stepLabel, "Thinking\u{2026}")
    }
}

import XCTest
@testable import IslandCore

private func json(_ s: String) -> JSONObject {
    try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! JSONObject
}

final class HookParsingTests: XCTestCase {
    // Shapes captured from a real `claude -p` run with probe hooks (Claude Code 2.1.322 / 2.1.345),
    // as the hook spools them: raw stdin in ev-<claude pid>-<hook pid>.json.
    let pre = #"{"session_id":"136b4f6d","transcript_path":"/Users/x/.claude/projects/p/136b4f6d.jsonl","cwd":"/Users/x/Projects/Foo","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"npm test -- --watch=false","description":"Run tests"},"tool_use_id":"toolu_1","prompt_id":"p1"}"#

    private func spooled(_ s: String, pid: Int = 77) -> HookEvent? {
        HookEvent.parseSpooled(Data(s.utf8), fileName: "ev-\(pid)-1234.json")
    }

    func testSpooledPayloadParsing() {
        let e = spooled(pre, pid: 18737)!
        XCTAssertEqual(e.kind, .preToolUse)
        XCTAssertEqual(e.sessionId, "136b4f6d")
        XCTAssertEqual(e.pid, 18737)
        XCTAssertEqual(e.cwd, "/Users/x/Projects/Foo")
        XCTAssertEqual(e.toolName, "Bash")
        XCTAssertEqual(e.toolInput?["command"] as? String, "npm test -- --watch=false")
        XCTAssertEqual(e.toolUseId, "toolu_1")
        XCTAssertEqual(e.origin, .hook)
    }

    func testPostToolUseKeepsTaskIdAndDuration() {
        let s = #"{"session_id":"a","hook_event_name":"PostToolUse","tool_name":"TaskCreate","tool_input":{"subject":"Say hi"},"tool_response":{"task":{"id":"2","subject":"Say hi"}},"tool_use_id":"t","duration_ms":12}"#
        let e = spooled(s, pid: 5)!
        XCTAssertEqual(e.kind, .postToolUse)
        XCTAssertEqual(e.createdTaskId, "2")
        XCTAssertEqual(e.durationMs, 12)
        XCTAssertEqual(e.pid, 5)
    }

    func testNotificationStopEndAndUnknown() {
        let n = spooled(#"{"session_id":"a","hook_event_name":"Notification","message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}"#)!
        XCTAssertEqual(n.kind, .notification)
        XCTAssertEqual(n.notificationType, "permission_prompt")
        let end = spooled(#"{"session_id":"a","hook_event_name":"SessionEnd","reason":"other"}"#)!
        XCTAssertEqual(end.kind, .sessionEnd)
        let odd = spooled(#"{"session_id":"a","hook_event_name":"SomethingNew"}"#)!
        XCTAssertEqual(odd.kind, .other)
        XCTAssertEqual(odd.rawName, "SomethingNew")
    }

    func testGarbageAndMissingFields() {
        XCTAssertNotNil(spooled(#"{"session_id":"a","hook_event_name":"Stop"}"#))
        XCTAssertNil(spooled("not json"))
        XCTAssertNil(spooled(#"{"hook_event_name":"Stop"}"#))   // no session
        XCTAssertNil(spooled(#"{"session_id":"a"}"#))            // no event name
        XCTAssertNil(HookEvent.parsePayload(["session_id": "", "hook_event_name": "Stop"], pid: nil))
        XCTAssertNil(spooled(#"{"session_id":"a","hook_event_name":"Stop"}"#, pid: 1)?.pid)  // launchd is no Claude
    }

    func testRegistryEntry() {
        let r = RegistryEntry.parse(Data(#"{"pid":16807,"sessionId":"8a66","cwd":"/Users/x/Desktop","entrypoint":"claude-desktop","name":"Settings page","status":"busy","updatedAt":1797206612911}"#.utf8))!
        XCTAssertEqual(r.pid, 16807)
        XCTAssertEqual(r.entrypoint, "claude-desktop")
        XCTAssertEqual(r.status, "busy")
        XCTAssertEqual(r.updatedAt!.timeIntervalSince1970, 1797206612.911, accuracy: 0.01)
    }
}

final class StateMachineTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func ev(_ k: EventKind, _ dt: TimeInterval = 0, tool: String? = nil, input: JSONObject? = nil,
            id: String? = nil, msg: String? = nil, type: String? = nil, sid: String = "s1") -> HookEvent {
        HookEvent(kind: k, sessionId: sid, cwd: "/p/MyProject", toolName: tool, toolInput: input,
                  toolUseId: id, prompt: k == .userPromptSubmit ? "Fix the login bug please" : nil,
                  message: msg, notificationType: type, pid: 42, receivedAt: t0.addingTimeInterval(dt))
    }

    func testStepLabelsArePlainWords() {
        XCTAssertEqual(StepLabel.label(tool: "Bash", input: ["command": "B=~/.local/x; strings -a $B | grep foo", "description": "Look for hook events\nmore"]), "Look for hook events")
        XCTAssertEqual(StepLabel.label(tool: "Bash", input: ["command": "rm -rf build", "description": "  "]), "Running a command")
        XCTAssertEqual(StepLabel.label(tool: "Grep", input: ["pattern": "foo|bar\\("]), "Searching the code")
        XCTAssertEqual(StepLabel.label(tool: "Agent", input: ["description": "Review the change"]), "Helper: Review the change")
        XCTAssertEqual(StepLabel.label(tool: "mcp__claude-in-chrome__computer", input: nil), "Working in Chrome")
        XCTAssertEqual(StepLabel.label(tool: "mcp__computer-use__app_click", input: nil), "Using your Mac")
    }

    func testHappyPathTransitions() {
        let st = SessionStore()
        XCTAssertEqual(st.apply(ev(.sessionStart)), [StateChange(sessionId: "s1", from: nil, to: .idle)])
        XCTAssertEqual(st.apply(ev(.userPromptSubmit, 1)), [StateChange(sessionId: "s1", from: .idle, to: .working)])
        XCTAssertEqual(st.session("s1")?.firstPrompt, "Fix the login bug please")
        XCTAssertEqual(st.session("s1")?.folderName, "MyProject")
        XCTAssertEqual(st.apply(ev(.preToolUse, 2, tool: "Bash", input: ["command": "npm test"], id: "t1")), [])
        XCTAssertEqual(st.session("s1")?.stepLabel, "Running a command")
        XCTAssertEqual(st.session("s1")?.stepKey, "Bash:npm")
        st.apply(ev(.postToolUse, 12, tool: "Bash", id: "t1"))
        XCTAssertEqual(st.session("s1")?.stepLabel, "Thinking\u{2026}")
        XCTAssertEqual(st.history.samples["Bash:npm"], [10])
        XCTAssertEqual(st.apply(ev(.stop, 13)), [StateChange(sessionId: "s1", from: .working, to: .done)])
        XCTAssertEqual(st.apply(ev(.sessionEnd, 14)), [StateChange(sessionId: "s1", from: .done, to: nil)])
        XCTAssertNil(st.session("s1"))
    }

    func testNeedsYouSources() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit))
        XCTAssertEqual(st.apply(ev(.permissionRequest, 1, tool: "Bash")).first?.to, .needsYou)
        XCTAssertEqual(st.apply(ev(.postToolUse, 2, tool: "Bash", id: "x")).first?.to, .working)
        XCTAssertEqual(st.apply(ev(.notification, 3, msg: "Claude needs your permission to use Bash", type: "permission_prompt")).first?.to, .needsYou)
        st.apply(ev(.postToolUse, 4))
        XCTAssertEqual(st.apply(ev(.preToolUse, 5, tool: "AskUserQuestion", input: [:], id: "q")).first?.to, .needsYou)
        XCTAssertEqual(st.session("s1")?.attentionReason, "Has a question for you")
        st.apply(ev(.postToolUse, 6, tool: "AskUserQuestion", id: "q"))
        st.apply(ev(.stop, 7))
        // the 60s idle nudge after Stop must not flip done -> needs you
        XCTAssertEqual(st.apply(ev(.notification, 70, msg: "Claude is waiting for your input", type: "idle_prompt")), [])
        XCTAssertEqual(st.session("s1")?.state, .done)
    }

    func testOrderingPinsNeedsYou() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0, sid: "a"))
        st.apply(ev(.stop, 1, sid: "b"))
        st.apply(ev(.userPromptSubmit, 2, sid: "c"))
        st.apply(ev(.permissionRequest, 3, tool: "Edit", sid: "c0"))
        st.apply(ev(.userPromptSubmit, 0.5, sid: "d"))
        st.apply(ev(.permissionRequest, 0.6, sid: "d"))
        let ids = st.ordered.map(\.id)
        XCTAssertEqual(Array(ids.prefix(2)), ["c0", "d"])
        XCTAssertEqual(st.ordered.map(\.state), [.needsYou, .needsYou, .done, .working, .working])
    }

    func testFallbackIgnoredOnceHooksSeen() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit))
        var tr = HookEvent(kind: .stop, sessionId: "s1", receivedAt: t0.addingTimeInterval(1), origin: .transcript)
        XCTAssertEqual(st.apply(tr), [])
        XCTAssertEqual(st.session("s1")?.state, .working)
        tr.sessionId = "s2"
        XCTAssertEqual(st.apply(tr).first?.to, .done)  // transcript-only session works
    }

    func testRegistryDrivesHooklessSessions() {
        let st = SessionStore()
        let now = t0
        // stale idle desktop tab: ignored
        XCTAssertEqual(st.applyRegistry([RegistryEntry(pid: 1, sessionId: "old", status: "idle", updatedAt: now.addingTimeInterval(-7200))], now: now), [])
        XCTAssertNil(st.session("old"))
        let busy = RegistryEntry(pid: 2, sessionId: "d", cwd: "/Users/x/Desktop", entrypoint: "claude-desktop", name: "Settings page", status: "busy", updatedAt: now)
        XCTAssertEqual(st.applyRegistry([busy], now: now).first?.to, .working)
        XCTAssertEqual(st.session("d")?.entrypoint, .desktop)
        XCTAssertEqual(st.session("d")?.displayName, "Settings page")
        var idle = busy; idle.status = "idle"
        XCTAssertEqual(st.applyRegistry([idle], now: now.addingTimeInterval(5)).first?.to, .done)
    }

    func testRelaxDoneToIdle() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit))
        st.apply(ev(.stop, 1))
        XCTAssertEqual(st.relax(now: t0.addingTimeInterval(60)), [])
        XCTAssertEqual(st.relax(now: t0.addingTimeInterval(11 * 60)).first?.to, .idle)
    }
}

final class ProgressTests: XCTestCase {
    func testTodoWrite() {
        var p = ProgressTracker()
        p.apply(tool: "TodoWrite", input: json(#"{"todos":[{"content":"A","status":"completed"},{"content":"B","status":"in_progress","activeForm":"Doing B"},{"content":"C","status":"pending"}]}"#))
        XCTAssertEqual(p.label, "1 of 3")
        XCTAssertEqual(p.current, "B")
    }

    func testUpdatePlanItemsAdvanceAndDoneStart() {
        var p = ProgressTracker()
        let tool = "mcp__ccd_turn__update_plan"
        p.apply(tool: tool, input: json(#"{"items":[{"content":"Read","status":"in_progress"},{"content":"Build","status":"pending"},{"content":"Test","status":"pending"},{"content":"Ship","status":"pending"}]}"#))
        XCTAssertEqual(p.label, "0 of 4")
        p.apply(tool: tool, input: ["advance": true])
        XCTAssertEqual(p.label, "1 of 4"); XCTAssertEqual(p.current, "Build")
        p.apply(tool: tool, input: json(#"{"done":[1,2,3],"start":4}"#))
        XCTAssertEqual(p.label, "3 of 4"); XCTAssertEqual(p.current, "Ship")
        p.apply(tool: tool, input: ["advance": true])
        XCTAssertEqual(p.label, "4 of 4"); XCTAssertNil(p.current)
    }

    func testUpdatePlanDoneStartWithoutKnownList() {
        var p = ProgressTracker()
        p.apply(tool: "mcp__ccd_turn__update_plan", input: json(#"{"done":[1,2],"start":3}"#))
        XCTAssertEqual(p.label, "2 of 3")
    }

    /// The desktop app checks off the step in progress itself when the reply ends; a finished chat
    /// must not be left at "2 of 3". Esc / errors and TodoWrite lists are left as they are.
    func testDesktopPlanLastStepCompletesWhenReplyEnds() {
        var p = ProgressTracker(); p.newTurn()
        p.apply(tool: "mcp__ccd_turn__update_plan", input: json(#"{"done":[1,2],"start":3}"#))
        p.endTurn(finished: true)
        XCTAssertEqual(p.label, "3 of 3"); XCTAssertNil(p.current)

        var pending = ProgressTracker(); pending.newTurn()
        pending.apply(tool: "mcp__ccd_turn__update_plan", input: json(#"{"items":[{"content":"A","status":"completed"},{"content":"B","status":"in_progress"},{"content":"C","status":"pending"}]}"#))
        pending.endTurn(finished: true)
        XCTAssertEqual(pending.label, "2 of 3", "a step never started stays open")

        var esc = ProgressTracker(); esc.newTurn()
        esc.apply(tool: "mcp__ccd_turn__update_plan", input: json(#"{"done":[1],"start":2}"#))
        esc.endTurn()
        XCTAssertEqual(esc.label, "1 of 2", "an interrupted reply does not check anything off")

        var todo = ProgressTracker(); todo.newTurn()
        todo.apply(tool: "TodoWrite", input: json(#"{"todos":[{"content":"A","status":"completed"},{"content":"B","status":"in_progress"}]}"#))
        todo.endTurn(finished: true)
        XCTAssertEqual(todo.label, "1 of 2", "TodoWrite lists report their own completion")
    }

    func testStopFinishesDesktopPlanInStore() {
        let st = SessionStore()
        func ev(_ name: String, _ extra: [String: Any] = [:]) -> HookEvent {
            var o: [String: Any] = ["hook_event_name": name, "session_id": "plan-s", "cwd": "/Users/demo/p"]
            for (k, v) in extra { o[k] = v }
            return HookEvent.parsePayload(o, pid: nil)!
        }
        st.apply(ev("UserPromptSubmit", ["prompt": "do it"]))
        st.apply(ev("PostToolUse", ["tool_name": "mcp__ccd_turn__update_plan", "tool_input": ["done": [1, 2], "start": 3]]))
        st.apply(ev("Stop", ["last_assistant_message": "All done."]))
        XCTAssertEqual(st.sessions["plan-s"]?.progress.label, "3 of 3")
    }

    func testTaskCreateUpdate() {
        var p = ProgressTracker()
        p.apply(tool: "TaskCreate", input: ["subject": "Run echo hi"], createdTaskId: "1")
        p.apply(tool: "TaskCreate", input: ["subject": "Say hi"], createdTaskId: "2")
        XCTAssertEqual(p.label, "0 of 2")
        p.apply(tool: "TaskUpdate", input: ["taskId": "1", "status": "in_progress"])
        XCTAssertEqual(p.current, "Run echo hi")
        p.apply(tool: "TaskUpdate", input: ["taskId": "1", "status": "completed"])
        p.apply(tool: "TaskUpdate", input: ["taskId": "2", "status": "deleted"])
        XCTAssertEqual(p.label, "1 of 1")
        XCTAssertFalse(p.apply(tool: "Bash", input: [:]))
    }

    func testStoreAppliesListToolsOnPostToolUseFromHooks() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .preToolUse, sessionId: "s", toolName: "TaskCreate", toolInput: ["subject": "A"], toolUseId: "1"))
        XCTAssertEqual(st.session("s")?.progress.total, 0)  // pre doesn't count (no id yet)
        st.apply(HookEvent(kind: .postToolUse, sessionId: "s", toolName: "TaskCreate", toolInput: ["subject": "A"], toolUseId: "1", createdTaskId: "7"))
        XCTAssertEqual(st.session("s")?.progress.items.first?.id, "7")
    }

    func testStepLabelsAndKeys() {
        XCTAssertEqual(StepLabel.label(tool: "Edit", input: ["file_path": "/a/b/Foo.swift"]), "Editing Foo.swift")
        XCTAssertEqual(StepLabel.label(tool: "mcp__ccd_session__mark_chapter", input: nil), "Using mark chapter")
        XCTAssertEqual(StepLabel.estimateKey(tool: "Bash", input: ["command": "CI=1 npm run build"]), "Bash:npm")
        XCTAssertEqual(StepLabel.estimateKey(tool: "Bash", input: ["command": "cd /x && swift build"]), "Bash:swift")
        XCTAssertEqual(StepLabel.estimateKey(tool: "Bash", input: ["command": "/usr/bin/git status"]), "Bash:git")
        XCTAssertEqual(StepLabel.estimateKey(tool: "Read", input: ["file_path": "x"]), "Read")
        // setup before the real command (a variable assignment must not become the key)
        let k = { StepLabel.estimateKey(tool: "Bash", input: ["command": $0]) }
        XCTAssertEqual(k("S=/tmp/work/scratch; cd $S && python3 run.py"), "Bash:python3")
        XCTAssertEqual(k("S=/tmp/x;cmd --flag"), "Bash:cmd")
        XCTAssertEqual(k("export FOO=1\nenv -i BAR=2 make test"), "Bash:make")
        XCTAssertEqual(k("cd /x; time nohup swift test 2>&1 | tail -5"), "Bash:swift")
        XCTAssertEqual(k("cd /x || exit 1"), "Bash:exit")
        XCTAssertEqual(k("A=1 B=2"), "Bash")
        XCTAssertEqual(k("git log --oneline | head -3"), "Bash:git")
    }
}

final class EstimateTests: XCTestCase {
    func testMedian() {
        XCTAssertEqual(EstimateHistory.median([5, 1, 3]), 3)
        XCTAssertEqual(EstimateHistory.median([4, 1, 3, 2]), 2.5)
    }

    func testNeedsMinSamplesAndKeepsLastN() {
        var h = EstimateHistory()
        h.record(key: "Bash:npm", seconds: 100)
        h.record(key: "Bash:npm", seconds: 120)
        XCTAssertNil(h.median(key: "Bash:npm"))
        XCTAssertNil(h.estimateText(key: "Bash:npm", elapsed: 0))
        h.record(key: "Bash:npm", seconds: 140)
        XCTAssertEqual(h.median(key: "Bash:npm"), 120)
        XCTAssertEqual(h.estimateText(key: "Bash:npm", elapsed: 0), "~2m left (guess)")
        XCTAssertEqual(h.estimateText(key: "Bash:npm", elapsed: 80), "~40s left (guess)")
        XCTAssertEqual(h.estimateText(key: "Bash:npm", elapsed: 500), "running long (guess)")
        for _ in 0..<30 { h.record(key: "Bash:npm", seconds: 10) }
        XCTAssertEqual(h.samples["Bash:npm"]?.count, EstimateHistory.keep)
        XCTAssertEqual(h.median(key: "Bash:npm"), 10)
        XCTAssertNil(h.estimateText(key: nil, elapsed: 0))
    }

    func testTinyStepsGetNoEstimate() {
        var h = EstimateHistory()
        for _ in 0..<5 { h.record(key: "Read", seconds: 0.1) }
        XCTAssertNil(h.estimateText(key: "Read", elapsed: 0))
    }

    func testCodableRoundTrip() throws {
        var h = EstimateHistory(); h.record(key: "k", seconds: 3)
        let back = try JSONDecoder().decode(EstimateHistory.self, from: JSONEncoder().encode(h))
        XCTAssertEqual(back, h)
    }
}

final class GhostTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 2_000_000)

    func testDeadPidRemovedLivePidKept() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "dead", pid: 111, receivedAt: t0))
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "alive", pid: 222, receivedAt: t0))
        let removed = st.expireGhosts(now: t0.addingTimeInterval(1)) { $0 == 222 }
        XCTAssertEqual(removed, ["dead"])
        XCTAssertNotNil(st.session("alive"))
    }

    func testUnknownPidExpiresAfterSilence() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .stop, sessionId: "x", receivedAt: t0))
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(29 * 60)) { _ in true }, [])
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(31 * 60)) { _ in true }, ["x"])
    }

    func testLivePidButSilentForHoursExpires() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .stop, sessionId: "x", pid: 5, receivedAt: t0))
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(5 * 3600)) { _ in true }, [])
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(7 * 3600)) { _ in true }, ["x"])
    }
}

final class TranscriptTests: XCTestCase {
    func testAssistantToolUseUserPromptAndResult() {
        let a = #"{"type":"assistant","timestamp":"2026-12-14T00:04:23.683Z","sessionId":"S","cwd":"/Users/x/Desktop","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"tu1","name":"mcp__ccd_turn__update_plan","input":{"items":[{"content":"A","status":"in_progress"},{"content":"B","status":"pending"}]}}]}}"#
        let evs = TranscriptParser.events(fromLine: Data(a.utf8))
        XCTAssertEqual(evs.count, 1)
        XCTAssertEqual(evs[0].kind, .preToolUse)
        XCTAssertEqual(evs[0].origin, .transcript)
        let st = SessionStore()
        evs.forEach { st.apply($0) }
        XCTAssertEqual(st.session("S")?.progress.label, "0 of 2")

        let u = #"{"type":"user","sessionId":"S","message":{"content":"Build me a widget"}}"#
        XCTAssertEqual(TranscriptParser.events(fromLine: Data(u.utf8)).first?.kind, .userPromptSubmit)
        let r = #"{"type":"user","sessionId":"S","message":{"content":[{"type":"tool_result","tool_use_id":"tu1"}]}}"#
        XCTAssertEqual(TranscriptParser.events(fromLine: Data(r.utf8)).first?.kind, .postToolUse)
        let end = #"{"type":"assistant","sessionId":"S","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}"#
        XCTAssertEqual(TranscriptParser.events(fromLine: Data(end.utf8)).first?.kind, .stop)
        let side = #"{"type":"assistant","isSidechain":true,"sessionId":"S","message":{"stop_reason":"end_turn","content":[]}}"#
        XCTAssertTrue(TranscriptParser.events(fromLine: Data(side.utf8)).isEmpty)
        let meta = #"{"type":"user","sessionId":"S","message":{"content":"<command-name>/clear</command-name>"}}"#
        XCTAssertTrue(TranscriptParser.events(fromLine: Data(meta.utf8)).isEmpty)
    }
}

final class AlertGateTests: XCTestCase {
    func ctx(claude: Bool = false, focus: Bool = false, full: Bool = false, suppress: Bool = false) -> AlertContext {
        AlertContext(claudeFrontmost: claude, focusOn: focus, fullScreen: full, suppressWhenClaudeFrontmost: suppress)
    }
    /// Owner request (island.log: 151 of 300 done alerts skipped with Claude full screen in front).
    func testClaudeInFrontShowsByDefault() {
        XCTAssertFalse(AlertContext(claudeFrontmost: true, focusOn: false, fullScreen: false).suppressWhenClaudeFrontmost, "default off")
        XCTAssertEqual(AlertGate.decide(ctx(claude: true)), .show)
        XCTAssertEqual(AlertGate.decide(ctx(claude: true, full: true)), .show, "Claude full screen: shown, not held")
        XCTAssertEqual(AlertGate.decide(ctx(claude: true, focus: true)), .hold, "Focus still holds")
    }
    func testOptionalClaudeRuleStillSkips() {
        XCTAssertEqual(AlertGate.decide(ctx(claude: true, suppress: true)), .skip)
        XCTAssertEqual(AlertGate.decide(ctx(claude: true, full: true, suppress: true)), .skip)
    }
    func testOtherAppShows() { XCTAssertEqual(AlertGate.decide(ctx()), .show) }
    func testFocusHolds() { XCTAssertEqual(AlertGate.decide(ctx(focus: true)), .hold) }
    func testFullScreenHolds() { XCTAssertEqual(AlertGate.decide(ctx(full: true)), .hold) }
    func testOtherFullScreenAppsStillHold() {
        XCTAssertEqual(AlertGate.decide(ctx(full: true)), .hold)
        XCTAssertTrue(ctx(full: true).quietFullScreen)
        XCTAssertFalse(ctx(claude: true, full: true).quietFullScreen)
    }
}

final class ClawdSpriteTests: XCTestCase {
    /// The three banner lines exactly as captured from `claude` 2.1.322 in a pty.
    static let banner = [" \u{2590}\u{259B}\u{2588}\u{2588}\u{2588}\u{259B}\u{2588}",
                         "\u{259D}\u{259C}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2580}",
                         " \u{259D}\u{259D}   \u{259D}\u{259D} "]

    func testBasePoseDecodesToLiteralGrid() {
        XCTAssertEqual(ClawdSprite.grid(.init()), ClawdSprite.base)
    }

    /// Independent check: decode the captured banner text cell by cell and compare the silhouette.
    func testBaseMatchesCapturedBannerShape() {
        var grid = Array(repeating: Array(repeating: Character("."), count: 18), count: 6)
        for (row, line) in Self.banner.enumerated() {
            for (col, ch) in line.enumerated() {
                let q = ClawdSprite.quads(ch)
                for (on, dx, dy) in [(q.0, 0, 0), (q.1, 1, 0), (q.2, 0, 1), (q.3, 1, 1)] where on {
                    grid[row * 2 + dy][col * 2 + dx] = "O"
                }
            }
        }
        let silhouette = ClawdSprite.base.map { String($0.map { $0 == "." ? "." : ($0 == "E" ? "." : "O") }) }
        XCTAssertEqual(grid.map { String($0) }, silhouette)
    }

    func testAnimationsKeepSilhouetteSize() {
        for m in [ClawdSprite.Mood.working, .waving, .hop, .sleepy] {
            for f in ClawdSprite.frames(m) {
                let g = ClawdSprite.grid(f.pose)
                XCTAssertEqual(g.count, 6); XCTAssertTrue(g.allSatisfy { $0.count == 18 })
                XCTAssertTrue((-1...1).contains(f.dy))
                XCTAssertEqual(ClawdSprite.pixels(f).count, g.joined().filter { $0 != "." }.count, "nothing clipped")
            }
        }
        XCTAssertTrue(ClawdSprite.grid(.init(eyes: "closed")).joined().contains("L"))
    }
}


final class Round1RegressionTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 3_000_000)

    // FAIL 2: huge update_plan indices must not allocate placeholders.
    func testUpdatePlanHugeIndicesAreClamped() {
        var p = ProgressTracker()
        let start = Date()
        p.apply(tool: "mcp__ccd_turn__update_plan", input: ["done": [100_000_000], "start": 100_000_001])
        XCTAssertLessThanOrEqual(p.total, ProgressTracker.maxPlaceholders)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        var known = ProgressTracker()
        known.apply(tool: "TodoWrite", input: ["todos": [["content": "A", "status": "pending"], ["content": "B", "status": "pending"]]])
        known.apply(tool: "mcp__ccd_turn__update_plan", input: ["done": [1, 999], "start": 5000])
        XCTAssertEqual(known.label, "1 of 2")   // known list never grows; out-of-range ignored
        XCTAssertNil(known.current)
    }

    // FAIL 3: ended sessions must not be resurrected by fallbacks replaying old lines.
    func testTombstoneBlocksTranscriptReplayButAllowsNewActivity() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "s", pid: 7, receivedAt: t0))
        st.apply(HookEvent(kind: .sessionEnd, sessionId: "s", receivedAt: t0.addingTimeInterval(10)))
        XCTAssertNil(st.session("s"))
        // replayed transcript line from before the end
        XCTAssertEqual(st.apply(HookEvent(kind: .stop, sessionId: "s", receivedAt: t0.addingTimeInterval(5), origin: .transcript)), [])
        XCTAssertNil(st.session("s"))
        // registry entry not updated since the end
        st.applyRegistry([RegistryEntry(pid: 7, sessionId: "s", status: "busy", updatedAt: t0.addingTimeInterval(9))], now: t0.addingTimeInterval(11))
        XCTAssertNil(st.session("s"))
        // genuinely new transcript activity after the end is adopted
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "s", receivedAt: t0.addingTimeInterval(20), origin: .transcript))
        XCTAssertNotNil(st.session("s"))
        XCTAssertNil(st.ended["s"])
    }

    func testTombstonesAreBounded() {
        let st = SessionStore()
        for i in 0..<(SessionStore.maxTombstones + 50) {
            st.apply(HookEvent(kind: .sessionEnd, sessionId: "e\(i)", receivedAt: t0.addingTimeInterval(Double(i))))
        }
        XCTAssertEqual(st.ended.count, SessionStore.maxTombstones)
        XCTAssertNil(st.ended["e0"])   // oldest dropped
    }

    func testFallbackSessionMissingFromRegistryExpires() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "t", receivedAt: t0, origin: .transcript))
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "h", receivedAt: t0))   // hook session: exempt
        st.applyRegistry([], now: t0)
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(60)) { _ in true }, [])        // grace
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(130)) { _ in true }, ["t"])
        XCTAssertNotNil(st.session("h"))
    }

    // FAIL 1 (app side): spool files, incl. payloads the hook cut at 8 MB.
    func testSpoolFileParsing() {
        let ok = Data(#"{"session_id":"a","hook_event_name":"Stop","cwd":"/x"}"#.utf8)
        let e = HookEvent.parseSpooled(ok, fileName: "ev-4242-99.json")!
        XCTAssertEqual(e.kind, .stop); XCTAssertEqual(e.pid, 4242)
        let cut = Data((#"{"session_id":"big","transcript_path":"/t.jsonl","cwd":"/p/Big","hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/x","session_id":"NOT-THIS"},"tool_response":{"content":""# + String(repeating: "x", count: 100_000)).utf8)
        let s = HookEvent.parseSpooled(cut, fileName: "ev-1-2-3.json")!
        XCTAssertEqual(s.sessionId, "big"); XCTAssertEqual(s.kind, .postToolUse)
        XCTAssertEqual(s.toolName, "Read"); XCTAssertEqual(s.cwd, "/p/Big")
        XCTAssertNil(s.pid)   // pid 1 is not a Claude process
        XCTAssertNil(HookEvent.parseSpooled(Data([0xff, 0x00, 0x13]), fileName: "ev-5-6-7.json"))
        XCTAssertNil(HookEvent.parseSpooled(Data(), fileName: "ev-5-6-7.json"))
        let esc = HookEvent.parseSpooled(Data(#"{"session_id":"q\"x","hook_event_name":"Stop","tool_input":{"#.utf8), fileName: "ev-9-9-9.json")
        XCTAssertEqual(esc?.sessionId, "q\"x")
    }
}

final class WingLayoutTests: XCTestCase {
    // Notch of this MacBook: 763...948 (points).
    func testEmptyMenuBarGetsFullWings() {
        XCTAssertEqual(WingLayout.compute(notchMinX: 763, notchMaxX: 948, obstacles: []),
                       WingLayout(left: WingLayout.maxLeft, right: WingLayout.maxRight, chin: false))
    }
    func testStatusItemsCloseToNotchForceChin() {
        // real layout seen on this Mac: first visible status item at x=968
        let l = WingLayout.compute(notchMinX: 763, notchMaxX: 948, obstacles: [968...1006, 1006...1046])
        XCTAssertEqual(l, WingLayout(left: 0, right: 0, chin: true))
    }
    func testWingShrinksToFitButNeverOverlaps() {
        let l = WingLayout.compute(notchMinX: 763, notchMaxX: 948, obstacles: [975...1000, 600...730])
        XCTAssertFalse(l.chin)
        XCTAssertEqual(l.right, 23)                 // 975 - 948 - 4
        XCTAssertLessThanOrEqual(948 + l.right, 975 - WingLayout.gap)
        XCTAssertEqual(l.left, WingLayout.maxLeft)  // menus end at 730: 763-730-4 = 29 >= 26
    }
    func testAppMenusReachingNotchForceChin() {
        XCTAssertTrue(WingLayout.compute(notchMinX: 763, notchMaxX: 948, obstacles: [700...755]).chin)
    }
    func testItemsHiddenBehindNotchIgnored() {
        XCTAssertFalse(WingLayout.compute(notchMinX: 763, notchMaxX: 948, obstacles: [800...840]).chin)
    }
    func testNoNotchCentreSpan() {
        XCTAssertTrue(WingLayout.compute(notchMinX: 700, notchMaxX: 700, obstacles: [650...760]).chin)
    }
}

final class DeepLinkTests: XCTestCase {
    func testDesktopSessionLink() {
        XCTAssertEqual(DeepLink.desktopSession("local_6c36cd68-c0c1-4381-b9e2-a93da4be2b3c")?.absoluteString,
                       "claude://code/continue?session=local_6c36cd68-c0c1-4381-b9e2-a93da4be2b3c&source=claude_island")
        XCTAssertNil(DeepLink.desktopSession(nil))
        XCTAssertNil(DeepLink.desktopSession("cse_abc"))
        XCTAssertNil(DeepLink.desktopSession("local_"))
        XCTAssertNil(DeepLink.desktopSession("local_a&b=c"))
        XCTAssertNil(DeepLink.desktopSession("local_" + String(repeating: "a", count: 65)))
    }
}

final class GateTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 4_000_000)

    func testAcceptsRules() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "h", receivedAt: t0))
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "t", receivedAt: t0, origin: .transcript))
        XCTAssertTrue(st.accepts(sessionId: "h", origin: .hook, at: t0))
        XCTAssertFalse(st.accepts(sessionId: "h", origin: .transcript, at: t0))   // hooks win
        XCTAssertTrue(st.accepts(sessionId: "h", origin: .registry, at: t0))      // metadata still attaches
        XCTAssertTrue(st.accepts(sessionId: "t", origin: .transcript, at: t0))
        st.apply(HookEvent(kind: .sessionEnd, sessionId: "t", receivedAt: t0.addingTimeInterval(10)))
        XCTAssertFalse(st.accepts(sessionId: "t", origin: .transcript, at: t0.addingTimeInterval(10)))
        XCTAssertFalse(st.accepts(sessionId: "t", origin: .registry, at: nil))
        XCTAssertTrue(st.accepts(sessionId: "t", origin: .transcript, at: t0.addingTimeInterval(11)))
        XCTAssertTrue(st.accepts(sessionId: "t", origin: .hook, at: t0))
    }

    func testTranscriptSkipMirrorsGate() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "h", receivedAt: t0))
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "t", receivedAt: t0, origin: .transcript))
        st.apply(HookEvent(kind: .sessionEnd, sessionId: "e", receivedAt: t0.addingTimeInterval(5)))
        XCTAssertEqual(st.transcriptSkip, ["h": .distantFuture, "e": t0.addingTimeInterval(5)])
    }

    func testGhostExpiryTombstones() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "g", pid: 42, receivedAt: t0, origin: .transcript))
        XCTAssertEqual(st.expireGhosts(now: t0.addingTimeInterval(60)) { _ in false }, ["g"])
        // a replayed transcript line from before the expiry does not bring it back
        st.apply(HookEvent(kind: .stop, sessionId: "g", receivedAt: t0.addingTimeInterval(30), origin: .transcript))
        XCTAssertNil(st.session("g"))
        XCTAssertNotNil(st.ended["g"])
    }

    func testStepKeyFollowsTheRunningTool() {
        let st = SessionStore()
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "s", receivedAt: t0))
        XCTAssertNil(st.session("s")?.stepKey)
        st.apply(HookEvent(kind: .preToolUse, sessionId: "s", toolName: "Bash", toolInput: ["command": "npm test"], toolUseId: "1", receivedAt: t0))
        XCTAssertEqual(st.session("s")?.stepKey, "Bash:npm")
        st.apply(HookEvent(kind: .preToolUse, sessionId: "s", toolName: "TodoWrite", toolInput: ["todos": []], toolUseId: "2", receivedAt: t0))
        XCTAssertNil(st.session("s")?.stepKey)   // list tools have no estimate
        st.apply(HookEvent(kind: .preToolUse, sessionId: "s", toolName: "Read", toolUseId: "3", receivedAt: t0))
        st.apply(HookEvent(kind: .postToolUse, sessionId: "s", toolName: "Read", toolUseId: "3", receivedAt: t0))
        XCTAssertEqual(st.session("s")?.stepKey, "Bash:npm")   // the Bash call is still running
        st.apply(HookEvent(kind: .postToolUse, sessionId: "s", toolName: "Bash", toolUseId: "1", receivedAt: t0))
        XCTAssertNil(st.session("s")?.stepKey)   // back to thinking
        st.apply(HookEvent(kind: .preToolUse, sessionId: "s", toolName: "Read", toolUseId: "4", receivedAt: t0))
        st.apply(HookEvent(kind: .permissionRequest, sessionId: "s", toolName: "Read", receivedAt: t0))
        XCTAssertEqual(st.session("s")?.stepKey, "Read")   // waiting on you keeps the step
        st.apply(HookEvent(kind: .stop, sessionId: "s", receivedAt: t0))
        XCTAssertNil(st.session("s")?.stepKey)
    }

    func testClock() {
        XCTAssertEqual(EstimateHistory.clock(-3), "0:00")
        XCTAssertEqual(EstimateHistory.clock(42), "0:42")
        XCTAssertEqual(EstimateHistory.clock(725), "12:05")
        XCTAssertEqual(EstimateHistory.clock(3729), "1:02:09")
    }

    func testSalvageRegexCoversEveryKey() {
        for k in HookEvent.salvageKeys {
            let got = HookEvent.salvage(Data("{\"\(k)\":\"v\",".utf8))
            XCTAssertEqual(got[k] as? String, "v", k)
        }
    }
}

final class HoverTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 5_000_000)
    func at(_ ms: Double) -> Date { t0.addingTimeInterval(ms / 1000) }
    func s(_ x: Double = 100, inTrigger: Bool = true, inOpen: Bool = false, down: Bool = false,
           sessions: Bool = true, hidden: Bool = false) -> HoverMachine.Sample {
        .init(x: x, y: 10, inTrigger: inTrigger, inOpenArea: inOpen, buttonDown: down, hasSessions: sessions, menuBarHidden: hidden)
    }

    func testDwellThenOpen() {
        var m = HoverMachine()
        XCTAssertNil(m.mouse(s(), at: at(0)))
        XCTAssertEqual(m.deadline, at(130))
        XCTAssertNil(m.mouse(s(101), at: at(60)))      // still dwelling, deadline unchanged
        XCTAssertNil(m.tick(at: at(100)))
        XCTAssertEqual(m.tick(at: at(130)), .open)
        XCTAssertTrue(m.isOpen)
    }

    func testPassingThroughDoesNotOpen() {
        var m = HoverMachine()
        _ = m.mouse(s(), at: at(0))
        XCTAssertNil(m.mouse(s(inTrigger: false), at: at(50)))   // left before the dwell
        XCTAssertNil(m.deadline)
        XCTAssertNil(m.tick(at: at(500)))
        XCTAssertFalse(m.isOpen)
    }

    func testLeaveDelayAndReturn() {
        var m = HoverMachine()
        _ = m.mouse(s(), at: at(0)); _ = m.tick(at: at(130))
        XCTAssertNil(m.mouse(s(inTrigger: false, inOpen: false), at: at(1000)))
        XCTAssertEqual(m.deadline, at(1350))
        XCTAssertNil(m.mouse(s(inOpen: true), at: at(1200)))     // came back: cancelled
        XCTAssertNil(m.tick(at: at(1400)))
        XCTAssertTrue(m.isOpen)
        _ = m.mouse(s(inTrigger: false), at: at(2000))
        XCTAssertNil(m.tick(at: at(2300)))
        XCTAssertEqual(m.tick(at: at(2350)), .close)
        XCTAssertFalse(m.isOpen)
    }

    func testPinnedStaysOpenUntilDismissed() {
        var m = HoverMachine()
        XCTAssertEqual(m.click(), .open)
        XCTAssertTrue(m.pinned)
        XCTAssertNil(m.mouse(s(inTrigger: false), at: at(0)))
        XCTAssertNil(m.tick(at: at(5000)))
        XCTAssertTrue(m.isOpen)
        XCTAssertEqual(m.dismiss(), .close)
        XCTAssertNil(m.dismiss())
        // hover-open then click pins, second click closes
        _ = m.mouse(s(), at: at(6000)); _ = m.tick(at: at(6130))
        XCTAssertNil(m.click())
        XCTAssertTrue(m.pinned)
        XCTAssertEqual(m.click(), .close)
    }

    func testMouseDownSuppressesHover() {
        var m = HoverMachine()
        XCTAssertNil(m.mouse(s(down: true), at: at(0)))
        XCTAssertNil(m.deadline)
        _ = m.mouse(s(), at: at(10))
        XCTAssertNil(m.mouse(s(down: true), at: at(100)))   // pressed mid-dwell: cancelled
        XCTAssertNil(m.tick(at: at(200)))
        XCTAssertFalse(m.isOpen)
    }

    func testZeroSessionsOnlyOpensOnClick() {
        var m = HoverMachine()
        XCTAssertNil(m.mouse(s(sessions: false), at: at(0)))
        XCTAssertNil(m.tick(at: at(1000)))
        XCTAssertFalse(m.isOpen)
        XCTAssertEqual(m.click(), .open)
    }

    func testHiddenMenuBarNeedsStillCursor() {
        var m = HoverMachine()
        _ = m.mouse(s(100, hidden: true), at: at(0))
        XCTAssertEqual(m.deadline, at(350))
        _ = m.mouse(s(120, hidden: true), at: at(200))   // moving: restarts
        XCTAssertNil(m.tick(at: at(350)))
        _ = m.mouse(s(122, hidden: true), at: at(300))   // within the still radius
        XCTAssertEqual(m.tick(at: at(550)), .open)
    }
}

final class StatusDotTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 6_000_000)
    func sess(_ id: String, _ st: SessionState, ago: TimeInterval = 10) -> Session {
        var s = Session(id: id, now: now.addingTimeInterval(-ago))
        s.state = st
        return s
    }

    func testOrderingAndOverflow() {
        let ss = [sess("a", .idle), sess("b", .working), sess("c", .needsYou), sess("d", .done),
                  sess("e", .working), sess("f", .idle)]
        let r = StatusDots.layout(ss, width: 34, seenAt: nil, now: now)
        // 34pt: 3 dots + "+N" = 45, 2 dots + "+N" = 35, 1 dot + "+N" = 6+4+15 = 25 fits
        XCTAssertEqual(r.dots.map(\.state), [.needsYou])
        XCTAssertEqual(r.overflow, 5)
        let wide = StatusDots.layout(ss, width: 60, seenAt: nil, now: now)
        XCTAssertEqual(wide.dots.map(\.state), [.needsYou, .done, .working, .working])   // needs-you first
        XCTAssertEqual(wide.overflow, 2)
    }

    func testFitsWithoutOverflow() {
        let ss = [sess("a", .working), sess("b", .done), sess("c", .idle)]
        let r = StatusDots.layout(ss, width: 34, seenAt: nil, now: now)   // 3*6+2*4 = 26
        XCTAssertEqual(r.dots.map(\.state), [.done, .working, .idle])
        XCTAssertEqual(r.overflow, 0)
        XCTAssertTrue(StatusDots.layout([], width: 34, seenAt: nil, now: now).dots.isEmpty)
    }

    func testNarrowShowsMostImportantOnly() {
        let ss = [sess("a", .done), sess("b", .needsYou)]
        let r = StatusDots.layout(ss, width: 10, seenAt: nil, now: now)
        XCTAssertEqual(r.dots.map(\.state), [.needsYou])
        XCTAssertEqual(r.overflow, 0)
    }

    func testDoneFadesWhenSeenOrOld() {
        let fresh = StatusDots.layout([sess("a", .done, ago: 30)], width: 34, seenAt: nil, now: now)
        XCTAssertTrue(fresh.dots[0].fresh)
        let old = StatusDots.layout([sess("a", .done, ago: 300)], width: 34, seenAt: nil, now: now)
        XCTAssertFalse(old.dots[0].fresh)
        let seen = StatusDots.layout([sess("a", .done, ago: 30)], width: 34, seenAt: now.addingTimeInterval(-5), now: now)
        XCTAssertFalse(seen.dots[0].fresh)
        XCTAssertTrue(StatusDots.layout([sess("a", .working, ago: 999)], width: 34, seenAt: now, now: now).dots[0].fresh)
    }

    func testAccessibilityLabel() {
        XCTAssertEqual(StatusDots.accessibilityLabel([sess("a", .needsYou), sess("b", .working), sess("c", .idle)]),
                       "3 sessions, 1 needs you, 1 working")
        XCTAssertEqual(StatusDots.accessibilityLabel([sess("a", .done)]), "1 session, 1 finished")
    }
}

final class QuickKeyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func s(_ id: String, _ st: SessionState, since: TimeInterval) -> Session {
        var x = Session(id: id, now: t0); x.state = st; x.stateSince = t0.addingTimeInterval(since); return x
    }

    func testLongestWaitingFirstThenCyclesWithinWindow() {
        let list = [s("new", .needsYou, since: 50), s("w", .working, since: 0), s("old", .needsYou, since: 10), s("mid", .needsYou, since: 30)]
        var q = QuickCycle()
        let now = t0.addingTimeInterval(100)
        XCTAssertEqual(q.next(list, now: now), "old")
        XCTAssertEqual(q.next(list, now: now.addingTimeInterval(1)), "mid")
        XCTAssertEqual(q.next(list, now: now.addingTimeInterval(2)), "new")
        XCTAssertEqual(q.next(list, now: now.addingTimeInterval(2.5)), "old")      // wraps
        XCTAssertEqual(q.next(list, now: now.addingTimeInterval(10)), "old")       // window over: start again
    }

    func testResolvedSessionRestartsAndNothingNeedsYou() {
        var q = QuickCycle()
        let now = t0.addingTimeInterval(100)
        XCTAssertEqual(q.next([s("a", .needsYou, since: 1), s("b", .needsYou, since: 2)], now: now), "a")
        XCTAssertEqual(q.next([s("b", .needsYou, since: 2), s("c", .needsYou, since: 3)], now: now.addingTimeInterval(1)), "b")
        XCTAssertNil(q.next([s("b", .done, since: 2)], now: now.addingTimeInterval(1.5)))
        XCTAssertNil(q.lastId)
    }
}

final class LastMessageTests: XCTestCase {
    func line(_ type: String, _ content: String, sidechain: Bool = false, ts: String = "2026-12-13T10:00:00.000Z") -> String {
        #"{"type":"\#(type)","isSidechain":\#(sidechain),"timestamp":"\#(ts)","sessionId":"s","message":{"role":"\#(type)","content":\#(content)}}"#
    }
    func last(_ lines: [String], mid: Bool = false) -> String? {
        LastMessage.lastAssistantText(in: Data(lines.joined(separator: "\n").utf8), startsMidLine: mid)?.text
    }

    func testMultiBlockAndToolUseOnlyLastTurn() {
        let a = line("assistant", #"[{"type":"text","text":"First part."},{"type":"text","text":"Second part."}]"#)
        let tool = line("assistant", #"[{"type":"tool_use","id":"t1","name":"Bash","input":{}}]"#)
        let result = line("user", #"[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]"#)
        XCTAssertEqual(last([a]), "First part.\nSecond part.")
        XCTAssertEqual(last([a, tool, result]), "First part.\nSecond part.")   // tool-use-only last turn -> previous text
        let side = line("assistant", #"[{"type":"text","text":"subagent says"}]"#, sidechain: true)
        XCTAssertEqual(last([a, side]), "First part.\nSecond part.")
        XCTAssertEqual(last([line("assistant", #""plain string content""#)]), "plain string content")
    }

    func testMalformedLinesAreSkipped() {
        let a = line("assistant", #"[{"type":"text","text":"Good."}]"#)
        XCTAssertEqual(last([a, "{not json", "", #"{"type":"assistant"}"#, "[1,2]"]), "Good.")
        XCTAssertNil(last(["garbage", "{}"]))
    }

    func testTailBoundaryMidLine() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("t.jsonl")
        // A huge assistant line that straddles the 256 KB tail boundary, then a small real one.
        let big = line("assistant", #"[{"type":"text","text":"\#(String(repeating: "x", count: 400_000))"}]"#)
        let small = line("assistant", #"[{"type":"text","text":"Final answer."}]"#)
        try Data((big + "\n" + small + "\n").utf8).write(to: f)
        XCTAssertEqual(LastMessage.read(path: f.path)?.text, "Final answer.")
        // Only the cut line in the last 256 KB: reads further back (bounded) and finds it whole.
        try Data((big + "\n").utf8).write(to: f)
        XCTAssertEqual(LastMessage.read(path: f.path)?.text.count, LastMessage.keepChars)
        // A line bigger than the 2 MB bound: nothing (never a parse of half a line).
        let huge = line("assistant", #"[{"type":"text","text":"\#(String(repeating: "y", count: 2_200_000))"}]"#)
        try Data((huge + "\n").utf8).write(to: f)
        XCTAssertNil(LastMessage.read(path: f.path))
        // Under the limit: the first line is whole and is read.
        try Data((small + "\n").utf8).write(to: f)
        XCTAssertEqual(LastMessage.read(path: f.path)?.text, "Final answer.")
        XCTAssertNotNil(LastMessage.read(path: f.path)?.at)
    }

    func testMarkdownStripping() {
        let md = "## Summary\n\n**Fixed** the `parser` bug in [Spool.swift](Sources/Spool.swift).\n- one\n1. two\n```swift\nlet x = 1\n```\n> quoted\n| a | b |\n|---|---|"
        XCTAssertEqual(LastMessage.stripMarkdown(md), "Summary\nFixed the parser bug in Spool.swift.\none\ntwo\nlet x = 1\nquoted\na   b")
    }

    func testSummaryFirstSentenceTruncationAndFallback() {
        XCTAssertEqual(LastMessage.summary(lastMessage: "**Done.** Built v1.2 and ran tests.", stepLabel: nil), "Done.")
        XCTAssertEqual(LastMessage.summary(lastMessage: "Updated v1.2 config files! Then more.", stepLabel: nil), "Updated v1.2 config files!")
        XCTAssertEqual(LastMessage.summary(lastMessage: "\n\n# Title line\nBody", stepLabel: nil), "Title line")
        let long = String(repeating: "word ", count: 30)
        let s = LastMessage.summary(lastMessage: long, stepLabel: nil)
        XCTAssertEqual(s.count, 70); XCTAssertTrue(s.hasSuffix("\u{2026}"))
        XCTAssertEqual(LastMessage.summary(lastMessage: nil, stepLabel: "Running swift test"), "Finished \u{00B7} Running swift test")
        XCTAssertEqual(LastMessage.summary(lastMessage: "  ", stepLabel: "Thinking\u{2026}"), "Finished")
        XCTAssertEqual(LastMessage.summary(lastMessage: nil, stepLabel: nil), "Finished")
        XCTAssertEqual(LastMessage.preview(String(repeating: "a", count: 500), lines: 4, width: 50).count, 200)
    }

    func testStopPayloadAndQuestionFlowIntoSession() {
        let store = SessionStore()
        let t = Date()
        store.apply(HookEvent.parsePayload(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "hi"], pid: nil, receivedAt: t)!)
        store.apply(HookEvent.parsePayload(["session_id": "s", "hook_event_name": "PreToolUse", "tool_name": "Bash",
                                            "tool_input": ["command": "swift test"]], pid: nil, receivedAt: t)!)
        store.apply(HookEvent.parsePayload(["session_id": "s", "hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion",
                                            "tool_input": ["questions": [["question": "Ship it now?"]]]], pid: nil, receivedAt: t)!)
        XCTAssertEqual(store.session("s")?.question, "Ship it now?")
        store.apply(HookEvent.parsePayload(["session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "AskUserQuestion"], pid: nil, receivedAt: t)!)
        XCTAssertNil(store.session("s")?.question)
        store.apply(HookEvent.parsePayload(["session_id": "s", "hook_event_name": "Stop",
                                            "last_assistant_message": "All **green**. Details follow."], pid: nil, receivedAt: t)!)
        let s = store.session("s")!
        XCTAssertEqual(s.state, .done)
        XCTAssertEqual(LastMessage.summary(lastMessage: s.lastMessage, stepLabel: s.lastStep), "All green.")
        store.apply(HookEvent.parsePayload(["session_id": "s", "hook_event_name": "UserPromptSubmit", "prompt": "more"], pid: nil, receivedAt: t)!)
        XCTAssertNil(store.session("s")?.lastMessage)
    }
}

final class CelebrationTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 2_000_000)
    func s(_ id: String, _ st: SessionState, since: TimeInterval) -> Session {
        var x = Session(id: id, now: t0); x.state = st; x.stateSince = t0.addingTimeInterval(since); return x
    }

    func testTwoSessionsFireOnceThenRearm() {
        var c = CelebrationTracker()
        XCTAssertFalse(c.update([s("a", .working, since: 0), s("b", .working, since: 5)], now: t0.addingTimeInterval(10)))
        XCTAssertFalse(c.update([s("a", .done, since: 20), s("b", .working, since: 5)], now: t0.addingTimeInterval(20)))
        XCTAssertTrue(c.update([s("a", .done, since: 20), s("b", .done, since: 30)], now: t0.addingTimeInterval(30)))
        XCTAssertFalse(c.update([s("a", .done, since: 20), s("b", .done, since: 30)], now: t0.addingTimeInterval(31)))   // once
        // Re-arms only when something works again.
        XCTAssertFalse(c.update([s("a", .working, since: 40), s("b", .done, since: 30)], now: t0.addingTimeInterval(40)))
        XCTAssertTrue(c.armed)
        XCTAssertTrue(c.update([s("a", .done, since: 50), s("b", .done, since: 30)], now: t0.addingTimeInterval(50)))   // b active < 10 min ago
    }

    func testOneShortTaskDoesNotFireButLongOneDoes() {
        var c = CelebrationTracker()
        _ = c.update([s("a", .working, since: 0)], now: t0)
        XCTAssertFalse(c.update([s("a", .done, since: 60)], now: t0.addingTimeInterval(60)))
        XCTAssertFalse(c.armed)
        _ = c.update([s("a", .working, since: 100)], now: t0.addingTimeInterval(100))
        _ = c.update([s("a", .needsYou, since: 150)], now: t0.addingTimeInterval(150))   // needs-you keeps the stretch
        _ = c.update([s("a", .working, since: 170)], now: t0.addingTimeInterval(170))
        XCTAssertTrue(c.update([s("a", .done, since: 230)], now: t0.addingTimeInterval(230)))   // 130 s stretch
    }

    func testStaleSecondSessionDoesNotCount() {
        var c = CelebrationTracker()
        _ = c.update([s("a", .working, since: 0), s("b", .working, since: 0)], now: t0)
        _ = c.update([s("a", .done, since: 10), s("b", .working, since: 0)], now: t0.addingTimeInterval(10))
        // b keeps going quietly for 30 s then stops; celebration check 15 min after a stopped
        XCTAssertTrue(c.update([s("a", .done, since: 10), s("b", .done, since: 40)], now: t0.addingTimeInterval(40)))
        var d = CelebrationTracker()
        _ = d.update([s("a", .working, since: 0)], now: t0)
        _ = d.update([s("a", .done, since: 30), s("b", .working, since: 700)], now: t0.addingTimeInterval(700))
        // a's 30 s stretch ended > 10 min before b finished: only one recent session, short
        XCTAssertFalse(d.update([s("a", .done, since: 30), s("b", .done, since: 760)], now: t0.addingTimeInterval(760)))
    }

    func testIdleOnlyOrEmptyNeverFires() {
        var c = CelebrationTracker()
        XCTAssertFalse(c.update([], now: t0))
        XCTAssertFalse(c.update([s("a", .idle, since: 0)], now: t0))
        XCTAssertFalse(c.update([s("a", .done, since: 0)], now: t0))   // never armed
    }
}

final class MuteTests: XCTestCase {
    func cal(_ tz: String) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; return c }
    func date(_ s: String, _ tz: String) -> Date {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: tz); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)!
    }
    func local(_ d: Date, _ tz: String) -> String {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: tz); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.string(from: d)
    }

    func testOneHourAndNextEight() {
        let tz = "America/New_York", c = cal(tz)
        let now = date("2026-12-13 22:30", tz)
        XCTAssertEqual(Mute.until(.oneHour, now: now, calendar: c).timeIntervalSince(now), 3600)
        XCTAssertEqual(local(Mute.until(.untilTomorrow, now: now, calendar: c), tz), "2026-12-14 08:00")
        XCTAssertEqual(local(Mute.until(.untilTomorrow, now: date("2026-12-14 00:10", tz), calendar: c), tz), "2026-12-14 08:00")
        XCTAssertEqual(local(Mute.until(.untilTomorrow, now: date("2026-12-14 07:59", tz), calendar: c), tz), "2026-12-14 08:00")
        XCTAssertEqual(local(Mute.until(.untilTomorrow, now: date("2026-12-14 08:00", tz), calendar: c), tz), "2026-12-15 08:00")
    }

    func testAcrossDSTChanges() {
        let tz = "America/New_York", c = cal(tz)
        // Spring forward (2026-03-08 02:00 -> 03:00): 23:00 -> 08:00 is 8 real hours.
        let spring = date("2026-03-07 23:00", tz)
        let s = Mute.until(.untilTomorrow, now: spring, calendar: c)
        XCTAssertEqual(local(s, tz), "2026-03-08 08:00")
        XCTAssertEqual(s.timeIntervalSince(spring), 8 * 3600)
        // Fall back (2026-11-01 02:00 -> 01:00): 23:00 -> 08:00 is 10 real hours.
        let fall = date("2026-10-31 23:00", tz)
        let f = Mute.until(.untilTomorrow, now: fall, calendar: c)
        XCTAssertEqual(local(f, tz), "2026-11-01 08:00")
        XCTAssertEqual(f.timeIntervalSince(fall), 10 * 3600)
    }

    func testPersistenceAndExpiry() {
        let d = UserDefaults(suiteName: "island-mute-test-\(UUID().uuidString)")!
        let now = Date(timeIntervalSince1970: 3_000_000)
        XCTAssertNil(Mute.load(d, now: now))
        Mute.save(now.addingTimeInterval(3600), d)
        XCTAssertEqual(Mute.load(d, now: now.addingTimeInterval(10)), now.addingTimeInterval(3600))   // survives a "relaunch"
        XCTAssertNil(Mute.load(d, now: now.addingTimeInterval(3600)))                                 // expired
        XCTAssertEqual(d.double(forKey: Mute.defaultsKey), 0)                                         // and cleared
        Mute.save(now.addingTimeInterval(60), d); Mute.save(nil, d)
        XCTAssertNil(Mute.load(d, now: now))
    }
}

final class AuditNitTests: XCTestCase {
    func testToggleClosesHoverOpenedAndPinned() {
        var m = HoverMachine()
        let t = Date(timeIntervalSince1970: 0)
        let s = HoverMachine.Sample(x: 0, y: 0, inTrigger: true, inOpenArea: true, buttonDown: false, hasSessions: true, menuBarHidden: false)
        _ = m.mouse(s, at: t)
        XCTAssertEqual(m.tick(at: t.addingTimeInterval(0.2)), .open)
        XCTAssertFalse(m.pinned)
        XCTAssertEqual(m.toggle(), .close)          // hover-opened: closes (click would pin)
        XCTAssertFalse(m.isOpen)
        XCTAssertEqual(m.toggle(), .open)           // closed: opens pinned
        XCTAssertTrue(m.pinned)
        XCTAssertEqual(m.toggle(), .close)
    }

    func testNeedsYouDotPulsesOnlyForItsBudget() {
        let now = Date(timeIntervalSince1970: 10_000)
        func s(_ st: SessionState, ago: TimeInterval) -> Session {
            var x = Session(id: UUID().uuidString, now: now); x.state = st; x.stateSince = now.addingTimeInterval(-ago); return x
        }
        XCTAssertTrue(StatusDots.layout([s(.needsYou, ago: 30)], width: 60, seenAt: nil, now: now).dots[0].animating)
        XCTAssertFalse(StatusDots.layout([s(.needsYou, ago: 61)], width: 60, seenAt: nil, now: now).dots[0].animating)
        XCTAssertFalse(StatusDots.layout([s(.working, ago: 5)], width: 60, seenAt: nil, now: now).dots[0].animating)   // steady orange
        XCTAssertFalse(StatusDots.layout([s(.working, ago: 36_000)], width: 60, seenAt: nil, now: now).dots[0].animating)   // 10 h: still steady
        let r = StatusDots.layout([s(.needsYou, ago: 8 * 3600), s(.done, ago: 5), s(.idle, ago: 5)], width: 60, seenAt: nil, now: now)
        XCTAssertFalse(r.dots.contains { $0.animating })   // waiting overnight: nothing redraws
    }

    func testMuteTitleNamesTheRealEnd() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let f = DateFormatter(); f.timeZone = c.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        let en = Locale(identifier: "en_US")
        let early = f.date(from: "2026-12-14 06:30")!, late = f.date(from: "2026-12-14 21:00")!
        let t1 = Mute.title(.untilTomorrow, now: early, calendar: c, locale: en)
        XCTAssertTrue(t1.hasPrefix("Mute Until 8:00"), t1)          // ends this morning
        XCTAssertFalse(t1.contains("Tomorrow"))
        let t2 = Mute.title(.untilTomorrow, now: late, calendar: c, locale: en)
        XCTAssertTrue(t2.hasPrefix("Mute Until Tomorrow 8:00"), t2)
        XCTAssertEqual(Mute.title(.oneHour, now: late), "Mute for 1 Hour")
        XCTAssertEqual(Mute.title(nil, now: late), "Unmute")
    }
}

final class ProgressDotTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 50_000)
    func todos(_ done: Int, _ total: Int) -> JSONObject {
        ["todos": (0..<total).map { ["content": "t\($0)", "status": $0 < done ? "completed" : "pending"] as JSONObject }]
    }
    func ev(_ k: EventKind, _ dt: TimeInterval, tool: String? = nil, input: JSONObject? = nil, created: String? = nil) -> HookEvent {
        var e = HookEvent(kind: k, sessionId: "s", receivedAt: t0.addingTimeInterval(dt))
        e.toolName = tool; e.toolInput = input; e.toolUseId = tool.map { "\($0)-\(dt)" }; e.createdTaskId = created
        return e
    }
    func post(_ st: SessionStore, _ dt: TimeInterval, _ tool: String, _ input: JSONObject, created: String? = nil) {
        st.apply(ev(.preToolUse, dt, tool: tool, input: input))
        st.apply(ev(.postToolUse, dt, tool: tool, input: input, created: created))
    }
    func dot(_ st: SessionStore, _ dt: TimeInterval) -> StatusDot {
        StatusDots.layout([st.session("s")!], width: 60, seenAt: nil, now: t0.addingTimeInterval(dt)).dots[0]
    }
    func frac(_ d: StatusDot) -> String? { d.progress.map { "\($0.done)/\($0.total)" } }

    /// The auditor's probe (cross-turn accumulation of TaskCreate lists), as assertions.
    func testTaskToolsCountOnlyThisTurn() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        post(st, 1, "TaskCreate", ["subject": "a"], created: "1")
        XCTAssertEqual(frac(dot(st, 1.5)), "0/1")
        XCTAssertEqual(dot(st, 1.5).progress?.tone, .working)
        XCTAssertEqual(dot(st, 1.5).size, StatusDots.progressDotSize)
        post(st, 2, "TaskCreate", ["subject": "b"], created: "2")
        post(st, 3, "TaskUpdate", ["taskId": "1", "status": "completed"])
        XCTAssertEqual(frac(dot(st, 3.5)), "1/2")
        st.apply(ev(.stop, 10))
        // Unfinished list at Stop: no progress shown or announced for the done session.
        XCTAssertNil(dot(st, 10.5).progress)
        XCTAssertEqual(StatusDots.accessibilityLabel([st.session("s")!]), "1 session, 1 finished")
        // Late TaskUpdate after Stop: silent, no state change, no progress revived.
        post(st, 11, "TaskUpdate", ["taskId": "2", "status": "completed"])
        XCTAssertEqual(st.session("s")!.state, .done)
        XCTAssertNil(dot(st, 11.5).progress)
        XCTAssertEqual(st.session("s")!.progress.done, 2)          // the list itself did update
        // Turn 2 creates task 3: 0/1, not 2/3.
        st.apply(ev(.userPromptSubmit, 100))
        XCTAssertNil(dot(st, 100.5).progress)                     // nothing touched yet this turn
        post(st, 101, "TaskCreate", ["subject": "c"], created: "3")
        XCTAssertEqual(frac(dot(st, 101.5)), "0/1")
        post(st, 102, "TaskUpdate", ["taskId": "1", "status": "in_progress"])   // touching an old task counts it
        XCTAssertEqual(frac(dot(st, 102.5)), "0/2")
    }

    func testFullListToolsDefineTheTurnsList() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0))
        post(st, 1, "TodoWrite", todos(2, 6))
        XCTAssertEqual(frac(dot(st, 2)), "2/6")                   // whole list counts (restated plan)
        st.apply(ev(.stop, 5))
        st.apply(ev(.userPromptSubmit, 10))
        XCTAssertNil(dot(st, 11).progress)                        // new turn, no write yet
        post(st, 12, "TodoWrite", todos(3, 6))
        XCTAssertEqual(frac(dot(st, 13)), "3/6")
        // update_plan: full list, then an incremental advance still addresses the whole plan.
        st.apply(ev(.userPromptSubmit, 20))
        let plan = "mcp__ccd_turn__update_plan"
        post(st, 21, plan, ["items": [["content": "x", "status": "in_progress"], ["content": "y", "status": "pending"]]])
        XCTAssertEqual(frac(dot(st, 22)), "0/2")
        st.apply(ev(.stop, 23)); st.apply(ev(.userPromptSubmit, 30))
        XCTAssertNil(dot(st, 31).progress)
        post(st, 32, plan, ["advance": true])
        XCTAssertEqual(frac(dot(st, 33)), "1/2")
    }

    func testGreenMomentLastsExactly() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0)); post(st, 1, "TodoWrite", todos(1, 3))
        post(st, 10, "TodoWrite", todos(3, 3))
        XCTAssertEqual(dot(st, 10).progress?.tone, .complete)
        XCTAssertEqual(dot(st, 10 + ProgressRing.completeShowFor - 0.01).progress?.tone, .complete)
        XCTAssertNil(dot(st, 10 + ProgressRing.completeShowFor + 0.001).progress)
        XCTAssertEqual(dot(st, 12).size, StatusDots.dotSize)
        XCTAssertEqual(ProgressRing.nextChange([st.session("s")!], now: t0.addingTimeInterval(10.5)),
                       t0.addingTimeInterval(10 + ProgressRing.completeShowFor))
        // A Stop right after completion keeps the green moment; after it, a plain done dot.
        st.apply(ev(.stop, 10.5))
        XCTAssertEqual(dot(st, 11).progress?.tone, .complete)
        XCTAssertNil(dot(st, 12).progress)
    }

    func testNeedsYouToneClampAndSteadyWorking() {
        let st = SessionStore()
        st.apply(ev(.userPromptSubmit, 0)); post(st, 1, "TodoWrite", todos(2, 6))
        XCTAssertFalse(dot(st, 1.5).animating)                    // working: steady
        st.apply(ev(.permissionRequest, 2, tool: "Bash"))
        XCTAssertEqual(dot(st, 3).progress?.tone, .needsYou)
        XCTAssertTrue(dot(st, 3).animating)
        XCTAssertEqual(ProgressRing(done: 9, total: 6, tone: .working).fraction, 1)
        XCTAssertEqual(ProgressRing(done: 0, total: 0, tone: .working).fraction, 0)
    }

    func session(_ id: String, _ st: SessionState, list: (Int, Int)? = nil, title: String? = nil) -> Session {
        var x = Session(id: id, now: t0); x.state = st; x.title = title
        x.progress.newTurn()
        if let (d, t) = list { x.progress.apply(tool: "TodoWrite", input: todos(d, t), now: t0) }
        return x
    }

    func testProgressDotsFitOrReduceCount() {
        // 4 plain dots fit 36 pt exactly (4*6 + 3*4); at 35 pt they no longer do.
        let four = (0..<4).map { session("p\($0)", .idle) }
        XCTAssertEqual(StatusDots.layout(four, width: 36, seenAt: nil, now: t0).dots.count, 4)
        XCTAssertEqual(StatusDots.layout(four, width: 36, seenAt: nil, now: t0).overflow, 0)
        XCTAssertLessThan(StatusDots.layout(four, width: 35, seenAt: nil, now: t0).dots.count, 4)
        let mixed = [session("a", .working, list: (2, 6)), session("b", .working, list: (1, 3)),
                     session("c", .idle), session("d", .idle), session("e", .idle)]
        let r = StatusDots.layout(mixed, width: 48, seenAt: nil, now: t0)
        let used = r.dots.reduce(0) { $0 + $1.size } + Double(r.dots.count - 1) * StatusDots.spacing
            + (r.overflow > 0 ? StatusDots.spacing + StatusDots.overflowWidth : 0)
        XCTAssertLessThanOrEqual(used, 48)                    // never wider than the wing
        XCTAssertEqual(r.dots.count, 2)                       // plain dots would have fitted 3
        XCTAssertEqual(r.overflow, 3)
        XCTAssertNotNil(r.dots[0].progress)
        XCTAssertEqual(r.dots[0].size, StatusDots.progressDotSize)
        let plain = mixed.map { var x = $0; x.progress.endTurn(); return x }
        XCTAssertEqual(StatusDots.layout(plain, width: 48, seenAt: nil, now: t0).dots.count, 3)
    }

    func testAccessibilityNamesProgress() {
        let a = session("a", .working, list: (2, 6), title: "WebApp")
        let b = session("b", .needsYou)
        var c = session("c", .working, list: (1, 2)); c.progress.endTurn()   // not this turn's: not mentioned
        XCTAssertEqual(StatusDots.accessibilityLabel([a, b, c]), "3 sessions, 1 needs you, 2 working; WebApp 2 of 6 steps")
    }
}

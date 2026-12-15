import XCTest
@testable import IslandCore

/// The answer bridge's formats: request files from hooks/island-answer, the hook output the app writes,
/// when a waiting question is withdrawn, and the click routing of the answer buttons.
final class AnswerTests: XCTestCase {
    /// A PermissionRequest payload as Claude Code 2.1.322 sends it (captured in a scratch `claude -p` run).
    let single = #"""
    {"session_id":"s1","transcript_path":"/t.jsonl","cwd":"/w","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which fruit do you prefer?","header":"Fruit","options":[{"label":"Apple","description":"Crisp"},{"label":"Banana","description":"Soft"},{"label":"Cherry","description":"Tart"}],"multiSelect":false}]}}
    """#
    let two = #"""
    {"session_id":"s2","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which toppings?","header":"Pizza","options":[{"label":"Cheese","description":""},{"label":"Olives","description":"Salty"},{"label":"Basil","description":"Fresh"}],"multiSelect":true},{"question":"Size?","header":"Size","options":[{"label":"Small"},{"label":"Large"}],"multiSelect":false}],"metadata":{"source":"x"}}}
    """#
    let t0 = Date(timeIntervalSince1970: 1_000)

    func req(_ text: String, id: String = "q-100-200") -> AnswerRequest {
        AnswerRequest.parse(text, id: id, createdAt: t0)!
    }

    // MARK: request files

    func testParsesARequest() {
        let r = req(single)
        XCTAssertEqual(r.sessionId, "s1")
        XCTAssertEqual(r.hookPid, 200)
        XCTAssertEqual(r.questions.count, 1)
        XCTAssertEqual(r.questions[0].text, "Which fruit do you prefer?")
        XCTAssertEqual(r.questions[0].header, "Fruit")
        XCTAssertEqual(r.questions[0].options.map(\.label), ["Apple", "Banana", "Cherry"])
        XCTAssertEqual(r.questions[0].options[0].detail, "Crisp")
        XCTAssertFalse(r.questions[0].multiSelect)
        let r2 = req(two)
        XCTAssertTrue(r2.questions[0].multiSelect)
        XCTAssertNil(r2.questions[0].options[0].detail, "empty description = none")
    }

    func testRejectsWhatTheIslandCannotAnswer() {
        func bad(_ s: String, _ why: String) { XCTAssertNil(AnswerRequest.parse(s, id: "q-1-2", createdAt: t0), why) }
        bad(single.replacingOccurrences(of: "AskUserQuestion", with: "Bash"), "other tool")
        bad(String(single.prefix(200)), "cut off at the 1 MiB cap")
        bad("", "empty")
        bad(single.replacingOccurrences(of: #""session_id":"s1","#, with: ""), "no session")
        bad(#"{"session_id":"s","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Q?","options":[{"label":"Only"}]}]}}"#, "one option")
        bad(#"{"session_id":"s","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Q?","kind":"text"}]}}"#, "free-text kind")
        bad(#"{"session_id":"s","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Q?","options":[{"label":"A"},{"label":"A"}]}]}}"#, "duplicate labels")
        bad(#"{"session_id":"s","tool_name":"AskUserQuestion","tool_input":{"questions":[]}}"#, "no questions")
    }

    func testRequestFileNames() {
        XCTAssertTrue(AnswerRequest.isRequestFile("q-123-456.json"))
        for n in ["q-123-456.answer", "q-123.json", "q-a-1.json", ".tmp.5", "ev-1-2.json", "q--1.json", "q-1-2-3.json"] {
            XCTAssertFalse(AnswerRequest.isRequestFile(n), n)
        }
    }

    // MARK: hook output

    /// The exact shape Claude Code accepted in the headless runs (see DECISIONS.md): the original
    /// tool_input unchanged, plus `answers` keyed by question text.
    func testHookOutputShape() throws {
        let r = req(single)
        let out = try XCTUnwrap(r.hookOutput(["Which fruit do you prefer?": ["Banana"]]))
        XCTAssertTrue(out.hasSuffix("\n"))
        XCTAssertEqual(out.filter { $0 == "\n" }.count, 1, "one line")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let hso = try XCTUnwrap(o["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(hso["hookEventName"] as? String, "PermissionRequest")
        let decision = try XCTUnwrap(hso["decision"] as? [String: Any])
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        let input = try XCTUnwrap(decision["updatedInput"] as? [String: Any])
        XCTAssertEqual(input["answers"] as? [String: String], ["Which fruit do you prefer?": "Banana"])
        // Everything Claude sent is repeated unchanged (Claude Code refuses a rewrite of shown fields).
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(single.utf8)) as? [String: Any])
        var expected = try XCTUnwrap(original["tool_input"] as? [String: Any])
        expected["answers"] = ["Which fruit do you prefer?": "Banana"]
        XCTAssertEqual(NSDictionary(dictionary: input), NSDictionary(dictionary: expected))
        // Key order kept: questions first, answers last.
        XCTAssertLessThan(out.range(of: "\"questions\"")!.lowerBound, out.range(of: "\"answers\"")!.lowerBound)
    }

    func testMultiSelectAndSeveralQuestions() throws {
        let r = req(two)
        let out = try XCTUnwrap(r.hookOutput(["Which toppings?": ["Basil", "Cheese"], "Size?": ["Large"]]))
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let input = ((o["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["updatedInput"] as? [String: Any]
        let answers = input?["answers"] as? [String: Any]
        XCTAssertEqual(answers?["Which toppings?"] as? [String], ["Cheese", "Basil"], "listed order, not click order")
        XCTAssertEqual(answers?["Size?"] as? String, "Large")
        XCTAssertNotNil(input?["metadata"], "other input fields kept")
    }

    func testHookOutputRefusesAnswersThatDontFit() {
        let r = req(single), q = "Which fruit do you prefer?"
        XCTAssertNil(r.hookOutput([:]), "unanswered")
        XCTAssertNil(r.hookOutput([q: []]), "empty")
        XCTAssertNil(r.hookOutput([q: ["Mango"]]), "not an option")
        XCTAssertNil(r.hookOutput([q: ["Apple", "Banana"]]), "two picks on a single-choice question")
        XCTAssertNil(r.hookOutput([q: ["Apple"], "Other?": ["Apple"]]), "an extra question")
        let r2 = req(two)
        XCTAssertNil(r2.hookOutput(["Which toppings?": ["Basil"]]), "second question unanswered")
        XCTAssertNil(r2.hookOutput(["Which toppings?": ["Basil", "Basil"], "Size?": ["Small"]]), "duplicate pick")
    }

    func testEscapesQuestionText() throws {
        let tricky = single.replacingOccurrences(of: "Which fruit do you prefer?", with: #"Use \"quotes\"\nand \\ ünïcode?"#)
        let r = req(tricky)
        let out = try XCTUnwrap(r.hookOutput([r.questions[0].text: ["Apple"]]))
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let answers = (((o["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["updatedInput"] as? [String: Any])?["answers"] as? [String: String]
        XCTAssertEqual(answers, ["Use \"quotes\"\nand \\ ünïcode?": "Apple"])
    }

    // MARK: drafts (clicks -> answers)

    func testDraftSingleChoiceCompletesAtOnce() {
        let r = req(single)
        var d = AnswerDraft()
        XCTAssertEqual(d.pick(9, in: r), .pending, "out of range ignored")
        XCTAssertEqual(d.pick(1, in: r), .complete(["Which fruit do you prefer?": ["Banana"]]))
    }

    func testDraftMultiSelectThenNextQuestion() {
        let r = req(two)
        var d = AnswerDraft()
        XCTAssertEqual(d.submit(in: r), .pending, "Send needs a choice")
        XCTAssertEqual(d.pick(2, in: r), .pending)
        XCTAssertEqual(d.pick(0, in: r), .pending)
        XCTAssertEqual(d.pick(2, in: r), .pending, "toggled off again")
        XCTAssertTrue(d.isPicked("Cheese", in: r))
        XCTAssertFalse(d.isPicked("Basil", in: r))
        XCTAssertEqual(d.submit(in: r), .pending, "on to question 2")
        XCTAssertEqual(d.current, 1)
        XCTAssertEqual(d.pick(1, in: r), .complete(["Which toppings?": ["Cheese"], "Size?": ["Large"]]))
        XCTAssertNotNil(r.hookOutput(["Which toppings?": ["Cheese"], "Size?": ["Large"]]))
    }

    // MARK: withdrawal (answered in the chat / Claude moved on)

    func ev(_ kind: EventKind, _ sid: String = "s1", tool: String? = nil, at: Date) -> HookEvent {
        HookEvent(kind: kind, sessionId: sid, toolName: tool, receivedAt: at)
    }

    func testWithdrawalRules() {
        let r = req(single)
        let later = t0.addingTimeInterval(1)
        XCTAssertTrue(AnswerRequest.withdraws(ev(.postToolUse, tool: "AskUserQuestion", at: later), request: r), "answered in the chat")
        XCTAssertTrue(AnswerRequest.withdraws(ev(.postToolUseFailure, tool: "AskUserQuestion", at: later), request: r), "rejected / interrupted")
        XCTAssertTrue(AnswerRequest.withdraws(ev(.userPromptSubmit, at: later), request: r), "the owner typed instead")
        XCTAssertTrue(AnswerRequest.withdraws(ev(.stop, at: later), request: r))
        XCTAssertTrue(AnswerRequest.withdraws(ev(.sessionEnd, at: later), request: r))
        XCTAssertFalse(AnswerRequest.withdraws(ev(.postToolUse, tool: "Read", at: later), request: r), "a parallel read-only tool finishing")
        XCTAssertFalse(AnswerRequest.withdraws(ev(.preToolUse, tool: "AskUserQuestion", at: later), request: r))
        XCTAssertFalse(AnswerRequest.withdraws(ev(.permissionRequest, tool: "AskUserQuestion", at: later), request: r))
        XCTAssertFalse(AnswerRequest.withdraws(ev(.stop, "other", at: later), request: r), "another session")
        XCTAssertFalse(AnswerRequest.withdraws(ev(.stop, at: t0.addingTimeInterval(-1)), request: r), "from before the question")
    }

    // MARK: layout + clicks

    func testPanelHeights() {
        XCTAssertLessThan(AnswerLayout.height(options: 2, multiSelect: false), AnswerLayout.height(options: 3, multiSelect: false))
        XCTAssertEqual(AnswerLayout.height(options: 3, multiSelect: false), AnswerLayout.height(options: 4, multiSelect: false), "2 per row")
        XCTAssertEqual(AnswerLayout.maxHeight, AnswerLayout.height(options: 4, multiSelect: true))
    }

    func testButtonsWinOverTheirRowAndClipToTheList() {
        let row = CGRect(x: 0, y: 70, width: 420, height: 200)
        let b0 = CGRect(x: 60, y: 170, width: 150, height: 28)
        let b1 = CGRect(x: 216, y: 170, width: 150, height: 28)
        var L = ClickLayout(expanded: true, shape: CGRect(x: 0, y: 0, width: 420, height: 400), viewport: CGRect(x: 0, y: 66, width: 420, height: 300),
                            rows: [.init(id: "s1", frame: row, state: .needsYou)], clearFrame: nil, passThrough: [],
                            buttons: ["q-1-2|0": b0, "q-1-2|1": b1])
        XCTAssertEqual(L.route(CGPoint(x: 100, y: 180)), .button("q-1-2|0"))
        XCTAssertEqual(L.route(CGPoint(x: 300, y: 180)), .button("q-1-2|1"))
        XCTAssertEqual(L.route(CGPoint(x: 100, y: 100)), .open("s1"), "the rest of the row still opens the session")
        XCTAssertEqual(L.button(at: CGPoint(x: 213, y: 180)), nil, "gap between buttons")
        L.viewport = CGRect(x: 0, y: 66, width: 420, height: 110)   // scrolled: the buttons are mostly hidden
        XCTAssertEqual(L.route(CGPoint(x: 100, y: 190)), .toggle, "hidden part of a button does nothing")
        L.expanded = false
        XCTAssertNil(L.button(at: CGPoint(x: 100, y: 180)))
    }

    // MARK: session reason

    func testPermissionStepKeepsTheQuestionReason() {
        let store = SessionStore()
        var pre = HookEvent(kind: .preToolUse, sessionId: "s", toolName: "AskUserQuestion",
                            toolInput: ["questions": [["question": "Which?"]]], receivedAt: t0)
        pre.toolUseId = "t1"
        store.apply(pre)
        store.apply(HookEvent(kind: .permissionRequest, sessionId: "s", toolName: "AskUserQuestion", receivedAt: t0.addingTimeInterval(0.01)))
        XCTAssertEqual(store.session("s")?.attentionReason, "Has a question for you")
        XCTAssertEqual(store.session("s")?.question, "Which?")
        store.apply(HookEvent(kind: .permissionRequest, sessionId: "s", toolName: "Bash", receivedAt: t0.addingTimeInterval(1)))
        XCTAssertEqual(store.session("s")?.attentionReason, "Wants permission: Bash")
    }

    func testNumberKeysOnlyAfterAClickWithTheSameAppInFront() {
        XCTAssertTrue(AnswerKeys.active(expanded: true, pinned: true, clickedOpen: true, frontAtClick: 42, frontNow: 42))
        XCTAssertFalse(AnswerKeys.active(expanded: true, pinned: true, clickedOpen: true, frontAtClick: 42, frontNow: 7), "⌘-Tab away")
        XCTAssertFalse(AnswerKeys.active(expanded: true, pinned: true, clickedOpen: false, frontAtClick: nil, frontNow: 42), "quick key / scripted open")
        XCTAssertFalse(AnswerKeys.active(expanded: true, pinned: false, clickedOpen: true, frontAtClick: 42, frontNow: 42), "hover open")
        XCTAssertFalse(AnswerKeys.active(expanded: false, pinned: true, clickedOpen: true, frontAtClick: 42, frontNow: 42), "closed")
        XCTAssertFalse(AnswerKeys.active(expanded: true, pinned: true, clickedOpen: true, frontAtClick: nil, frontNow: nil))
    }
}

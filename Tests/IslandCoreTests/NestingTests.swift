import XCTest
@testable import IslandCore

final class NestingTests: XCTestCase {
    typealias N = Nesting.Node
    // launchd(1) -> Terminal(100) -> zsh(101) -> claude A(200) -> sh(201) -> claude -p B(300) -> sh(301) -> claude C(400)
    // Claude.app(500) -> claude D(600) (desktop session, no session above it)
    let snap = Nesting.Snapshot(parent: [100: 1, 101: 100, 200: 101, 201: 200, 300: 201, 301: 300, 400: 301,
                                         500: 1, 600: 500, 700: 201],
                                claudeCwds: [200: "/p/a", 300: "/tmp/run", 400: "/tmp/run2", 600: "/p/d", 700: "/tmp/x"])

    func testChildUnderParent() {
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: 300, cwd: nil)], snap)
        XCTAssertEqual(l, ["B": "A"])
    }

    func testTopLevelSessionsStayTopLevel() {
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "D", pid: 600, cwd: nil)], snap)
        XCTAssertEqual(l, [:])
    }

    func testGrandchildGoesUnderTheTop() {
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: 300, cwd: nil), N(id: "C", pid: 400, cwd: nil)], snap)
        XCTAssertEqual(l, ["B": "A", "C": "A"])
    }

    func testGrandchildWithoutMiddleSessionStillFindsTop() {
        // B is not a known session (e.g. never reported): C still lands under A.
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "C", pid: 400, cwd: nil)], snap)
        XCTAssertEqual(l, ["C": "A"])
    }

    func testNoParentKnownKeepsCurrentBehaviour() {
        XCTAssertEqual(Nesting.links([N(id: "B", pid: 300, cwd: nil)], snap), [:])
        XCTAssertEqual(Nesting.links([N(id: "B", pid: 300, cwd: nil)], Nesting.Snapshot(parent: [:], claudeCwds: [:])), [:])
    }

    func testPidLessSessionFoundByFolder() {
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: nil, cwd: "/tmp/run")], snap)
        XCTAssertEqual(l, ["B": "A"])
        XCTAssertEqual(Nesting.pids([N(id: "B", pid: nil, cwd: "/tmp/run")], snap)["B"], 300)
    }

    func testPidLessSessionIgnoresProcessesOwnedByOthers() {
        // /p/a's only claude process is A's own: B (same folder, no pid) must not take it.
        let p = Nesting.pids([N(id: "A", pid: 200, cwd: "/p/a"), N(id: "B", pid: nil, cwd: "/p/a")], snap)
        XCTAssertNil(p["B"])
    }

    func testAmbiguousFolderLinksOnlyWhenAllCandidatesAgree() {
        var s = snap
        s.claudeCwds[700] = "/tmp/run"          // 300 and 700 both under A
        XCTAssertEqual(Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: nil, cwd: "/tmp/run")], s), ["B": "A"])
        s.claudeCwds[600] = "/tmp/run"          // 600 is not under A: can't tell, stays top-level
        XCTAssertEqual(Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: nil, cwd: "/tmp/run")], s), [:])
    }

    func testCycleInBadDataEnds() {
        let s = Nesting.Snapshot(parent: [10: 11, 11: 10], claudeCwds: [:])
        XCTAssertEqual(Nesting.links([N(id: "X", pid: 10, cwd: nil)], s), [:])
    }

    func testTwoSessionsSamePid() {
        // A /clear makes a new session id on the same process: neither is the other's child.
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "A2", pid: 200, cwd: nil)], snap)
        XCTAssertEqual(l, [:])
    }

    func testProcessNames() {
        XCTAssertTrue(Nesting.isClaudeProcess(name: "claude"))
        XCTAssertTrue(Nesting.isClaudeProcess(name: "2.1.322"))
        for n in ["node", "Claude", "claude-code", "2.1", "1.2.3.4", "a.b.c", "", "2..1"] {
            XCTAssertFalse(Nesting.isClaudeProcess(name: n), n)
        }
    }

    func testSummaryAndHeight() {
        XCTAssertEqual(Nesting.summary([.working]), "1 helper run \u{00B7} 1 working")
        XCTAssertEqual(Nesting.summary([.working, .done]), "2 helper runs \u{00B7} 1 working")
        XCTAssertEqual(Nesting.summary([.done, .done]), "2 helper runs \u{00B7} all finished")
        XCTAssertEqual(Nesting.summary([.idle, .done]), "2 helper runs")
        XCTAssertEqual(Nesting.summary([.needsYou, .working]), "2 helper runs \u{00B7} 1 waiting \u{00B7} 1 working")
        XCTAssertEqual(Nesting.height(children: 0, expanded: true), 0)
        XCTAssertEqual(Nesting.height(children: 3, expanded: false), Nesting.lineHeight)
        XCTAssertEqual(Nesting.height(children: 3, expanded: true), Nesting.lineHeight + 3 * Nesting.childHeight + 4)
        XCTAssertEqual(Nesting.height(children: 9, expanded: true), Nesting.lineHeight + 6 * Nesting.childHeight + 4)
    }

    // MARK: inherited environment

    func testReparentedRunIsNotNestedEvenWithInheritedIds() {
        // Audit FAIL: inherited ids alone are not trusted. B's shell exited (ppid 1): not nested.
        var s = snap
        s.parent[300] = 1
        s.inherited[300] = Nesting.Inherited(sessionId: "A", pid: 200)
        XCTAssertEqual(Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: 300, cwd: nil)], s), [:])
    }

    func testAppOpenedFromAChatIsNotItsHelper() {
        // The real case: a chat (74321) ran `open TaskAutopilot.app`; the app (95099, ppid 1) inherited
        // the chat's ids; its runs (claude 96000 under the app) must stay rows.
        var s = Nesting.Snapshot(parent: [74321: 74320, 74320: 616, 616: 1, 95099: 1, 96000: 95099],
                                 claudeCwds: [:], apps: [616, 95099])
        s.inherited[96000] = Nesting.Inherited(sessionId: "chat", pid: 74321)
        XCTAssertEqual(Nesting.links([N(id: "chat", pid: 74321, cwd: nil), N(id: "run", pid: 96000, cwd: nil)], s), [:])
        // Even if the app had been started directly by the chat's shell, the app breaks the chain.
        s.parent[95099] = 74321
        XCTAssertEqual(Nesting.links([N(id: "chat", pid: 74321, cwd: nil), N(id: "run", pid: 96000, cwd: nil)], s), [:])
        s.apps = []
        XCTAssertEqual(Nesting.links([N(id: "chat", pid: 74321, cwd: nil), N(id: "run", pid: 96000, cwd: nil)], s), ["run": "chat"])
    }

    func testTaskAutopilotRowsNeverNest() {
        let l = Nesting.links([N(id: "A", pid: 200, cwd: nil), N(id: "taskautopilot-42", pid: 300, cwd: nil)], snap)
        XCTAssertEqual(l, [:])
        XCTAssertTrue(Nesting.neverNests("taskautopilot-x"))
        XCTAssertFalse(Nesting.neverNests("8a66a3db"))
    }

    func testInheritedIdPicksAmongOneProcessesIds() {
        // A did /clear: process 200 has ids "A-old" and "A2"; the child inherited "A2".
        var s = snap
        s.inherited[300] = Nesting.Inherited(sessionId: "A2", pid: 200)
        let nodes = [N(id: "A-old", pid: 200, cwd: nil), N(id: "A2", pid: 200, cwd: nil), N(id: "B", pid: 300, cwd: nil)]
        XCTAssertEqual(Nesting.links(nodes, s)["B"], "A2")
        // An inherited id of a different process is ignored: the tree's answer stands.
        s.inherited[300] = Nesting.Inherited(sessionId: "D", pid: 600)
        XCTAssertEqual(Nesting.links(nodes + [N(id: "D", pid: 600, cwd: nil)], s)["B"], "A-old")
    }

    func testLinkCarriesParentProcessIdentity() {
        var s = snap
        s.starts = [200: 1000.5]
        let l = Nesting.detailedLinks([N(id: "A", pid: 200, cwd: nil), N(id: "B", pid: 300, cwd: nil)], s)
        XCTAssertEqual(l["B"], Nesting.Link(parent: "A", parentPid: 200, parentStart: 1000.5))
    }

    func testKeptLinksNeedTheSameParentProcess() {
        let old = ["B": Nesting.Link(parent: "A", parentPid: 200, parentStart: 1000.5)]
        let live: Set<String> = ["A", "B"]
        var s = Nesting.Snapshot(parent: [:], claudeCwds: [:], starts: [200: 1000.5])
        XCTAssertEqual(Nesting.keep(old: old, fresh: [:], live: live, snap: s), old)          // shell gone, parent same
        s.starts[200] = 2000                                                                  // pid reused
        XCTAssertEqual(Nesting.keep(old: old, fresh: [:], live: live, snap: s), [:])
        s.starts = [:]                                                                        // parent process died
        XCTAssertEqual(Nesting.keep(old: old, fresh: [:], live: live, snap: s), [:])
        s.starts = [200: 1000.5]
        XCTAssertEqual(Nesting.keep(old: old, fresh: [:], live: ["B"], snap: s), [:])         // parent session ended
        XCTAssertEqual(Nesting.keep(old: old, fresh: [:], live: ["A"], snap: s), [:])         // child ended
        XCTAssertEqual(Nesting.keep(old: ["B": Nesting.Link(parent: "A", parentPid: 200, parentStart: nil)], fresh: [:], live: live, snap: s), [:])
        let fresh = ["B": Nesting.Link(parent: "C", parentPid: 9, parentStart: 1)]
        XCTAssertEqual(Nesting.keep(old: old, fresh: fresh, live: ["A", "B", "C"], snap: s), fresh)   // fresh wins
    }

    func testHiddenParentLeavesChildrenAsRows() {
        let links = ["B": "A", "C": "A"]
        let shown = Nesting.split(["A", "B", "X", "C"], links: links)
        XCTAssertEqual(shown.top, ["A", "X"])
        XCTAssertEqual(shown.children, ["A": ["B", "C"]])
        let cleared = Nesting.split(["B", "X", "C"], links: links)          // A cleared or ended
        XCTAssertEqual(cleared.top, ["B", "X", "C"])
        XCTAssertEqual(cleared.children, [:])
    }

    private func procArgs(argv: [String], env: [String], padding: Int = 3) -> [UInt8] {
        var b: [UInt8] = []
        let argc = UInt32(argv.count)
        b += [UInt8(argc & 0xff), UInt8(argc >> 8 & 0xff), UInt8(argc >> 16 & 0xff), UInt8(argc >> 24)]
        b += Array("/usr/local/bin/claude".utf8) + [UInt8](repeating: 0, count: padding)
        for a in argv { b += Array(a.utf8) + [0] }
        for e in env { b += Array(e.utf8) + [0] }
        return b + [0, 0]
    }

    func testProcArgsParsing() {
        let b = procArgs(argv: ["claude", "-p", "CLAUDE_PID=5"],      // argv text must not count
                         env: ["PATH=/bin", "SECRET_TOKEN=abc", "CLAUDE_CODE_SESSION_ID=8a66a3db-1", "CLAUDE_PID=1519"])
        XCTAssertEqual(Nesting.inherited(procArgs: b), Nesting.Inherited(sessionId: "8a66a3db-1", pid: 1519))
        XCTAssertNil(Nesting.inherited(procArgs: procArgs(argv: ["claude"], env: ["PATH=/bin", "HOME=/x"])))
        XCTAssertEqual(Nesting.inherited(procArgs: procArgs(argv: [], env: ["CLAUDE_PID=1"])), nil)   // launchd isn't a parent
        XCTAssertEqual(Nesting.inherited(procArgs: procArgs(argv: ["a"], env: ["CLAUDE_PID=42"], padding: 1)),
                       Nesting.Inherited(sessionId: nil, pid: 42))
    }

    func testProcArgsMalformed() {
        XCTAssertNil(Nesting.inherited(procArgs: []))
        XCTAssertNil(Nesting.inherited(procArgs: [1, 2]))
        XCTAssertNil(Nesting.inherited(procArgs: [0xff, 0xff, 0xff, 0x7f, 65, 0]))     // absurd argc
        XCTAssertNil(Nesting.inherited(procArgs: [5, 0, 0, 0, 65, 0, 66, 0]))           // argv runs off the end
        let long = procArgs(argv: [], env: ["CLAUDE_CODE_SESSION_ID=" + String(repeating: "x", count: 500)])
        XCTAssertNil(Nesting.inherited(procArgs: long))
    }
}

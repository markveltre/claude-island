import XCTest
@testable import IslandCore

final class RowTimeTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testFriendlyDurations() {
        XCTAssertEqual(TimeText.short(-5), "0s")
        XCTAssertEqual(TimeText.short(21), "21s")
        XCTAssertEqual(TimeText.short(240), "4m")
        XCTAssertEqual(TimeText.short(250), "4m 10s")
        XCTAssertEqual(TimeText.short(3600), "1h")
        XCTAssertEqual(TimeText.short(3900), "1h 5m")
        XCTAssertEqual(TimeText.short(.infinity), "0s")
        XCTAssertEqual(TimeText.coarse(45), "45s")
        XCTAssertEqual(TimeText.coarse(199), "3m")
        XCTAssertEqual(TimeText.coarse(3930), "1h 5m")
        XCTAssertEqual(TimeText.spoken(1), "1 second")
        XCTAssertEqual(TimeText.spoken(250), "4 minutes 10 seconds")
        XCTAssertEqual(TimeText.spoken(250, coarse: true), "4 minutes")
        XCTAssertEqual(TimeText.spoken(3900), "1 hour 5 minutes")
    }

    private func session(_ st: SessionState, requestAgo: Double?, stateAgo: Double, took: Double? = nil) -> Session {
        var s = Session(id: "s", now: t0)
        s.state = st
        s.stateSince = t0.addingTimeInterval(-stateAgo)
        s.stepStartedAt = t0.addingTimeInterval(-3)   // the step is NOT what the clock shows
        s.requestStartedAt = requestAgo.map { t0.addingTimeInterval(-$0) }
        s.lastRequestSeconds = took
        return s
    }

    func testRowClockPerState() {
        let w = RowClock.make(session(.working, requestAgo: 250, stateAgo: 100), now: t0)
        XCTAssertEqual(w, RowClock(text: "4m 10s", spoken: "running for 4 minutes 10 seconds", ticks: true))
        XCTAssertEqual(RowClock.make(session(.working, requestAgo: nil, stateAgo: 65), now: t0)?.text, "1m 5s", "no prompt seen: since it started working")
        XCTAssertEqual(RowClock.make(session(.needsYou, requestAgo: 900, stateAgo: 185), now: t0)?.text, "waiting 3m")
        let d = RowClock.make(session(.done, requestAgo: 300, stateAgo: 30, took: 252), now: t0)
        XCTAssertEqual(d?.text, "took 4m 12s"); XCTAssertEqual(d?.ticks, false)
        XCTAssertEqual(RowClock.make(session(.done, requestAgo: 300, stateAgo: 30, took: 252), now: t0.addingTimeInterval(500))?.text, "took 4m 12s", "frozen")
        XCTAssertNil(RowClock.make(session(.done, requestAgo: nil, stateAgo: 30), now: t0), "unknown length: no clock")
        XCTAssertEqual(RowClock.make(session(.idle, requestAgo: nil, stateAgo: 1530), now: t0), RowClock(text: "idle 25m", spoken: "idle for 25 minutes", ticks: false))
        XCTAssertEqual(RowClock.make(session(.idle, requestAgo: nil, stateAgo: 20), now: t0)?.text, "idle")
    }

    func testStoreTracksTheRequest() {
        let st = SessionStore()
        func e(_ k: EventKind, _ dt: Double, origin: EventOrigin = .hook) -> HookEvent {
            HookEvent(kind: k, sessionId: "s", cwd: "/p/app", prompt: "go", receivedAt: t0.addingTimeInterval(dt), origin: origin)
        }
        st.apply(e(.userPromptSubmit, 0))
        XCTAssertEqual(st.session("s")?.requestStartedAt, t0)
        st.apply(HookEvent(kind: .preToolUse, sessionId: "s", toolName: "Bash", toolInput: ["command": "ls"], toolUseId: "1", receivedAt: t0.addingTimeInterval(100)))
        XCTAssertEqual(st.session("s")?.requestStartedAt, t0, "a new step does not restart the request clock")
        st.apply(e(.stop, 252))
        XCTAssertEqual(st.session("s")?.lastRequestSeconds, 252)
        XCTAssertTrue(st.requestsDirty)
        st.apply(e(.stop, 400))
        XCTAssertEqual(st.session("s")?.lastRequestSeconds, 252, "a second Stop doesn't change the frozen time")
        st.apply(e(.userPromptSubmit, 500))
        XCTAssertNil(st.session("s")?.lastRequestSeconds)
        // Transcript replays end requests too (for the row) but are not recorded (they would repeat).
        let rp = SessionStore()
        rp.apply(e(.userPromptSubmit, 0, origin: .transcript)); rp.apply(e(.stop, 60, origin: .transcript))
        XCTAssertEqual(rp.session("s")?.lastRequestSeconds, 60)
        XCTAssertNil(rp.requests.median(folder: "/p/app")); XCTAssertFalse(rp.requestsDirty)
    }

    func testRequestHistoryIsBoundedAndPathFree() throws {
        var h = RequestHistory()
        h.record(folder: "/Users/x/app", seconds: 1)          // too short
        h.record(folder: "/Users/x/app", seconds: 7 * 3600)   // too long
        h.record(folder: "/Users/x/app", seconds: .nan)
        XCTAssertTrue(h.samples.isEmpty)
        for t in [100.0, 200, 300] { h.record(folder: "/Users/x/app", seconds: t) }
        XCTAssertEqual(h.median(folder: "/Users/x/app"), 200)
        XCTAssertNil(h.median(folder: "/Users/x/other"))
        for i in 0..<30 { h.record(folder: "/Users/x/app", seconds: Double(100 + i)) }
        XCTAssertEqual(h.samples.values.first?.count, RequestHistory.keep)
        for i in 0..<(RequestHistory.maxFolders + 10) { h.record(folder: "/f\(i)", seconds: 10) }
        XCTAssertEqual(h.samples.count, RequestHistory.maxFolders)
        XCTAssertNil(h.samples[h.key("/Users/x/app")], "oldest folder dropped")
        let json = String(decoding: try JSONEncoder().encode(h), as: UTF8.self)
        XCTAssertFalse(json.contains("/f1"), "no paths stored")
        XCTAssertEqual(try JSONDecoder().decode(RequestHistory.self, from: Data(json.utf8)), h)
    }

    func testRequestHistoryKeysAreSaltedPerInstall() throws {
        let a = RequestHistory(), b = RequestHistory()
        XCTAssertNotEqual(a.salt, b.salt)
        XCTAssertNotEqual(a.key("/Users/x/app"), b.key("/Users/x/app"), "same folder, different installs")
        XCTAssertEqual(a.key("/Users/x/app"), a.key("/Users/x/app"))
        XCTAssertEqual(a.key("/Users/x/app").count, 32)
        // A file from before salting (plain hash keys) is dropped, not misread.
        let old = #"{"samples":{"9d3f0a":[100,200,300]},"order":["9d3f0a"]}"#
        let h = try JSONDecoder().decode(RequestHistory.self, from: Data(old.utf8))
        XCTAssertTrue(h.samples.isEmpty)
        XCTAssertEqual(h.salt.count, 64)
    }

    func testTimeLeftFromTaskList() {
        // 2 of 5 done in 250 s: 125 s each, 3 left = 375 s.
        XCTAssertEqual(TimeLeft.estimate(elapsed: 250, done: 2, total: 5, folderMedian: nil, stepRemaining: nil), .left(375))
        // Blended with the folder's 420 s: 0.4 x 375 + 0.6 x 170 = 252.
        guard case .left(let b)? = TimeLeft.estimate(elapsed: 250, done: 2, total: 5, folderMedian: 420, stepRemaining: nil) else { return XCTFail() }
        XCTAssertEqual(b, 252, accuracy: 0.01)
        // Past the folder's typical length: the list alone.
        XCTAssertEqual(TimeLeft.estimate(elapsed: 500, done: 2, total: 5, folderMedian: 420, stepRemaining: nil), .left(750))
        XCTAssertEqual(TimeLeft.estimate(elapsed: 500, done: 5, total: 5, folderMedian: nil, stepRemaining: nil), .almostDone)
        XCTAssertNil(TimeLeft.estimate(elapsed: 3 * 3600, done: 1, total: 50, folderMedian: nil, stepRemaining: nil), "absurd: not shown")
    }

    func testTimeLeftFallbacks() {
        // No completed item yet: the folder's median.
        XCTAssertEqual(TimeLeft.estimate(elapsed: 100, done: 0, total: 5, folderMedian: 400, stepRemaining: 30), .left(300))
        XCTAssertEqual(TimeLeft.estimate(elapsed: 500, done: 0, total: 0, folderMedian: 400, stepRemaining: nil), .almostDone)
        XCTAssertNil(TimeLeft.estimate(elapsed: 900, done: 0, total: 0, folderMedian: 400, stepRemaining: nil), "far past: say nothing")
        // No folder history: the step estimate; an overrunning step says nothing.
        XCTAssertEqual(TimeLeft.estimate(elapsed: 100, done: 0, total: 0, folderMedian: nil, stepRemaining: 40), .left(40))
        XCTAssertNil(TimeLeft.estimate(elapsed: 100, done: 0, total: 0, folderMedian: nil, stepRemaining: -5))
        XCTAssertNil(TimeLeft.estimate(elapsed: 100, done: 0, total: 0, folderMedian: nil, stepRemaining: nil))
        XCTAssertNil(TimeLeft.estimate(elapsed: -1, done: 0, total: 0, folderMedian: 100, stepRemaining: nil))
    }

    func testTimeLeftWording() {
        XCTAssertEqual(TimeLeft.left(20).text, "<1 min left")
        XCTAssertEqual(TimeLeft.left(170).text, "~3 min left")
        XCTAssertEqual(TimeLeft.left(3400).text, "~57 min left")
        XCTAssertEqual(TimeLeft.left(3590).text, "~1 hr left")
        XCTAssertEqual(TimeLeft.left(5300).text, "~1.5 hr left")
        XCTAssertEqual(TimeLeft.left(7300).text, "~2 hr left")
        XCTAssertEqual(TimeLeft.almostDone.text, "almost done")
        XCTAssertEqual(TimeLeft.left(170).spoken, "about 3 minutes left")
        XCTAssertEqual(TimeLeft.left(20).spoken, "less than a minute left")
    }

    func testStoreTimeLeftUsesThisRequestsList() {
        let st = SessionStore()
        for t in [400.0, 420, 440] { st.requests.record(folder: "/p/app", seconds: t) }
        st.apply(HookEvent(kind: .userPromptSubmit, sessionId: "s", cwd: "/p/app", prompt: "go", receivedAt: t0))
        XCTAssertEqual(st.timeLeft(for: st.session("s")!, now: t0.addingTimeInterval(100)), .left(320))
        var done = st.session("s")!; done.state = .done
        XCTAssertNil(st.timeLeft(for: done, now: t0), "only working rows")
    }

    func testRowWording() {
        XCTAssertEqual(SessionState.allCasesForTest.map(RowText.state), ["Needs you", "Working", "Finished", "Idle"])
        XCTAssertFalse(RowText.showsFolder(title: "t1-88", folder: "t1"))
        XCTAssertFalse(RowText.showsFolder(title: "web-app", folder: "web-app"))
        XCTAssertFalse(RowText.showsFolder(title: "Web-App", folder: "web-app"))
        XCTAssertTrue(RowText.showsFolder(title: "tools cleanup", folder: "t"), "a word that merely starts with it")
        XCTAssertTrue(RowText.showsFolder(title: "Add a dark mode toggle", folder: "web-app"))
        XCTAssertFalse(RowText.showsFolder(title: "x", folder: "?"))
        XCTAssertTrue(RowText.isPathLike("Reading /Users/me/app/Sources/x.swift"))
        XCTAssertFalse(RowText.isPathLike("Fixed the table so it is readable on small screens"))
        XCTAssertFalse(RowText.isPathLike("Running: npm test and/or lint"))
        XCTAssertEqual(RowText.steps(done: 2, total: 5), "2 of 5 steps")
        XCTAssertEqual(RowText.steps(done: 0, total: 1), "0 of 1 step")
        XCTAssertEqual(RowText.detailLine(folder: "app", detail: "Running"), "app \u{00B7} Running")
        XCTAssertEqual(RowText.detailLine(folder: nil, detail: "Running"), "Running")
        XCTAssertEqual(RowText.detailLine(folder: "app", detail: ""), "app")
    }
}

extension SessionState {
    static var allCasesForTest: [SessionState] { [.needsYou, .working, .done, .idle] }
}

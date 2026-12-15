import XCTest
@testable import IslandCore

final class WardrobeTests: XCTestCase {
    func cal() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func date(_ m: Int, _ d: Int = 10, _ h: Int = 14) -> Date {
        cal().date(from: DateComponents(year: 2026, month: m, day: d, hour: h))!
    }

    func testAccessoriesAre3to6PixelsTallAndFitTheHeadroom() {
        for a in Accessory.allCases {
            let px = a.pixels
            XCTAssertFalse(px.isEmpty, "\(a)")
            let ys = Set(px.map(\.y)), xs = px.map(\.x)
            XCTAssertGreaterThanOrEqual(ys.min()!, -Accessory.headroom, "\(a) exceeds headroom")
            XCTAssertLessThanOrEqual(ys.count, 6, "\(a) too tall")
            XCTAssertGreaterThanOrEqual(xs.min()!, 0, "\(a)"); XCTAssertLessThan(xs.max()!, ClawdSprite.width, "\(a)")
            if a.slot == .hat { XCTAssertLessThan(ys.max()!, 0, "hats sit above the head: \(a)") }
        }
        XCTAssertEqual(Accessory.wearable(.hat).count, 8)
        XCTAssertEqual(Accessory.wearable(.face), [.sunglasses, .monocle, .mustache])
        XCTAssertEqual(Accessory.wearable(.held), [.coffee])
    }

    func testFacePiecesSitOnTheEyeRow() {
        // pose row 1 is the eye row of the base grid
        XCTAssertTrue(Accessory.sunglasses.pixels.allSatisfy { $0.y == 1 })
        let eyes = ClawdSprite.base[1].enumerated().filter { $0.element == "E" }.map(\.offset)
        let glassX = Set(Accessory.sunglasses.pixels.map(\.x))
        XCTAssertTrue(eyes.allSatisfy { glassX.contains($0) }, "sunglasses cover both eyes")
    }

    func testUnlockThresholdsAndProgress() {
        var s = IslandStats()
        XCTAssertFalse(Unlocks.isUnlocked(.crown, s))
        s.finishedSessions = 37
        XCTAssertEqual(Unlocks.progress(.crown, s), "37 / 100 sessions")
        s.finishedSessions = 100
        XCTAssertTrue(Unlocks.isUnlocked(.crown, s)); XCTAssertNil(Unlocks.progress(.crown, s))
        s.daysUsed = 29; XCTAssertEqual(Unlocks.progress(.wizard, s), "29 / 30 days")
        s.daysUsed = 30; XCTAssertTrue(Unlocks.isUnlocked(.wizard, s))
        s.bigDays = 9; XCTAssertFalse(Unlocks.isUnlocked(.cowboy, s))
        s.bigDays = 10; XCTAssertTrue(Unlocks.isUnlocked(.cowboy, s))
        XCTAssertFalse(Unlocks.isUnlocked(.propeller, s))
        s.sawUltraRare = true; XCTAssertTrue(Unlocks.isUnlocked(.propeller, s))
        for a in [Accessory.party, .santa, .beanie, .pumpkin, .sunglasses, .monocle, .mustache, .coffee] {
            XCTAssertTrue(Unlocks.isUnlocked(a, IslandStats()), "\(a) free from the start")
        }
    }

    func testDayAndBigDayCountingIsOncePerDay() {
        var s = IslandStats()
        XCTAssertTrue(s.noteDay(date(3, 1), calendar: cal()))
        XCTAssertFalse(s.noteDay(date(3, 1, 20), calendar: cal()))
        XCTAssertTrue(s.noteDay(date(3, 2), calendar: cal()))
        XCTAssertEqual(s.daysUsed, 2)
        s.noteBigDay(date(3, 2), calendar: cal()); s.noteBigDay(date(3, 2, 22), calendar: cal())
        XCTAssertEqual(s.bigDays, 1)
        let round = try! JSONDecoder().decode(IslandStats.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(round, s)
    }

    func testSeasonalResolutionAndManualOverride() {
        let s = IslandStats(), c = cal()
        XCTAssertEqual(Outfit.resolve([:], seasonal: true, stats: s, now: date(12), calendar: c), [.santa])
        XCTAssertEqual(Outfit.resolve([:], seasonal: true, stats: s, now: date(10), calendar: c), [.pumpkin])
        XCTAssertEqual(Outfit.resolve([:], seasonal: true, stats: s, now: date(7), calendar: c), [.sunglasses])
        XCTAssertEqual(Outfit.resolve([:], seasonal: true, stats: s, now: date(7, 10, 9), calendar: c), [.sunglasses, .coffee])
        XCTAssertEqual(Outfit.resolve([:], seasonal: true, stats: s, now: date(3), calendar: c), [])
        XCTAssertEqual(Outfit.resolve([:], seasonal: false, stats: s, now: date(12), calendar: c), [])
        // manual hat overrides December's Santa only for the hat slot
        let ch: [Slot: Choice] = [.hat: .item(.beanie)]
        XCTAssertEqual(Outfit.resolve(ch, seasonal: true, stats: s, now: date(12, 10, 9), calendar: c), [.beanie, .coffee])
        // "none" removes the seasonal item for that slot
        XCTAssertEqual(Outfit.resolve([.held: Choice.none], seasonal: true, stats: s, now: date(12, 10, 9), calendar: c), [.santa])
        // locked manual choice falls back to the season; wrong-slot item is ignored
        XCTAssertEqual(Outfit.resolve([.hat: .item(.crown)], seasonal: true, stats: s, now: date(12), calendar: c), [.santa])
        XCTAssertEqual(Outfit.resolve([.hat: .item(.coffee)], seasonal: false, stats: s, now: date(3), calendar: c), [])
        let choice = try! JSONDecoder().decode([String: Choice].self,
                                               from: JSONEncoder().encode(["hat": Choice.item(.wizard)]))
        XCTAssertEqual(choice["hat"], .item(.wizard))
    }
}

final class ActTests: XCTestCase {
    func testCelebrationSelection() {
        XCTAssertEqual(Celebration.pick(allDone: true, singleDone: true, finishedInWindow: 1), .party)
        XCTAssertEqual(Celebration.pick(allDone: true, singleDone: false, finishedInWindow: 4), .party)
        XCTAssertEqual(Celebration.pick(allDone: true, singleDone: true, finishedInWindow: 5), .bigParty)
        XCTAssertEqual(Celebration.pick(allDone: false, singleDone: true, finishedInWindow: 9), .fistPump)
        XCTAssertNil(Celebration.pick(allDone: false, singleDone: false, finishedInWindow: 9))
    }

    func testFinishLogWindow() {
        var log = FinishLog(); let t0 = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<5 { log.record(t0.addingTimeInterval(Double(i) * 600 * (i == 4 ? 1.25 : 1))) }
        XCTAssertEqual(log.count(t0.addingTimeInterval(3000)), 5)
        XCTAssertEqual(log.count(t0.addingTimeInterval(3000 + 3600)), 1, "older finishes fall out of the 60 min window")
    }

    func testActsPlayOnceAndEndAtRest() {
        for a in Act.allCases {
            let end = a.frame(at: a.duration)
            XCTAssertEqual(end.pose, ClawdSprite.Pose(), "\(a) ends in the rest pose")
            XCTAssertEqual(end.dx, 0); XCTAssertEqual(end.dy, 0); XCTAssertEqual(end.rotation, 0)
            XCTAssertTrue(end.props.isEmpty); XCTAssertNil(end.hue)
            XCTAssertEqual(a.frame(at: a.duration + 100), end, "\(a) clamps; no loop")
        }
        XCTAssertTrue(Act.party.frame(at: 0.3).extras.contains(.party))
        XCTAssertTrue(Act.bigParty.frame(at: 0.3).extras.contains(.trophy))
        XCTAssertEqual(Act.party.duration, 2.5); XCTAssertEqual(Act.fistPump.duration, 1.0)
        XCTAssertNotEqual(Act.backflip.frame(at: 0.5).rotation, 0)
    }

    let open = SurpriseGate(collapsed: true, anyActive: false, muted: false, quiet: false, reduceMotion: false)

    func testSchedulerGating() {
        var s = SurpriseScheduler(rng: SeededRNG(seed: 1))
        XCTAssertNotNil(s.roll(open))
        for g in [SurpriseGate(collapsed: false, anyActive: false, muted: false, quiet: false, reduceMotion: false),
                  SurpriseGate(collapsed: true, anyActive: true, muted: false, quiet: false, reduceMotion: false),
                  SurpriseGate(collapsed: true, anyActive: false, muted: true, quiet: false, reduceMotion: false),
                  SurpriseGate(collapsed: true, anyActive: false, muted: false, quiet: true, reduceMotion: false),
                  SurpriseGate(collapsed: true, anyActive: false, muted: false, quiet: false, reduceMotion: true)] {
            XCTAssertNil(s.roll(g))
        }
        for _ in 0..<1000 {
            let d = s.nextDelay()
            XCTAssertGreaterThanOrEqual(d, 20 * 60); XCTAssertLessThanOrEqual(d, 40 * 60)
        }
    }

    func testRarityDistributionSeeded() {
        var s = SurpriseScheduler(rng: SeededRNG(seed: 42))
        var counts: [Act: Int] = [:]
        let n = 200_000
        for _ in 0..<n { counts[s.roll(open)!, default: 0] += 1 }
        let ultra = Act.ultraRare.reduce(0) { $0 + (counts[$1] ?? 0) }
        XCTAssertEqual(Double(ultra) / Double(n), 1.0 / 200, accuracy: 0.001, "ultra-rare ~1/200")
        let regular = Double(n - ultra)
        let total = Double(Act.rareWeights.reduce(0) { $0 + $1.weight })
        XCTAssertEqual(Double(counts[.backflip] ?? 0) / regular, 3.0 / 8, accuracy: 0.01, "backflip ~37.5%")
        XCTAssertEqual(Act.rareWeights.first { $0.act == .backflip }?.weight, 3)
        for (a, w) in Act.rareWeights where a != .backflip {
            XCTAssertEqual(w, 1)
            XCTAssertEqual(Double(counts[a] ?? 0) / regular, 1 / total, accuracy: 0.01, "\(a)")
        }
        // deterministic for a seed
        var a = SurpriseScheduler(rng: SeededRNG(seed: 7)), b = SurpriseScheduler(rng: SeededRNG(seed: 7))
        XCTAssertEqual((0..<50).map { _ in a.roll(open) }, (0..<50).map { _ in b.roll(open) })
    }

    func testEyeDirectionFromPointerX() {
        XCTAssertEqual(EyeDirection.pose(pointerX: 100, spriteMidX: 200), "left")
        XCTAssertEqual(EyeDirection.pose(pointerX: 190, spriteMidX: 200), "open")
        XCTAssertEqual(EyeDirection.pose(pointerX: 300, spriteMidX: 200), "right")
    }
}

final class ClearingTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 2_000_000)

    func testRowClearHidesUntilANewerEvent() {
        var c = ClearedSessions()
        c.clear("a", at: t0)
        XCTAssertTrue(c.isHidden("a", lastEventAt: t0.addingTimeInterval(-5)))
        XCTAssertTrue(c.isHidden("a", lastEventAt: t0), "an event at the clear instant stays hidden")
        XCTAssertFalse(c.isHidden("b", lastEventAt: t0))
        XCTAssertFalse(c.isHidden("a", lastEventAt: t0.addingTimeInterval(1)), "new activity brings it back")
        XCTAssertTrue(c.clearedAt.isEmpty, "and the clear is forgotten")
        XCTAssertFalse(c.isHidden("a", lastEventAt: t0.addingTimeInterval(-5)))
    }

    func testClearAllNeverTouchesWorkingOrNeedsYou() {
        var c = ClearedSessions()
        let ids = c.clearAll([("w", .working), ("n", .needsYou), ("d", .done), ("i", .idle)], at: t0)
        XCTAssertEqual(Set(ids), ["d", "i"])
        XCTAssertFalse(c.isHidden("w", lastEventAt: t0)); XCTAssertFalse(c.isHidden("n", lastEventAt: t0))
        XCTAssertTrue(c.isHidden("d", lastEventAt: t0)); XCTAssertTrue(c.isHidden("i", lastEventAt: t0))
    }

    func testPersistenceIsBoundedAndExpiring() {
        var c = ClearedSessions()
        c.clear("old", at: t0)
        for i in 0..<(ClearedSessions.maxEntries + 50) { c.clear("s\(i)", at: t0.addingTimeInterval(Double(i))) }
        XCTAssertEqual(c.clearedAt.count, ClearedSessions.maxEntries)
        XCTAssertNil(c.clearedAt["old"], "oldest dropped first")
        XCTAssertNotNil(c.clearedAt["s\(ClearedSessions.maxEntries + 49)"])
        let back = try! JSONDecoder().decode(ClearedSessions.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
        var e = back; e.prune(t0.addingTimeInterval(ClearedSessions.keepFor + 10_000))
        XCTAssertTrue(e.clearedAt.isEmpty, "entries expire after keepFor")
    }
}

final class SweatTests: XCTestCase {
    func ev(_ kind: EventKind, _ extra: String = "") -> HookEvent {
        let s = #"{"session_id":"s1","hook_event_name":"\#(kind.rawValue)","tool_name":"Bash","tool_use_id":"t1"\#(extra)}"#
        return HookEvent.parsePayload(try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! JSONObject, pid: nil)!
    }

    func testErrorSignalsFromRealPayloadShapes() {
        // Claude Code 2.1.322 PostToolUseFailure shape: tool_name, tool_input, tool_use_id, error, is_interrupt, duration_ms
        let f = ev(.postToolUseFailure, #","error":"Exit code 1","is_interrupt":false,"duration_ms":40"#)
        XCTAssertEqual(f.kind, .postToolUseFailure); XCTAssertTrue(f.toolError)
        XCTAssertTrue(ev(.postToolUse, #","tool_response":{"is_error":true}"#).toolError)
        XCTAssertFalse(ev(.postToolUse, #","tool_response":{"stdout":"ok","error":null}"#).toolError)
        XCTAssertFalse(ev(.postToolUse).toolError)
        let line = #"{"type":"user","sessionId":"s1","timestamp":"2026-12-14T10:00:00.000Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"boom"}]}}"#
        let parsed = TranscriptParser.events(fromLine: Data(line.utf8))
        XCTAssertEqual(parsed.first?.toolError, true)
    }

    func testSweatsOnFailureAndStopsOnNextSuccess() {
        let store = SessionStore()
        store.apply(ev(.preToolUse))
        XCTAssertFalse(store.sessions["s1"]!.lastToolFailed)
        store.apply(ev(.postToolUseFailure, #","error":"boom""#))
        XCTAssertTrue(store.sessions["s1"]!.lastToolFailed)
        XCTAssertEqual(store.sessions["s1"]!.state, .working)
        store.apply(ev(.preToolUse)); XCTAssertTrue(store.sessions["s1"]!.lastToolFailed, "still sweating until a tool succeeds")
        store.apply(ev(.postToolUse))
        XCTAssertFalse(store.sessions["s1"]!.lastToolFailed)
    }
}

// MARK: - Round 3 audit regressions

final class AuditRound3Tests: XCTestCase {
    func cal() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal().date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    /// FAIL 1: housekeeping marks the new day at 00:01 (stats); the morning unlock must still wave.
    func testHelloDueOnFirstPresenceOfTheDayDespiteMidnightHousekeeping() {
        var stats = IslandStats(), hello = HelloDay()
        stats.noteDay(at(14, 22), calendar: cal()); hello.played(at(14, 22), calendar: cal())
        stats.noteDay(at(15, 0, 1), calendar: cal())                       // refresh() overnight
        XCTAssertFalse(hello.due(at(15, 3), userPresent: false, calendar: cal()), "display wake while locked: not yet")
        XCTAssertTrue(hello.due(at(15, 8), userPresent: true, calendar: cal()), "morning unlock waves")
        hello.played(at(15, 8), calendar: cal())
        XCTAssertFalse(hello.due(at(15, 13), userPresent: true, calendar: cal()), "once a day")
        XCTAssertTrue(hello.due(at(16, 7), userPresent: true, calendar: cal()))
        // gated out (Claude in front): not marked, so the next presence event that day can still wave
        let notPlayed = HelloDay(lastDay: "2026-12-15")
        XCTAssertTrue(notPlayed.due(at(16, 9), userPresent: true, calendar: cal()))
    }

    // FAIL 2: 7-10 rows in a scroll view; frames are reported unclipped.
    let shape = CGRect(x: 0, y: 0, width: 420, height: 32 + 34 + 6 * 64 + 8 + 20)
    var viewport: CGRect { CGRect(x: 0, y: 66, width: 420, height: 6 * 64 + 8) }      // header above, footer below
    func layout(rows n: Int, scrolled: CGFloat = 0, hovered: String? = nil, states: [SessionState]? = nil) -> ClickLayout {
        let rows = (0..<n).map { i in
            ClickLayout.Row(id: "s\(i)", frame: CGRect(x: 0, y: 66 + CGFloat(i) * 64 - scrolled, width: 420, height: 64),
                            state: states?[i] ?? .done)
        }
        let menu = CGRect(x: 380, y: 40, width: 20, height: 20), mute = CGRect(x: 330, y: 66 + 392 + 2, width: 70, height: 16)
        return ClickLayout(expanded: true, shape: shape, viewport: viewport, rows: rows,
                           clearFrame: CGRect(x: 320, y: 40, width: 50, height: 20), passThrough: [menu, mute])
    }

    func testOnlyThePreviewIconOpensAPreview() {
        let rows = (0..<3).map { i -> ClickLayout.Row in
            let f = CGRect(x: 0, y: 66 + CGFloat(i) * 64, width: 420, height: 64)
            return ClickLayout.Row(id: "s\(i)", frame: f, state: .done,
                                   previewIcon: CGRect(x: f.maxX - 36, y: f.midY - 11, width: 22, height: 22))
        }
        let L = ClickLayout(expanded: true, shape: shape, viewport: viewport, rows: rows, clearFrame: nil, passThrough: [])
        XCTAssertNil(L.previewRow(at: CGPoint(x: 200, y: 66 + 32)), "resting mid-row opens nothing")
        XCTAssertNil(L.previewRow(at: CGPoint(x: 40, y: 66 + 64 + 32)), "nor on the mascot")
        XCTAssertEqual(L.previewRow(at: CGPoint(x: 395, y: 66 + 64 + 32))?.id, "s1", "on the icon")
        XCTAssertEqual(L.previewRow(at: CGPoint(x: 382, y: 66 + 64 + 32))?.id, "s1", "a little slack around it")
        XCTAssertNotEqual(L.previewRow(at: CGPoint(x: 395, y: 66 + 64 + 2))?.id, "s0", "slack never reaches into the row above")
        let unknown = ClickLayout(expanded: true, shape: shape, viewport: viewport,
                                  rows: [ClickLayout.Row(id: "x", frame: rows[0].frame, state: .done)], clearFrame: nil, passThrough: [])
        XCTAssertNil(unknown.previewRow(at: CGPoint(x: 395, y: 66 + 32)), "no icon laid out yet: no preview")
    }

    func testFooterAndHeaderAreNotSwallowedByOffscreenRows() {
        for n in 7...10 {
            let L = layout(rows: n)
            XCTAssertEqual(L.route(CGPoint(x: 360, y: 468)), .passThrough, "\(n) rows: Mute menu")
            XCTAssertEqual(L.route(CGPoint(x: 60, y: 470)), .toggle, "\(n) rows: footer hint is not row 7")
            XCTAssertEqual(L.route(CGPoint(x: 200, y: 66 + 5 * 64 + 30)), .open("s5"), "\(n) rows: last visible row")
        }
        // scrolled by 2.5 rows: row 2 slides under the header, rows 8-9 come into view
        let L = layout(rows: 10, scrolled: 160)
        XCTAssertEqual(L.route(CGPoint(x: 390, y: 50)), .passThrough, "… menu, not the row under the header")
        XCTAssertEqual(L.route(CGPoint(x: 100, y: 50)), .toggle, "header title: not a hidden row")
        XCTAssertEqual(L.route(CGPoint(x: 340, y: 50)), .clear)
        XCTAssertEqual(L.route(CGPoint(x: 200, y: 70)), .open("s2"), "visible half of row 2")
        XCTAssertEqual(L.route(CGPoint(x: 200, y: 66 + 392 - 10)), .open("s8"))
        XCTAssertNil(L.row(at: CGPoint(x: 200, y: 40)))
    }

    func testRowCloseOnlyOnHoveredVisibleNonNeedsYouRows() {
        let states: [SessionState] = [.needsYou, .working, .done, .idle, .done, .done, .done]
        let close = { (i: Int) in CGPoint(x: 8, y: 66 + CGFloat(i) * 64 + 6) }
        XCTAssertEqual(layout(rows: 7, hovered: "s1", states: states).route(close(1)), .clearRow("s1"), "working rows keep the ✕")
        XCTAssertEqual(layout(rows: 7, hovered: "s0", states: states).route(close(0)), .open("s0"), "no ✕ on needs-you")
        XCTAssertEqual(layout(rows: 7, hovered: nil, states: states).route(close(2)), .clearRow("s2"),
                       "a click on the ✕ spot works even if the hover move was missed")
        XCTAssertEqual(layout(rows: 7, hovered: "s5", states: states).route(close(2)), .clearRow("s2"),
                       "stale hover on another row: the click point decides")
        // the zone stays inside its own row: 2 pt above row 3's top is row 2's body, not row 3's ✕
        XCTAssertEqual(layout(rows: 7, states: states).route(CGPoint(x: 8, y: 66 + 3 * 64 - 2)), .open("s2"))
        XCTAssertEqual(layout(rows: 7, states: states).route(CGPoint(x: 8, y: 66 + 3 * 64 + 1)), .clearRow("s3"))
        // and inside the visible list: row 0's zone does not reach up into the header
        XCTAssertNotEqual(layout(rows: 7, states: states).route(CGPoint(x: 8, y: 64)), .clearRow("s0"))
        let L = layout(rows: 7, states: states)
        for r in L.rows { if let z = L.closeZone(r) { XCTAssertTrue(r.frame.contains(z) && L.viewport!.contains(z), r.id) } }
        XCTAssertEqual(layout(rows: 7, hovered: "s2", states: states).route(CGPoint(x: 200, y: 66 + 2 * 64 + 30)), .open("s2"),
                       "elsewhere on a hovered row opens it")
        XCTAssertTrue(ClickLayout.hasClose(.working)); XCTAssertFalse(ClickLayout.hasClose(.needsYou))
    }

    /// The daily wave is not held back by Claude being frontmost (the user nearly always has it in
    /// front); mute / Focus / full screen / Reduce Motion / an invisible wing still stop it.
    func testHelloGateIgnoresClaudeFrontmost() {
        let claude = AlertContext(claudeFrontmost: true, focusOn: false, fullScreen: false)
        XCTAssertEqual(AlertGate.decide(claude), .show, "alerts show while Claude is in front (2026-12-14)")
        XCTAssertTrue(HelloDay.allowed(claude, muted: false, reduceMotion: false, wingVisible: true))
        XCTAssertFalse(HelloDay.allowed(claude, muted: true, reduceMotion: false, wingVisible: true))
        XCTAssertFalse(HelloDay.allowed(claude, muted: false, reduceMotion: true, wingVisible: true))
        XCTAssertFalse(HelloDay.allowed(claude, muted: false, reduceMotion: false, wingVisible: false))
        XCTAssertFalse(HelloDay.allowed(AlertContext(claudeFrontmost: false, focusOn: true, fullScreen: false),
                                        muted: false, reduceMotion: false, wingVisible: true))
        XCTAssertTrue(HelloDay.allowed(AlertContext(claudeFrontmost: true, focusOn: false, fullScreen: true),
                                       muted: false, reduceMotion: false, wingVisible: true), "Claude full screen is not quiet")
        XCTAssertFalse(HelloDay.allowed(AlertContext(claudeFrontmost: false, focusOn: false, fullScreen: true),
                                        muted: false, reduceMotion: false, wingVisible: true), "another full-screen app is")
        // denied -> not marked -> still due at the next calm moment that day
        let h = HelloDay(lastDay: "2026-12-14")
        XCTAssertTrue(h.due(at(15, 9), userPresent: true, calendar: cal()))
        XCTAssertTrue(h.due(at(15, 16), userPresent: true, calendar: cal()))
    }

    /// routeClick-level clipping: ✕ spots and rows scrolled out of the viewport never take a click.
    func testCloseSpotsAndRowsClippedToViewport() {
        let L = layout(rows: 10, scrolled: 160, hovered: nil)
        // row 2's top (and its ✕) is under the header after scrolling 160 pt
        XCTAssertNil(L.closeTarget(CGPoint(x: 8, y: 66 + 2 * 64 - 160 + 6)))
        XCTAssertNotEqual(L.route(CGPoint(x: 8, y: 66 + 2 * 64 - 160 + 6)), .clearRow("s2"))
        // row 3's ✕ is fully visible
        XCTAssertEqual(L.route(CGPoint(x: 8, y: 66 + 3 * 64 - 160 + 6)), .clearRow("s3"))
        // row 9 extends below the viewport: its hidden part (over the footer) is not a row
        let below = CGPoint(x: 200, y: 66 + 392 + 12)
        XCTAssertNil(L.row(at: below))
        XCTAssertEqual(L.route(below), .toggle)
        // no viewport reported yet (list just appearing): unclipped, still routes rows
        var noVP = layout(rows: 3); noVP.viewport = nil
        XCTAssertEqual(noVP.route(CGPoint(x: 200, y: 66 + 64 + 30)), .open("s1"))
        // collapsed rows are ignored entirely
        var collapsed = layout(rows: 3); collapsed.expanded = false
        XCTAssertEqual(collapsed.route(CGPoint(x: 8, y: 66 + 6)), .toggle)
    }

    func testCollapsedClickToggles() {
        let L = ClickLayout(expanded: false, shape: CGRect(x: 100, y: 0, width: 260, height: 32), viewport: nil, rows: [],
                            clearFrame: nil, passThrough: [])
        XCTAssertEqual(L.route(CGPoint(x: 150, y: 10)), .toggle)
        XCTAssertEqual(L.route(CGPoint(x: 50, y: 10)), .passThrough)
    }

    func ev(_ kind: EventKind, _ extra: String = "") -> HookEvent {
        let s = #"{"session_id":"s1","hook_event_name":"\#(kind.rawValue)","tool_name":"Bash","tool_use_id":"t1"\#(extra)}"#
        return HookEvent.parsePayload(try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! JSONObject, pid: nil)!
    }

    func testFalsyErrorFieldsAreNotFailures() {
        for v in [#""""#, "false", "null", "0", #""  ""#] {
            XCTAssertFalse(ev(.postToolUse, #","tool_response":{"error":"# + v + "}").toolError, "error: \(v)")
            XCTAssertFalse(ev(.postToolUse, #","tool_response":{"is_error":"# + v + "}").toolError, "is_error: \(v)")
        }
        XCTAssertTrue(ev(.postToolUse, #","tool_response":{"error":"boom"}"#).toolError)
        XCTAssertFalse(ev(.postToolUse, #","tool_response":{"error":{}}"#).toolError, "empty object")
        XCTAssertFalse(ev(.postToolUse, #","tool_response":{"error":[]}"#).toolError, "empty array")
        XCTAssertTrue(ev(.postToolUse, #","tool_response":{"error":["x"]}"#).toolError)
        XCTAssertTrue(ev(.postToolUse, #","tool_response":{"error":{"code":1}}"#).toolError)
    }

    func testSweatEndsWithTheTurn() {
        let store = SessionStore()
        store.apply(ev(.userPromptSubmit))
        store.apply(ev(.postToolUseFailure, #","error":"boom""#))
        XCTAssertTrue(store.sessions["s1"]!.lastToolFailed)
        store.apply(ev(.stop))
        XCTAssertFalse(store.sessions["s1"]!.lastToolFailed, "Stop ends the sweat")
        store.apply(ev(.postToolUseFailure, #","error":"boom""#))
        store.apply(ev(.userPromptSubmit))
        XCTAssertFalse(store.sessions["s1"]!.lastToolFailed, "a new prompt (text-only turn) does not sweat")
    }

    func testPartyFramesAreStable() {
        XCTAssertEqual(Act.party.frame(at: 0.2), Act.party.frame(at: 0.2))
        XCTAssertEqual(Act.party.frame(at: 0.2).dy, -1)
        XCTAssertEqual(Act.bigParty.frame(at: 0.1).extras, [.party, .trophy])
    }
}

import AppKit
import SwiftUI
import IslandCore

/// An act playing since a moment (see AppModel.play).
struct ActPlay: Equatable {
    var act: Act
    var since: Date
    /// The owner asked for it (Do a Trick), so a chat that already needed them doesn't stop it.
    var asked = false
}

extension Act {
    /// A new act replaces the playing one only if it is at least as important.
    var priority: Int {
        switch self {
        case .bigParty, .party: 3
        case .fistPump, .attention: 2
        case .waveHello: 1
        default: 0
        }
    }
    var isCelebration: Bool { self == .party || self == .bigParty || self == .fistPump }
}

/// Persistence for the personality features. Choices: UserDefaults (scratch suite for test
/// instances). Stats and cleared rows: small JSON files in Application Support (counts and session
/// ids only, no content).
enum Wardrobe {
    static let choicesKey = "wardrobe.choices", seasonalKey = "wardrobe.seasonal", helloKey = "hello.lastDay", movesKey = "moves.settings"
    static var statsURL: URL { AppPaths.support.appendingPathComponent("stats.json") }
    static var clearedURL: URL { AppPaths.support.appendingPathComponent("cleared.json") }

    static func loadChoices() -> [Slot: Choice] {
        guard let d = AppPaths.defaults.data(forKey: choicesKey),
              let raw = try? JSONDecoder().decode([String: Choice].self, from: d) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Slot(rawValue: k).map { ($0, v) } })
    }
    static func saveChoices(_ c: [Slot: Choice]) {
        let raw = Dictionary(uniqueKeysWithValues: c.map { ($0.key.rawValue, $0.value) })
        AppPaths.defaults.set(try? JSONEncoder().encode(raw), forKey: choicesKey)
    }
    static func loadSeasonal() -> Bool { AppPaths.defaults.object(forKey: seasonalKey) as? Bool ?? true }
    static func saveSeasonal(_ on: Bool) { AppPaths.defaults.set(on, forKey: seasonalKey) }

    static func loadMoves() -> MoveSettings {
        AppPaths.defaults.data(forKey: movesKey).flatMap { try? JSONDecoder().decode(MoveSettings.self, from: $0) } ?? MoveSettings()
    }
    static func saveMoves(_ m: MoveSettings) { AppPaths.defaults.set(try? JSONEncoder().encode(m), forKey: movesKey) }

    static func loadStats() -> IslandStats {
        (try? Data(contentsOf: statsURL)).flatMap { try? JSONDecoder().decode(IslandStats.self, from: $0) } ?? IslandStats()
    }
    static func loadCleared() -> ClearedSessions {
        var c = (try? Data(contentsOf: clearedURL)).flatMap { try? JSONDecoder().decode(ClearedSessions.self, from: $0) } ?? ClearedSessions()
        c.prune(Date())
        return c
    }
    static func write<T: Encodable>(_ v: T, to url: URL) {
        guard let d = try? JSONEncoder().encode(v) else { return }
        try? d.write(to: url, options: .atomic)
    }
}

/// Wardrobe data the Wardrobe window observes (separate from AppModel's per-session churn).
@MainActor
final class WardrobeState: ObservableObject {
    @Published var choices: [Slot: Choice] = Wardrobe.loadChoices()
    @Published var seasonalOn: Bool = Wardrobe.loadSeasonal()
    @Published var stats: IslandStats = Wardrobe.loadStats()
    @Published var worn: [Accessory] = []
    @Published var moves: MoveSettings = Wardrobe.loadMoves()
}

extension AppModel {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Some session's last tool failed and it is still going (Clawd sweats until a tool succeeds).
    var sweating: Bool {
        sessions.contains { $0.lastToolFailed && ($0.state == .working || $0.state == .needsYou) }
    }

    func startPersonality() {
        updateOutfit()
        scheduleSurprise()
        // Wave hello on the first unlock / wake of the day (and at launch on a new day).
        // Presence events: unlock (the user is there), wake / launch (only if the screen isn't locked).
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.helloIfNewDay(present: true) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.helloIfNewDay(present: !Self.screenLocked) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { self.helloIfNewDay(present: !Self.screenLocked) } }
        if AppPaths.isScratch { installTestHooks() }
    }

    // MARK: acts

    /// Plays an act once. Reduce Motion: celebrations show their items still (ActCritter), anything
    /// else is skipped.
    /// Returns whether the act started.
    @discardableResult
    func play(_ a: Act, asked: Bool = false) -> Bool {
        let now = Date()
        if let cur = act, now.timeIntervalSince(cur.since) < cur.act.duration, cur.act.priority > a.priority { return false }
        if Self.reduceMotion && !a.isCelebration { IslandLog.write("act \(a.rawValue) skipped (Reduce Motion)"); return false }
        IslandLog.write("act \(a.rawValue)")
        act = ActPlay(act: a, since: now, asked: asked)
        if Act.ultraRare.contains(a), !stats.sawUltraRare { stats.sawUltraRare = true; saveStats() }
        actTimer?.invalidate()
        let t = Timer(fire: now.addingTimeInterval(a.duration), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.act?.since == now else { return }
                self.act = nil                       // the act's TimelineView goes away: nothing redraws
                if a == .party || a == .bigParty { self.sleepyAfterCelebration = true }
                if self.moves.frequency == .nonstop { self.scheduleSurprise() }   // the pause counts from here
            }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        actTimer = t
        return true
    }

    /// Same gating as the done bulge: decision `.show` plays, anything else skips (no replay).
    func celebrate(allDone: Bool, singleDone: Bool, decision: AlertDecision) {
        let now = Date()
        let pick = Celebration.pick(allDone: allDone, singleDone: singleDone, finishedInWindow: finishLog.count(now))
        if allDone { IslandLog.write("celebration decision=\(decision) muted=\(isMuted) act=\(pick?.rawValue ?? "none")") }
        guard let pick else { return }
        if decision == .show {
            if pick == .bigParty { stats.noteBigDay(now); saveStats() }
            play(pick)
        } else if allDone {
            sleepyAfterCelebration = true
        }
    }

    /// Done transitions: counted (stats) and logged for the big-day rule.
    func noteFinishes(_ transitions: [StateChange]) {
        let done = transitions.filter { $0.to == .done && $0.from != nil && $0.from != .done && !$0.restored }.count
        guard done > 0 else { return }
        let now = Date()
        for _ in 0..<done { finishLog.record(now) }
        stats.finishedSessions += done
        saveStats()
    }

    func noteDayIfNeeded(_ now: Date = Date()) {
        guard now >= nextDayCheck else { return }
        let cal = Calendar.current
        nextDayCheck = cal.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        if stats.noteDay(now) { saveStats() }
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// The daily hello: due on the first presence event of a new day (`HelloDay`, separate from the
    /// day counting that housekeeping does at midnight); marked only when it was allowed to play.
    /// Called on presence events (unlock / wake / launch) and at every calm moment the app already
    /// notices (app switch, Space change, Focus change: `releaseHeldAlerts`), so a wave denied once
    /// is retried later that day. Cheap when not due (one string compare).
    func helloIfNewDay(present: @autoclosure () -> Bool) {
        noteDayIfNeeded()
        guard hello.lastDay != IslandStats.dayKeyToday(), !Self.reduceMotion, !isMuted,
              hello.due(Date(), userPresent: present()), !helloChecking else { return }
        helloChecking = true
        let input = Quiet.input()
        readQueue.async {
            let ctx = Quiet.context(input)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.helloChecking = false
                    let visible = self.mode != .expanded && self.layout.showTop && !self.layout.hidden
                    guard HelloDay.allowed(ctx, muted: self.isMuted, reduceMotion: Self.reduceMotion, wingVisible: visible),
                          self.hello.due(Date(), userPresent: true), self.play(.waveHello) else { return }
                    self.hello.played(Date())   // only once the wave actually started
                    AppPaths.defaults.set(self.hello.lastDay, forKey: Wardrobe.helloKey)
                }
            }
        }
    }

    /// Runs `body(calm)` after one off-main quiet check: calm = not muted and alerts would show.
    func whenCalm(_ body: @escaping @MainActor (Bool) -> Void) {
        let input = Quiet.input()
        readQueue.async {
            let ctx = Quiet.context(input)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    body(!self.isMuted && AlertGate.decide(ctx) == .show)
                }
            }
        }
    }

    // MARK: moves

    var moves: MoveSettings { wardrobe.moves }

    func setMoves(_ m: MoveSettings) {
        guard m != moves else { return }
        let sooner = m.frequency != moves.frequency
        wardrobe.moves = m
        Wardrobe.saveMoves(m)
        if let a = act, a.act.isMove, !a.asked, !m.isOn(a.act) { stopMove() }
        if sooner { scheduleSurprise() }   // a new pace starts now, not after the old wait
    }

    /// One one-shot timer until the next move (CLAUDE_ISLAND_SURPRISE_EVERY=<s> in a scratch instance
    /// for evidence runs). Nothing runs in between.
    func scheduleSurprise(after wait: TimeInterval? = nil) {
        surpriseTimer?.invalidate()
        let every = AppPaths.isScratch ? ProcessInfo.processInfo.environment["CLAUDE_ISLAND_SURPRISE_EVERY"].flatMap(Double.init) : nil
        // Nonstop while a chat works: a few seconds of typing between moves, so you can see it works.
        let typing = moves.frequency == .nonstop && sessions.contains { $0.state == .working }
        let delay = every ?? wait ?? (typing ? 3 : surprises.nextDelay(moves.frequency))
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.surpriseDue() }
        }
        t.tolerance = min(60, delay * 0.1)
        RunLoop.main.add(t, forMode: .common)
        surpriseTimer = t
    }

    nonisolated(unsafe) static var testSurprisesOff = false

    /// Collapsed with Clawd on show, and somebody could be looking.
    private var canMove: Bool {
        mode == .collapsed && layout.showTop && act == nil && !Self.reduceMotion
            && !Self.screenLocked && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    private func surpriseDue() {
        // Nonstop re-arms when the move ends (see `play`); until something plays, look again in 5 s.
        scheduleSurprise(after: moves.frequency == .nonstop ? 5 : nil)
        if Self.testSurprisesOff { return }
        // Ruled out without the quiet check (window list): nothing to play, muted, or a chat in the way.
        guard canMove, !moves.available(Date()).isEmpty, moveGate(calm: true).allows(whileWorking: moves.whileWorking) else { return }
        // Nonstop asks every few seconds: one quiet check (window list) covers 10 s of moves.
        if let q = lastCalm, Date().timeIntervalSince(q.at) < 10 { rollMove(calm: q.calm && !isMuted); return }
        let asOf = quietChanges
        whenCalm { [weak self] calm in
            guard let self, self.quietChanges == asOf else { return }   // changed meanwhile: next time
            if self.moves.frequency == .nonstop { self.lastCalm = (Date(), calm) }
            self.rollMove(calm: calm)
        }
    }

    /// Everything is looked at again here, right before playing (the quiet check ran in the background).
    private func rollMove(calm: Bool) {
        guard canMove else { return }
        if let a = surprises.roll(moveGate(calm: calm), moves, now: Date()) { play(a) }
    }

    private func moveGate(calm: Bool) -> SurpriseGate {
        SurpriseGate(collapsed: mode == .collapsed, needsYou: sessions.contains { $0.state == .needsYou },
                     working: sessions.contains { $0.state == .working }, muted: isMuted,
                     quiet: !calm, reduceMotion: Self.reduceMotion)
    }

    /// "Do a Trick": plays one of the switched-on moves right away, whatever the timing or mute (the
    /// owner asked). Returns it, nil if it can't play (Reduce Motion).
    @discardableResult
    func doTrick(_ wanted: Act? = nil) -> Act? {
        let on = moves.available(Date())
        guard let a = wanted ?? surprises.pick(from: on.isEmpty ? Act.moves.filter { $0.inSeason(Date()) } : on) else { return nil }
        if mode == .expanded { setMode(.collapsed) }   // Clawd is on the closed island
        return play(a, asked: true) ? a : nil
    }

    /// Alerts and an opening list come first: the move ends at once.
    func stopMove() {
        guard let a = act, a.act.isMove else { return }
        actTimer?.invalidate()
        act = nil
        if moves.frequency == .nonstop { scheduleSurprise(after: 5) }
    }

    // MARK: reactions

    /// Pointer near the collapsed island: eyes follow (nil = away). Publishes only on change.
    func look(pointerX: CGFloat?, spriteMidX: CGFloat) {
        let e = pointerX.map { EyeDirection.pose(pointerX: Double($0), spriteMidX: Double(spriteMidX)) }
        if e != lookEyes { lookEyes = e }
    }

    // MARK: wardrobe

    func choose(_ c: Choice, for slot: Slot) {
        choices[slot] = c
        Wardrobe.saveChoices(choices)
        updateOutfit()
    }

    func setSeasonal(_ on: Bool) {
        seasonalOn = on
        Wardrobe.saveSeasonal(on)
        updateOutfit()
    }

    /// Recomputes what Clawd wears, and re-arms one timer for the next seasonal boundary (11:00 for
    /// the coffee mug, midnight for months).
    func updateOutfit() {
        let now = Date()
        let w = Outfit.resolve(choices, seasonal: seasonalOn, stats: stats, now: now)
        if w != worn { worn = w }
        if w != wardrobe.worn { wardrobe.worn = w }
        outfitTimer?.invalidate()
        let cal = Calendar.current
        let next = [cal.nextDate(after: now, matching: DateComponents(hour: 11, minute: 0), matchingPolicy: .nextTime),
                    cal.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)]
            .compactMap { $0 }.min() ?? now.addingTimeInterval(3600)
        let t = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOutfit() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        outfitTimer = t
    }

    func saveStats() {
        Wardrobe.write(stats, to: Wardrobe.statsURL)
        updateOutfit()   // an unlock may change what a manual choice resolves to
    }

    // MARK: click routing (see IslandController.installMouseMonitors)

    /// What the views report, as the pure router's input (rows clipped to the list's viewport).
    var clickLayout: ClickLayout {
        ClickLayout(expanded: mode == .expanded, shape: layout.shape, viewport: listViewport,
                    rows: sessions.compactMap { s in rowFrames[s.id].map {
                        ClickLayout.Row(id: s.id, frame: $0, state: s.state, previewIcon: previewIconFrames[s.id])
                    } },
                    clearFrame: canClear ? clearButtonFrame : nil,
                    passThrough: Array(menuFrames.values), buttons: answerButtonFrames)
    }

    /// Handles a click at a panel-local point; false = not ours (menus, outside the shape).
    func routeClick(_ p: CGPoint) -> Bool {
        if mode == .whatsNew {
            guard layout.shape.contains(p) else { return false }
            if whatsNewButtonFrame?.insetBy(dx: -4, dy: -4).contains(p) == true { dismissWhatsNew() }
            return true   // the rest of the card swallows the click (reading it doesn't close it)
        }
        let route = clickLayout.route(p)
        if Self.debugFlag { IslandLog.write("click route=\(route) at=\(Int(p.x)),\(Int(p.y))") }
        switch route {
        case .passThrough: return false
        case .clearRow(let id): withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) { clearRow(id) }
        case .clear: tapClear()
        case .open(let id): if let s = sessions.first(where: { $0.id == id }) { open(s) }
        case .button(let key):
            if key.hasPrefix(NestBlock.keyPrefix) { toggleNest(String(key.dropFirst(NestBlock.keyPrefix.count))) }
            else { pressAnswerButton(key) }
        case .toggle: toggle()
        }
        return true
    }

    /// Header "Clear": first tap asks ("Clear All?"), second clears; reverts after 3 s or on close.
    func tapClear() {
        clearRevert?.cancel()
        if Self.debugFlag { IslandLog.write("clear button tap confirming=\(clearConfirming)") }
        let spring = Animation.spring(response: 0.38, dampingFraction: 0.85)
        if clearConfirming {
            clearConfirming = false
            withAnimation(spring) { clearAll() }
        } else {
            withAnimation(spring) { clearConfirming = true }
            let w = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { withAnimation(spring) { self?.clearConfirming = false } }
            }
            clearRevert = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
        }
    }

    // MARK: clearing

    var canClear: Bool { sessions.contains { ClearedSessions.sweepable($0.state) } }

    /// Removes one row from the island (the Claude session itself is not touched).
    func clearRow(_ id: String) {
        cleared.clear(id, at: Date())
        rowFrames[id] = nil
        previewIconFrames[id] = nil
        pointerMoved(nil)
        IslandLog.write("cleared row session=\(id)")
        saveCleared()
        refresh()
    }

    /// Header "Clear": every idle / done row (never working or needs-you).
    func clearAll() {
        let ids = cleared.clearAll(sessions.map { ($0.id, $0.state) }, at: Date())
        IslandLog.write("cleared \(ids.count) idle/done rows")
        saveCleared()
        refresh()
    }

    func saveCleared() { Wardrobe.write(cleared, to: Wardrobe.clearedURL) }

    // MARK: test hooks (scratch instances only)

    /// Distributed notifications for evidence runs, only when CLAUDE_ISLAND_SUPPORT is set:
    /// `.act` object = Act raw value; `.wear` object = "hat=santa" / "face=none" / "held=auto" /
    /// "seasonal=off" / "surprises=off" / "unlock=all"; `.wardrobe` opens the wardrobe window.
    private func installTestHooks() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.markveltre.ClaudeIsland.act"), object: nil, queue: .main) { [weak self] n in
            let a = (n.object as? String).flatMap(Act.init(rawValue:))
            MainActor.assumeIsolated { if let a { self?.play(a) } }
        }
        dnc.addObserver(forName: .init("com.markveltre.ClaudeIsland.wear"), object: nil, queue: .main) { [weak self] n in
            let parts = ((n.object as? String) ?? "").split(separator: "=").map(String.init)
            MainActor.assumeIsolated {
                guard let self, parts.count == 2 else { return }
                if parts[0] == "seasonal" { self.setSeasonal(parts[1] == "on"); return }
                if parts[0] == "surprises" { Self.testSurprisesOff = parts[1] == "off"; return }
                if parts == ["unlock", "all"] {   // scratch stats only: lets evidence runs show locked items
                    self.stats.finishedSessions = max(self.stats.finishedSessions, Unlocks.crownSessions)
                    self.stats.daysUsed = max(self.stats.daysUsed, Unlocks.wizardDays)
                    self.stats.bigDays = max(self.stats.bigDays, Unlocks.cowboyBigDays)
                    self.stats.sawUltraRare = true
                    self.saveStats(); return
                }
                guard let slot = Slot(rawValue: parts[0]) else { return }
                let c: Choice = parts[1] == "auto" ? .auto : parts[1] == "none" ? .none
                    : Accessory(rawValue: parts[1]).map { .item($0) } ?? .auto
                self.choose(c, for: slot)
            }
        }
        dnc.addObserver(forName: .init("com.markveltre.ClaudeIsland.wardrobe"), object: nil, queue: .main) { n in
            let close = (n.object as? String) == "close"
            MainActor.assumeIsolated { if close { WardrobeWindow.close() } else { WardrobeWindow.show() } }
        }
    }
}

extension IslandStats {
    static func dayKeyToday() -> String { dayKey(Date(), .current) }
}

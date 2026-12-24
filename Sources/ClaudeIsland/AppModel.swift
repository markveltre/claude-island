import AppKit
import SwiftUI
import IslandCore

enum IslandMode: Equatable { case collapsed, expanded, bulge, whatsNew }

/// The "what's new" card: what it says on top and the notes to list (newest first).
struct WhatsNewCard: Equatable {
    var headline: String
    var entries: [WhatsNewEntry]
}

struct Bulge: Equatable {
    var title: String
    var subtitle: String
    var state: SessionState
}

/// Main-thread model: owns the SessionStore, turns events into UI state and alerts.
@MainActor
final class AppModel: ObservableObject {
    /// Top-level rows. Child sessions (started from inside another session) are in `children`.
    @Published private(set) var sessions: [Session] = []
    /// Parent session id -> its child sessions (AppModel+Nesting.swift). Never alert, no dots.
    @Published var children: [String: [Session]] = [:]
    /// Parents whose helper list is unfolded.
    @Published var nestExpanded: Set<String> = []
    /// child id -> parent id (sticky while the child lives), and the link pass's bookkeeping.
    var nestLinks: [String: Nesting.Link] = [:]
    /// Children folded under a visible parent at the last refresh (they never alert).
    var foldedChildren: Set<String> = []
    var nestKey = ""
    var nestRunning = false
    @Published var mode: IslandMode = .collapsed
    @Published private(set) var bulge: Bulge?
    /// The what's-new card while mode == .whatsNew (kept after, so the shape can spring closed).
    @Published var whatsNew: WhatsNewCard?
    var whatsNewButtonFrame: CGRect?
    /// When the card opened (an unanswered card stops blocking a quiet install after a long idle).
    var whatsNewSince: Date?
    /// When a session was last seen Working or Needs you (updates install only after a quiet spell).
    var lastBusyAt: Date?
    @Published private(set) var pendingAlerts: [Bulge] = []
    /// When the list was last opened: done dots dim once seen.
    @Published private(set) var seenAt: Date?
    /// One-line "what it did" per done session (bulge + row), keyed by session id.
    @Published private(set) var summaries: [String: Summary] = [:]
    /// Row being previewed (hovered ~0.4 s) and the previews read so far.
    @Published private(set) var previewId: String?
    @Published private(set) var previews: [String: Preview] = [:]
    /// The quick key could not be registered (combination taken by another app).
    @Published var quickKeyUnavailable = false
    var onPreviewChange: (() -> Void)?
    /// The row under the cursor while the list is open. Fed by the controller's mouse monitor
    /// (SwiftUI's onHover doesn't fire reliably in a non-activating panel of an inactive app) and
    /// published only when it changes, so moving over the list doesn't re-render it per mouse event.
    @Published private(set) var hoveredRow: String?
    /// Row frames in panel coordinates, reported by the rows (not published).
    var rowFrames: [String: CGRect] = [:]
    /// Each row's preview icon, in the same coordinates. Resting on the icon (not the row) opens the preview.
    var previewIconFrames: [String: CGRect] = [:]
    /// The row whose preview icon is under the cursor.
    @Published private(set) var previewIconRow: String?
    var onQuickToggle: (() -> Void)?

    // MARK: answers (logic in AppModel+Answers.swift)
    /// Questions the answer hook is holding open, oldest first.
    @Published var answerRequests: [AnswerRequest] = []
    /// What the owner picked so far, per request id.
    @Published var answerDrafts: [String: AnswerDraft] = [:]
    /// Sessions whose answer was just sent (row shows "Sent"), until the session moves on.
    @Published var answersSent: [String: Date] = [:]
    /// Answer buttons' frames (panel coordinates), keyed "<request id>|<option index>" or "<request id>|send".
    var answerButtonFrames: [String: CGRect] = [:]
    /// The answer button under the cursor.
    @Published var hoveredButton: String?
    var answerWatcher: AnswerWatcher?
    /// Latest moment each session's question was settled outside the island (bounded by live sessions):
    /// a request file read after that moment's event is withdrawn on arrival.
    var answerSettled: [String: Date] = [:]
    /// The answer panels changed (the island's shape and the 1-4 keys follow).
    var onAnswersChange: (() -> Void)?

    func pointerMoved(_ p: CGPoint?) {
        // Only the visible part of a row counts (rows scrolled under the header / footer don't).
        let layout = clickLayout
        let id = p.flatMap { layout.row(at: $0)?.id }
        if id != hoveredRow { hoveredRow = id }
        let icon = p.flatMap { layout.previewRow(at: $0)?.id }
        if icon != previewIconRow { previewIconRow = icon }
        let button = p.flatMap { layout.button(at: $0) }
        if button != hoveredButton { hoveredButton = button }
    }
    private var quickCycle = QuickCycle()
    /// After an all-done celebration (shown or held) Clawd sleeps until work resumes.
    @Published var sleepyAfterCelebration = false
    private var celebration = CelebrationTracker()

    // MARK: personality state (logic in Personality.swift)
    /// The one-shot act playing now (celebration, surprise, reaction); nil = the normal mood.
    @Published var act: ActPlay?
    var actTimer: Timer?
    /// Eye pose while the pointer is near the collapsed island ("left" / "open" / "right").
    @Published var lookEyes: String?
    /// What Clawd wears right now (the wing re-renders on it).
    @Published var worn: [Accessory] = []
    /// Wardrobe choices, seasonal switch and stats live in their own object, so the Wardrobe window
    /// re-renders only on those (not on every session change).
    let wardrobe = WardrobeState()
    var choices: [Slot: Choice] { get { wardrobe.choices } set { wardrobe.choices = newValue } }
    var seasonalOn: Bool { get { wardrobe.seasonalOn } set { wardrobe.seasonalOn = newValue } }
    /// Counts only (finished sessions, days used, big days, ultra-rare seen); Application Support.
    var stats: IslandStats { get { wardrobe.stats } set { wardrobe.stats = newValue } }
    var outfitTimer: Timer?
    var hello = HelloDay(lastDay: AppPaths.defaults.string(forKey: Wardrobe.helloKey))
    var helloChecking = false
    var nextDayCheck = Date.distantPast
    var finishLog = FinishLog()
    var surprises = SurpriseScheduler(rng: SeededRNG(seed: UInt64(Date().timeIntervalSince1970 * 1000)))
    var surpriseTimer: Timer?
    /// The last quiet check, for Nonstop moves (see surpriseDue).
    var lastCalm: (at: Date, calm: Bool)?
    /// Counts app / Space / Focus changes: a quiet check that began before one is out of date.
    var quietChanges = 0
    /// Rows the user cleared from the island (the Claude sessions are untouched).
    var cleared: ClearedSessions = Wardrobe.loadCleared()
    /// Header Clear capsule: its frame (panel coordinates) and the "Clear All?" confirm state.
    var clearButtonFrame: CGRect?
    /// The list's visible rect and the AppKit menus' frames (panel coordinates), for click routing.
    var listViewport: CGRect?
    var menuFrames: [String: CGRect] = [:]
    @Published var clearConfirming = false
    var clearRevert: DispatchWorkItem?
    /// Quick mute: no bulges, chimes or celebration until then (UserDefaults, survives relaunch).
    @Published private(set) var muteUntil: Date? = Mute.load(AppPaths.defaults, now: Date())
    private var muteTimer: Timer?
    /// Transcript reads (previews, summaries): off the main thread, cached by file size + mtime.
    let readQueue = DispatchQueue(label: "island.transcript-tail", qos: .userInitiated)
    private let tails = TailCache()

    let store: SessionStore
    private var spool: SpoolReader?
    private var focusWatcher: FileWatcher?
    private var fallback: FallbackWatcher?
    private var housekeeping: Timer?
    private var bulgeTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// Moment of the latest real alert per session, so a flapping state can't spam chimes.
    private var lastAlert: [String: Date] = [:]
    var onModeChange: ((IslandMode) -> Void)?
    /// Click on the island (the controller's hover machine decides open / pin / close).
    var onClick: (() -> Void)?
    /// Called when the window shape may need to change (session count, periodic re-measure).
    var onSessionsChange: (() -> Void)?
    @Published var layout = IslandLayout()

    private static var historyURL: URL { AppPaths.support.appendingPathComponent("estimates.json") }
    /// Whole-request durations per folder (hashed), for "time left".
    private static var requestsURL: URL { AppPaths.support.appendingPathComponent("requests.json") }

    init() {
        let history = (try? Data(contentsOf: Self.historyURL))
            .flatMap { try? JSONDecoder().decode(EstimateHistory.self, from: $0) } ?? EstimateHistory()
        store = SessionStore(history: history)
        if let r = (try? Data(contentsOf: Self.requestsURL)).flatMap({ try? JSONDecoder().decode(RequestHistory.self, from: $0) }) {
            store.requests = r
        }
    }

    func start() {
        startPersonality()
        let spool = SpoolReader { [weak self] evs in
            MainActor.assumeIsolated { self?.ingest(evs, replay: false) }
        }
        spool.start()
        self.spool = spool
        startAnswers()

        scheduleMuteExpiry()
        let fb = FallbackWatcher(
            deliver: { [weak self] evs, replay in
                MainActor.assumeIsolated { self?.ingest(evs, replay: replay) }
            },
            deliverRegistry: { [weak self] entries in
                MainActor.assumeIsolated { self?.ingestRegistry(entries) }
            })
        fb.start()
        fallback = fb

        // Housekeeping: ghosts, done->idle, history save. Once a minute with generous tolerance.
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.housekeep() }
        }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        housekeeping = t

        // Focus has no public change notification; the DND store changing is the closest signal
        // (FSEvents still reports changes even where reading the file is blocked by privacy rules).
        focusWatcher = FileWatcher(paths: [AppPaths.dndDB.path], queue: .main, latency: 1) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseHeldAlerts() }
        }

        // When Focus / full-screen may have ended, release held alerts.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.screensDidWakeNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseHeldAlerts() }
            })
        }
    }

    func stop() {
        spool?.stop()
        answerWatcher?.stop()
        saveHistory()
    }

    // MARK: ingest

    /// Per-event log lines if `<support>/debug` existed at launch.
    static let debugFlag =
        FileManager.default.fileExists(atPath: AppPaths.support.appendingPathComponent("debug").path)

    func ingest(_ events: [HookEvent], replay: Bool) {
        if Self.debugFlag {
            for e in events where e.origin == .hook {
                IslandLog.write(String(format: "event t=%.3f session=%@ kind=%@", Date().timeIntervalSince1970, e.sessionId, e.rawName))
            }
        }
        var transitions: [StateChange] = []
        for e in events { transitions += store.apply(e) }
        withdrawAnswered(by: events)
        if !replay { noteFinishes(transitions.filter { !isNestedChild($0.sessionId) }) }
        refresh()
        processAlerts(replay ? [] : bulges(for: transitions))
        if store.historyDirty || store.requestsDirty { scheduleSave() }
    }

    func ingestRegistry(_ entries: [RegistryEntry]) {
        let tr = store.applyRegistry(entries)
        noteFinishes(tr.filter { $0.from != nil && !isNestedChild($0.sessionId) })
        refresh()
        processAlerts(bulges(for: tr.filter { $0.from != nil }))
        // An interrupted turn shows up as the registry going idle with no Stop; the file does not
        // change again after that, so look once more when the grace period is over.
        registryRecheck?.invalidate()
        registryRecheck = nil
        if let wait = store.interruptRecheck(entries) {
            let t = Timer(timeInterval: wait + 0.5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.ingestRegistry(entries) }
            }
            RunLoop.main.add(t, forMode: .common)
            registryRecheck = t
        }
    }
    private var registryRecheck: Timer?

    private var lastSkip: [String: Date] = [:]

    func refresh() {
        let oldCount = sessions.count
        let before = cleared
        let split = splitNested(store.ordered.filter { !cleared.isHidden($0.id, lastEventAt: $0.lastEventAt) })
        sessions = split.top
        if !children.isEmpty || !split.children.isEmpty {
            let counts = { (m: [String: [Session]]) in m.mapValues(\.count) }
            let reshape = counts(children) != counts(split.children)
            children = split.children
            if reshape { onAnswersChange?() }   // the list's extra height changed
        }
        if cleared != before { saveCleared() }
        updateNesting()
        noteDayIfNeeded()
        let skip = store.transcriptSkip
        if skip != lastSkip { lastSkip = skip; fallback?.setSkip(skip) }
        if sessions.count != oldCount { onSessionsChange?() }
        if let p = previewId, !sessions.contains(where: { $0.id == p }) { showPreview(nil) }   // ended or cleared
        if previews.keys.contains(where: { store.session($0) == nil }) { previews = previews.filter { store.session($0.key) != nil } }
        if rowFrames.count > sessions.count { rowFrames = rowFrames.filter { store.session($0.key) != nil } }
        if previewIconFrames.count > sessions.count { previewIconFrames = previewIconFrames.filter { store.session($0.key) != nil } }
        if sessions.contains(where: { $0.state == .working || $0.state == .needsYou }) {
            sleepyAfterCelebration = false
            lastBusyAt = Date()
        }
        // The wave shows at once; only a trick the owner asked for after a chat began waiting plays on.
        if let a = act, sessions.contains(where: { $0.state == .needsYou && (!a.asked || $0.stateSince > a.since) }) { stopMove() }
        if celebration.update(sessions, now: Date()) { celebrateRequested = true }
        ensureSummaries()
        pruneSentAnswers()
        scheduleCalmDown()
    }

    // MARK: last message (summary, preview)

    struct Summary { var since: Date; var text: String }
    struct Preview { var text: String; var at: Date?; var isQuestion = false }
    private var summarizing: Set<String> = []

    /// Computes the finished summary for done sessions that lack a current one, on `readQueue`.
    /// `processAlerts` hops through the same serial queue afterwards, so a done bulge finds it ready.
    private func ensureSummaries() {
        for s in sessions where s.state == .done && summaries[s.id]?.since != s.stateSince && !summarizing.contains(s.id) {
            summarizing.insert(s.id)
            let (id, since, msg, path, step) = (s.id, s.stateSince, s.lastMessage, s.transcriptPath, s.lastStep)
            readQueue.async { [tails] in
                let text = LastMessage.summary(lastMessage: msg ?? path.flatMap { tails.read($0)?.text }, stepLabel: step)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        self?.summarizing.remove(id)
                        self?.summaries[id] = Summary(since: since, text: text)
                    }
                }
            }
        }
        if summaries.count > sessions.count { summaries = summaries.filter { store.session($0.key) != nil } }
    }

    func summary(for s: Session) -> String? {
        guard s.state == .done, let x = summaries[s.id], x.since == s.stateSince else { return nil }
        return x.text
    }

    /// Hover preview: the question if it is waiting on one, else the last thing Claude said (read
    /// lazily, tail only, off main). Never logged.
    func showPreview(_ s: Session?) {
        guard s?.id != previewId else { return }
        previewId = s?.id
        onPreviewChange?()
        guard let s else { return }
        if s.state == .needsYou, let q = s.question {
            previews[s.id] = Preview(text: LastMessage.stripMarkdown(q), at: s.stateSince, isQuestion: true); return
        }
        let (id, path, msg, at) = (s.id, s.transcriptPath, s.lastMessage, s.lastEventAt)
        readQueue.async { [tails] in
            let r = path.flatMap { tails.read($0) }
            let text = (r?.text ?? msg).map { LastMessage.preview(LastMessage.stripMarkdown($0), lines: 6) }
            let p = Preview(text: text ?? "Nothing said yet.", at: r?.at ?? (msg == nil ? nil : at))
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.previews[id] = p } }
        }
    }

    // MARK: quick key

    func quickKey() {
        play(.attention)   // Clawd jumps to attention
        if let id = quickCycle.next(sessions, now: Date()), let s = store.session(id) {
            IslandLog.write("quickkey jump session=\(id)")
            Jump.go(s)
            if mode == .expanded { setMode(.collapsed) }
        } else {
            IslandLog.write("quickkey toggle (nothing needs you)")
            if let onQuickToggle { onQuickToggle() } else { setMode(mode == .expanded ? .collapsed : .expanded) }
        }
    }

    // MARK: animation budget

    /// A needs-you wave plays for this long, then holds a still frame (battery).
    static let waveFor: TimeInterval = StatusDots.needsYouPulseFor
    private var calmTimer: Timer?

    func shouldAnimate(_ s: Session, now: Date = Date()) -> Bool {
        switch s.state {
        case .working: return true
        case .needsYou: return now.timeIntervalSince(s.stateSince) < Self.waveFor
        case .done, .idle: return false
        }
    }

    /// One-shot timer at the next moment the views change on their own (a needs-you wave stopping,
    /// a dot's green moment ending), so they re-render once and stay still.
    private func scheduleCalmDown() {
        calmTimer?.invalidate()
        let now = Date()
        let wave = sessions.filter { $0.state == .needsYou }
            .map { $0.stateSince.addingTimeInterval(Self.waveFor) }
            .filter { $0 > now }.min()
        let green = ProgressRing.nextChange(sessions, now: now)
        let next = [wave, green].compactMap { $0 }.min()
        guard let next else { return }
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.objectWillChange.send()
                self?.scheduleCalmDown()
            }
        }
        t.tolerance = next == green ? 0.02 : 1   // the green moment is exactly ProgressRing.completeShowFor
        RunLoop.main.add(t, forMode: .common)
        calmTimer = t
    }

    private func housekeep() {
        store.relax()
        let gone = store.expireGhosts { ProcessTools.isAlive($0) }
        answerWatcher?.rescan()   // a hook killed outright leaves its request file behind
        lastAlert = lastAlert.filter { store.session($0.key) != nil }   // bounded by live sessions
        answerSettled = answerSettled.filter { store.session($0.key) != nil }
        updateNesting(force: true)   // a pid-less session's process may have shown up since
        if !gone.isEmpty { IslandLog.write("expired ghosts: \(gone.joined(separator: ", "))") }
        refresh()
        if celebrateRequested { processAlerts([]) }
        if store.historyDirty || store.requestsDirty { saveHistory() }
        onSessionsChange?()   // status items may have moved
    }

    // MARK: alerts

    /// Bulges for state changes worth an alert (rate-limited per session).
    private func bulges(for transitions: [StateChange]) -> [(id: String, bulge: Bulge)] {
        let now = Date()
        var out: [(id: String, bulge: Bulge)] = []
        for t in transitions {
            guard let to = t.to, to == .needsYou || to == .done, t.from != to, !t.restored,   // a restore is no news
                  let s = store.session(t.sessionId), !isNestedChild(s.id) else { continue }   // helpers never alert
            if t.from == nil && to == .done { continue }  // first sight of an already-finished session
            if let last = lastAlert[s.id], now.timeIntervalSince(last) < 2, to == .done { continue }
            lastAlert[s.id] = now
            out.append((s.id, Bulge(title: s.displayName,
                                    subtitle: to == .needsYou ? (s.attentionReason ?? "Needs you") : "",   // done: filled in by applyAlerts
                                    state: to)))
        }
        return out
    }

    /// Set by refresh when the all-done episode deserves a celebration; consumed by the next
    /// processAlerts (same gating as the done bulge; a held one is dropped, not replayed).
    private var celebrateRequested = false

    /// One quiet check per batch, computed off the main thread (window list + DND store), then:
    /// new alerts are shown / held / skipped, and held ones are released if it is no longer quiet.
    private func processAlerts(_ new: [(id: String, bulge: Bulge)]) {
        let celebrate = celebrateRequested
        celebrateRequested = false
        guard !new.isEmpty || !pendingAlerts.isEmpty || celebrate else { return }
        let input = Quiet.input()
        // Same serial queue as the summary reads, so summaries queued by refresh are ready here.
        readQueue.async {
            let ctx = Quiet.context(input)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in self?.applyAlerts(new, ctx, front: input.frontBundle, celebrate: celebrate) }
            }
        }
    }

    private func applyAlerts(_ new: [(id: String, bulge: Bulge)], _ ctx: AlertContext, front: String?, celebrate: Bool = false) {
        // Muted: everything is silent and nothing is held for later.
        let decision: AlertDecision = isMuted ? .skip : AlertGate.decide(ctx)
        let finished = new.filter { $0.bulge.state == .done }.count
        // Celebrations are silent and brief, so (unlike bulges and chimes) they still play while
        // the Claude app is in front. Mute, Focus and full screen still hold them.
        var partyCtx = ctx
        partyCtx.suppressWhenClaudeFrontmost = false
        let partyDecision: AlertDecision = isMuted ? .skip : AlertGate.decide(partyCtx)
        self.celebrate(allDone: celebrate, singleDone: finished > 0, decision: partyDecision)
        for (id, var b) in new {
            if b.state == .done {
                b.subtitle = store.session(id).map { summary(for: $0) ?? LastMessage.summary(lastMessage: $0.lastMessage, stepLabel: $0.lastStep) }
                    ?? "Finished"   // the session ended in the meantime
            }
            IslandLog.write("alert session=\(id) to=\(b.state.rawValue) decision=\(decision) muted=\(isMuted) claudeFrontmost=\(ctx.claudeFrontmost) focus=\(ctx.focusOn) fullScreen=\(ctx.fullScreen) front=\(front ?? "nil")")
            switch decision {
            case .show: show(b)
            case .hold: pendingAlerts.append(b)
            case .skip: break   // muted (or the optional Claude-frontmost rule): state/badge/list still update silently
            }
        }
        releaseHeldAlerts(decision)
    }

    // MARK: mute

    var isMuted: Bool { muteUntil.map { $0 > Date() } ?? false }

    var muteLabel: String {
        guard isMuted, let u = muteUntil else { return "Mute" }
        return "Muted until " + u.formatted(date: Calendar.current.isDateInToday(u) ? .omitted : .abbreviated, time: .shortened)
    }

    func mute(_ o: Mute.Option?) {
        let until = o.map { Mute.until($0, now: Date()) }
        muteUntil = until
        Mute.save(until, AppPaths.defaults)
        IslandLog.write("mute until=\(until.map { ISO8601DateFormatter().string(from: $0) } ?? "off")")
        if until != nil { stopMove() }
        if until != nil { pendingAlerts.removeAll() }   // held alerts are not replayed after a mute
        scheduleMuteExpiry()
    }

    /// One-shot timer at the mute's end (also called at launch for a persisted mute).
    func scheduleMuteExpiry() {
        muteTimer?.invalidate()
        guard let until = muteUntil else { return }
        let t = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.muteUntil = Mute.load(AppPaths.defaults, now: Date().addingTimeInterval(1))
                self.pendingAlerts.removeAll()
                IslandLog.write("mute ended")
            }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        muteTimer = t
    }

    /// Callers (applyAlerts, releaseHeldAlerts) have already dropped everything while muted.
    private func show(_ b: Bulge) {
        // The what's-new card stays until dismissed: hold the alert and show it afterwards.
        if mode == .whatsNew { pendingAlerts.append(b); return }
        let soundName = b.state == .needsYou ? "Tink" : "Glass"
        if let snd = NSSound(named: NSSound.Name(soundName)) {
            snd.volume = 0.35
            snd.play()
        }
        guard mode != .expanded else { return }   // list is open: the row itself shows it
        stopMove()                                // also when a bulge is already up
        bulge = b
        setMode(.bulge)
        bulgeTimer?.invalidate()
        bulgeTimer = Timer.scheduledTimer(withTimeInterval: 3.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode == .bulge else { return }
                self.setMode(.collapsed)
            }
        }
    }

    /// Re-checks quiet (off main) and releases held alerts if it is no longer quiet.
    func releaseHeldAlerts() {
        quietChanges += 1
        lastCalm = nil      // what was calm may not be any more (a full-screen video, Focus)
        processAlerts([])
        helloIfNewDay(present: !Self.screenLocked)   // a calm moment: retry a denied daily wave
    }

    private func releaseHeldAlerts(_ decision: AlertDecision) {
        guard !pendingAlerts.isEmpty else { return }
        if isMuted { pendingAlerts.removeAll(); return }
        switch decision {
        case .hold: return
        case .skip: pendingAlerts.removeAll(); return   // now looking at Claude: no replay
        case .show: break
        }
        let held = pendingAlerts
        pendingAlerts.removeAll()
        if held.count == 1 { show(held[0]); return }
        let needs = held.filter { $0.state == .needsYou }.count
        show(Bulge(title: "\(held.count) updates while you were away",
                   subtitle: needs > 0 ? "\(needs) need you" : "All finished",
                   state: needs > 0 ? .needsYou : .done))
    }

    // MARK: UI intents

    func setMode(_ m: IslandMode) {
        guard m != mode else { return }
        if m == .expanded { pendingAlerts.removeAll() }   // the user is looking now
        if m != .expanded, clearConfirming { clearRevert?.cancel(); clearConfirming = false }
        if mode == .expanded { seenAt = Date(); showPreview(nil) }   // closing the list: everything in it was seen
        if m != .bulge { bulgeTimer?.invalidate() }
        if Self.debugFlag { IslandLog.write("mode \(mode) -> \(m)") }
        mode = m
        if m != .collapsed { stopMove() }
        onModeChange?(m)
    }

    func toggle() {
        if let onClick { onClick() } else { setMode(mode == .expanded ? .collapsed : .expanded) }
    }

    func open(_ s: Session) {
        if Self.debugFlag { IslandLog.write("open row session=\(s.id)") }
        Jump.go(s)
        setMode(.collapsed)
    }

    // MARK: derived

    var headline: Session? { sessions.first }

    func estimate(for s: Session, now: Date) -> TimeLeft? { store.timeLeft(for: s, now: now) }

    // MARK: persistence

    private var saveScheduled = false
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                self?.saveScheduled = false
                self?.saveHistory()
            }
        }
    }

    private func saveHistory() {
        if let d = try? JSONEncoder().encode(store.history) {
            try? d.write(to: Self.historyURL, options: .atomic)
            store.markHistorySaved()
        }
        if store.requestsDirty, let d = try? JSONEncoder().encode(store.requests) {
            try? d.write(to: Self.requestsURL, options: .atomic)
            store.markRequestsSaved()
        }
    }
}

/// Tail reads of transcripts, cached per path by size + mtime. Used only on AppModel.readQueue.
final class TailCache: @unchecked Sendable {
    private var cache: [String: (size: UInt64, mtime: Date, value: (text: String, at: Date?)?)] = [:]

    func read(_ path: String) -> (text: String, at: Date?)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (a[.size] as? NSNumber)?.uint64Value, let mtime = a[.modificationDate] as? Date else { return nil }
        if let c = cache[path], c.size == size, c.mtime == mtime { return c.value }
        // Nothing complete within 2 MB (still writing one huge reply): keep showing the previous one.
        let v = LastMessage.read(path: path) ?? cache[path]?.value
        if cache.count > 64 { cache.removeAll() }
        cache[path] = (size, mtime, v)
        return v
    }
}

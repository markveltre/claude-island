import Foundation

/// Hover-to-open logic for the island (pure; the app feeds it mouse samples and fires `deadline`).
///
/// - Opens after the cursor has dwelt in the trigger zone (the island + a small margin) for `dwell`,
///   so sweeping through the menu bar does not open it.
/// - While a full-screen app hides the menu bar, the cursor at the top is usually just revealing it:
///   only open if the cursor stays (nearly) still for `stillDwell`.
/// - Never opens on hover with a mouse button down (dragging windows near the top) or with no sessions.
/// - Closes `leaveDelay` after the cursor leaves the open panel, unless pinned by a click.
/// - Click: closed -> open + pinned; open by hover -> pinned; pinned -> closed. Clicking elsewhere
///   closes (`dismiss`). The quick key uses `toggle`: open (either way) -> closed.
public struct HoverMachine: Sendable {
    public struct Config: Sendable {
        public var dwell: TimeInterval = 0.13
        public var stillDwell: TimeInterval = 0.35
        public var stillRadius: Double = 4
        public var leaveDelay: TimeInterval = 0.35
        public init() {}
    }

    public enum Action: Equatable, Sendable { case open, close }

    public struct Sample: Sendable {
        public var x: Double, y: Double
        public var inTrigger: Bool      // inside the island or its proximity margin
        public var inOpenArea: Bool     // inside the open panel (+ margin); ignored while closed
        public var buttonDown: Bool
        public var hasSessions: Bool
        public var menuBarHidden: Bool  // full-screen space: menu bar slides in on hover
        public init(x: Double, y: Double, inTrigger: Bool, inOpenArea: Bool, buttonDown: Bool,
                    hasSessions: Bool, menuBarHidden: Bool) {
            self.x = x; self.y = y; self.inTrigger = inTrigger; self.inOpenArea = inOpenArea
            self.buttonDown = buttonDown; self.hasSessions = hasSessions; self.menuBarHidden = menuBarHidden
        }
    }

    public var config: Config
    public private(set) var isOpen = false
    public private(set) var pinned = false
    /// When `tick` should be called next (dwell or leave timer), nil if nothing is pending.
    public private(set) var deadline: Date?

    private var dwellStart: Date?
    private var dwellAnchor: (x: Double, y: Double) = (0, 0)
    private var dwellNeeded: TimeInterval = 0

    public init(config: Config = Config()) { self.config = config }

    /// Feed one mouse sample. Returns an action to apply now, if any.
    public mutating func mouse(_ s: Sample, at now: Date) -> Action? {
        if isOpen {
            guard !pinned else { return nil }
            if s.inOpenArea { deadline = nil; return nil }
            if deadline == nil { deadline = now.addingTimeInterval(config.leaveDelay) }
            return tick(at: now)
        }
        guard s.inTrigger, !s.buttonDown, s.hasSessions else { cancelDwell(); return nil }
        let moved = abs(s.x - dwellAnchor.x) > config.stillRadius || abs(s.y - dwellAnchor.y) > config.stillRadius
        if dwellStart == nil || (s.menuBarHidden && moved) {
            dwellStart = now
            dwellAnchor = (s.x, s.y)
            dwellNeeded = s.menuBarHidden ? config.stillDwell : config.dwell
            deadline = now.addingTimeInterval(dwellNeeded)
        }
        return tick(at: now)
    }

    /// Call at (or after) `deadline`.
    public mutating func tick(at now: Date) -> Action? {
        guard let d = deadline, now.addingTimeInterval(0.001) >= d else { return nil }   // timers fire a hair early
        deadline = nil
        if isOpen {
            guard !pinned else { return nil }
            isOpen = false
            return .close
        }
        guard dwellStart != nil else { return nil }
        dwellStart = nil
        isOpen = true
        return .open
    }

    /// Click on the island.
    public mutating func click() -> Action? {
        cancelDwell()
        if !isOpen { isOpen = true; pinned = true; return .open }
        if !pinned { pinned = true; deadline = nil; return nil }
        isOpen = false; pinned = false
        return .close
    }

    /// Quick key: any open island closes; a closed one opens pinned.
    public mutating func toggle() -> Action? {
        isOpen ? dismiss() : click()
    }

    /// Click elsewhere, or the app closed the island itself (e.g. after opening a session).
    public mutating func dismiss() -> Action? {
        cancelDwell()
        pinned = false
        guard isOpen else { return nil }
        isOpen = false
        return .close
    }

    private mutating func cancelDwell() {
        dwellStart = nil
        if !isOpen { deadline = nil }
    }
}

/// The right-wing status dots: one per session, most urgent first.
public struct StatusDot: Equatable, Sendable {
    public var state: SessionState
    /// Done dots are bright until seen (list opened) or 2 minutes old, then dim.
    public var fresh: Bool
    /// Pulses: needs you for its first `needsYouPulseFor` seconds, then steady amber. Working dots are
    /// steady orange (the sprite already animates while working).
    public var animating: Bool = false
    /// Current-turn task-list progress (nil: plain dot). `.complete` = the brief green full dot.
    public var progress: ProgressRing? = nil

    /// Drawn size: progress dots are a little bigger so the fill reads.
    public var size: Double { progress == nil ? StatusDots.dotSize : StatusDots.progressDotSize }
}

public enum StatusDots {
    public static let dotSize: Double = 6
    public static let progressDotSize: Double = 8
    public static let spacing: Double = 4
    public static let overflowWidth: Double = 15   // room for a tiny "+N"
    public static let maxDots = 4
    public static let doneFreshFor: TimeInterval = 120
    /// Same budget as the sprite's needs-you wave (battery: a session waiting overnight stays still).
    public static let needsYouPulseFor: TimeInterval = 60

    public static func animates(_ s: Session, now: Date) -> Bool {
        switch s.state {
        case .working: false
        case .needsYou: now.timeIntervalSince(s.stateSince) < needsYouPulseFor
        case .done, .idle: false
        }
    }

    /// Dots that fit `width`; `overflow` sessions are summarised as "+N". Fewer dots are shown
    /// rather than overlapping; if not even one dot + "+N" fits, just the most important dot.
    public static func layout(_ sessions: [Session], width: Double, seenAt: Date?, now: Date)
        -> (dots: [StatusDot], overflow: Int) {
        let sorted = sessions.sorted {
            $0.state != $1.state ? $0.state < $1.state : $0.lastEventAt > $1.lastEventAt
        }
        let all = sorted.map { s in
            StatusDot(state: s.state,
                      fresh: s.state != .done || (now.timeIntervalSince(s.stateSince) < doneFreshFor
                                                  && (seenAt.map { s.stateSince > $0 } ?? true)),
                      animating: animates(s, now: now),
                      progress: ProgressRing.ring(for: s, now: now))
        }
        guard !all.isEmpty else { return ([], 0) }
        func need(_ n: Int, overflow: Bool) -> Double {
            all.prefix(n).reduce(0) { $0 + $1.size } + Double(max(n - 1, 0)) * spacing
                + (overflow ? spacing + overflowWidth : 0)
        }
        var n = min(all.count, maxDots)
        while n > 1 && need(n, overflow: n < all.count) > width { n -= 1 }
        if n == 1 && need(1, overflow: all.count > 1) > width { return ([all[0]], 0) }
        return (Array(all.prefix(n)), all.count - n)
    }

    /// "3 sessions, 1 needs you, 2 working"
    public static func accessibilityLabel(_ sessions: [Session]) -> String {
        let n = sessions.count
        var parts = ["\(n) session\(n == 1 ? "" : "s")"]
        let needs = sessions.filter { $0.state == .needsYou }.count
        let working = sessions.filter { $0.state == .working }.count
        let done = sessions.filter { $0.state == .done }.count
        if needs > 0 { parts.append("\(needs) need\(needs == 1 ? "s" : "") you") }
        if working > 0 { parts.append("\(working) working") }
        if done > 0 { parts.append("\(done) finished") }
        let lists = sessions.filter { $0.progress.hasCurrent && $0.state != .done }
            .map { "\($0.displayName) \($0.progress.turnDone) of \($0.progress.turnTotal) steps" }
        return parts.joined(separator: ", ") + (lists.isEmpty ? "" : "; " + lists.joined(separator: ", "))
    }
}

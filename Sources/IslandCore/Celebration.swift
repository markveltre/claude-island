import Foundation

/// "Everything's done" celebration trigger. Fed every session snapshot; returns true once per
/// all-done episode when the work was big enough to deserve it: at least 2 sessions active in the
/// last 10 minutes, or one active stretch of at least 2 minutes. Re-arms only once something is
/// working (or needs you) again.
public struct CelebrationTracker: Sendable {
    public static let recentWindow: TimeInterval = 10 * 60
    public static let longRun: TimeInterval = 2 * 60

    public private(set) var armed = false
    private var armedAt = Date.distantPast
    /// Per session: its latest active stretch (working / needs you), kept 10 minutes after it ends.
    private var stretches: [String: (start: Date, lastActive: Date, ended: Bool)] = [:]

    public init() {}

    public mutating func update(_ sessions: [Session], now: Date) -> Bool {
        var anyActive = false
        for s in sessions {
            // A turn the user stopped is not an achievement: it never counts toward a celebration.
            if s.interrupted && s.state == .idle { stretches.removeValue(forKey: s.id); continue }
            // Helpers asking over a finished chat are no new activity: answering them restores the
            // finished row, which must not end (and celebrate) a second episode.
            let active = s.state == .working || (s.state == .needsYou && !s.onlyHelpersAsk)
            if active {
                anyActive = true
                let r = stretches[s.id]
                let start = (r == nil || r!.ended) ? s.stateSince : r!.start
                stretches[s.id] = (start, now, false)
            } else if var r = stretches[s.id], !r.ended {
                r.ended = true
                r.lastActive = max(r.lastActive, s.stateSince)   // it was active until it stopped
                stretches[s.id] = r
            }
        }
        stretches = stretches.filter { now.timeIntervalSince($0.value.lastActive) <= Self.recentWindow }
        if anyActive {
            if !armed { armed = true; armedAt = now }
            return false
        }
        guard armed, sessions.contains(where: { $0.state == .done }) else { return false }
        // All done: the episode ends here, celebrated or not.
        armed = false
        let recent = stretches.count
        let longest = stretches.values.filter { $0.lastActive >= armedAt }
            .map { $0.lastActive.timeIntervalSince($0.start) }.max() ?? 0
        return recent >= 2 || longest >= Self.longRun
    }
}

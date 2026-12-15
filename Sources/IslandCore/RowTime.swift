import Foundation
import CryptoKit

/// Friendly durations: "21s", "4m 10s", "1h 5m"; spoken forms for VoiceOver.
public enum TimeText {
    /// Precise: seconds under an hour ("21s", "4m 10s", "4m"), minutes above ("1h 5m", "2h").
    public static func short(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        let m = (s % 3600) / 60
        return m == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(m)m"
    }

    /// Coarse (for waiting / idle, which need no seconds once past a minute): "21s", "3m", "1h 5m".
    public static func coarse(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return short(Double(s))
    }

    /// "21 seconds", "4 minutes 10 seconds", "1 hour 5 minutes".
    public static func spoken(_ t: TimeInterval, coarse: Bool = false) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        func unit(_ n: Int, _ w: String) -> String { "\(n) \(w)\(n == 1 ? "" : "s")" }
        if s < 60 { return unit(s, "second") }
        if s < 3600 {
            let sec = s % 60
            return coarse || sec == 0 ? unit(s / 60, "minute") : unit(s / 60, "minute") + " " + unit(sec, "second")
        }
        let m = (s % 3600) / 60
        return m == 0 ? unit(s / 3600, "hour") : unit(s / 3600, "hour") + " " + unit(m, "minute")
    }
}

/// The time column of a row: what it says, how VoiceOver says it, and whether it ticks.
public struct RowClock: Equatable, Sendable {
    public var text: String
    public var spoken: String
    public var ticks: Bool

    /// Only working and needs-you rows count seconds; finished / idle rows change at most once a minute.
    public static func ticks(_ s: Session) -> Bool { s.state == .working || s.state == .needsYou }

    /// The time to draw row `s` at: `now` for ticking rows, else `now` floored to the minute, so a
    /// finished or idle row's inputs (and so its drawing) do not change every second.
    public static func drawTime(_ s: Session, now: Date) -> Date {
        ticks(s) ? now : Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    /// Working: the request's running time (ticking). Needs you: "waiting 3m". Finished: the frozen
    /// total ("took 4m 12s"). Idle: "idle 25m" (minutes only, so it changes once a minute).
    public static func make(_ s: Session, now: Date) -> RowClock? {
        switch s.state {
        case .working:
            let t = now.timeIntervalSince(s.requestStartedAt ?? s.stateSince)
            return RowClock(text: TimeText.short(t), spoken: "running for " + TimeText.spoken(t), ticks: true)
        case .needsYou:
            let t = now.timeIntervalSince(s.stateSince)
            return RowClock(text: "waiting " + TimeText.coarse(t), spoken: "waiting for " + TimeText.spoken(t, coarse: true), ticks: true)
        case .done:
            guard let took = s.lastRequestSeconds else { return nil }
            return RowClock(text: "took " + TimeText.short(took), spoken: "took " + TimeText.spoken(took), ticks: false)
        case .idle:
            let t = now.timeIntervalSince(s.stateSince)
            guard t >= 60 else { return RowClock(text: "idle", spoken: "idle", ticks: false) }
            return RowClock(text: "idle " + TimeText.coarse(t), spoken: "idle for " + TimeText.spoken(t, coarse: true), ticks: false)
        }
    }
}

/// How long whole requests (prompt to finish) took, per project folder: durations only, the folder
/// stored as a keyed hash (HMAC-SHA256 with a random per-install salt kept in the same local file),
/// so the file alone cannot be checked against guessed paths. Bounded: `keep` per folder,
/// `maxFolders` folders (oldest out).
public struct RequestHistory: Codable, Equatable, Sendable {
    public static let keep = 20
    public static let maxFolders = 200
    public static let minSamples = 3

    public private(set) var samples: [String: [Double]] = [:]
    /// Folder keys, least recently recorded first.
    public private(set) var order: [String] = []
    /// Random per-install salt (hex), made on first use.
    public private(set) var salt: String

    public init() { salt = Self.newSalt() }

    private enum CodingKeys: String, CodingKey { case samples, order, salt }

    /// A file without a salt (written before salting) is dropped: its keys cannot be matched any more.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let salt = try c.decodeIfPresent(String.self, forKey: .salt), salt.count >= 32 {
            self.salt = salt
            samples = try c.decodeIfPresent([String: [Double]].self, forKey: .samples) ?? [:]
            order = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        } else {
            self.salt = Self.newSalt()
        }
    }

    static func newSalt() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }

    /// HMAC-SHA256(salt, folder path), first 16 bytes, hex.
    public func key(_ folder: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(folder.utf8), using: SymmetricKey(data: Data(salt.utf8)))
        return Data(mac).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public mutating func record(folder: String, seconds: Double) {
        guard !folder.isEmpty, seconds.isFinite, seconds >= 3, seconds < 6 * 3600 else { return }
        let k = key(folder)
        var list = samples[k] ?? []
        list.append(seconds.rounded())
        if list.count > Self.keep { list.removeFirst(list.count - Self.keep) }
        samples[k] = list
        order.removeAll { $0 == k }
        order.append(k)
        while order.count > Self.maxFolders { samples[order.removeFirst()] = nil }
    }

    public func median(folder: String?) -> Double? {
        guard let folder, let list = samples[key(folder)], list.count >= Self.minSamples else { return nil }
        return EstimateHistory.median(list)
    }
}

/// Time left for the whole request on a working row.
public enum TimeLeft: Equatable, Sendable {
    case left(TimeInterval)
    case almostDone

    /// Longest estimate worth showing; anything above is a guess too wild to print.
    public static let cap: TimeInterval = 4 * 3600

    /// - Task list (this request's, >= 1 item completed): time per completed item x items left,
    ///   blended with the folder's typical request length (weighted by how far the list is).
    /// - Else the folder's median request length minus the time so far ("almost done" once past it,
    ///   nothing once far past it).
    /// - Else the current step's typical remaining time.
    public static func estimate(elapsed: TimeInterval, done: Int, total: Int,
                                folderMedian: TimeInterval?, stepRemaining: TimeInterval?) -> TimeLeft? {
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        var out: TimeLeft?
        if total > 0, done >= 1 {
            if done >= total { return .almostDone }
            let rate = elapsed / Double(done) * Double(total - done)
            var left = rate
            if let m = folderMedian, m > elapsed {
                let w = Double(done) / Double(total)
                left = w * rate + (1 - w) * (m - elapsed)
            }
            out = .left(left)
        } else if let m = folderMedian, m > 0 {
            if m > elapsed { out = .left(m - elapsed) }
            else if elapsed < 2 * m { out = .almostDone }
        } else if let r = stepRemaining, r > 0 {
            out = .left(r)
        }
        if case .left(let l)? = out, !(l.isFinite && l <= cap) { return nil }
        return out
    }

    /// "<1 min left", "~3 min left", "~1 hr left", "~1.5 hr left", "almost done".
    public var text: String {
        switch self {
        case .almostDone: return "almost done"
        case .left(let t):
            if t < 60 { return "<1 min left" }
            if t < 3600 - 30 { return "~\(max(1, Int((t / 60).rounded()))) min left" }
            let halves = (t / 1800).rounded() / 2
            return halves == halves.rounded() ? "~\(Int(halves)) hr left" : "~\(String(format: "%.1f", halves)) hr left"
        }
    }

    public var spoken: String {
        switch self {
        case .almostDone: return "almost done"
        case .left(let t): return t < 60 ? "less than a minute left" : "about " + text.dropFirst().replacingOccurrences(of: "min", with: "minutes").replacingOccurrences(of: "hr", with: "hours")
        }
    }
}

/// Row wording rules.
public enum RowText {
    /// Plain state names: Working / Needs you / Finished / Idle.
    public static func state(_ s: SessionState) -> String {
        switch s {
        case .working: "Working"
        case .needsYou: "Needs you"
        case .done: "Finished"
        case .idle: "Idle"
        }
    }

    /// The folder adds nothing when the title already is it ("t1-88" in folder "t1", "web-app" in "web-app").
    public static func showsFolder(title: String, folder: String) -> Bool {
        let t = title.lowercased(), f = folder.lowercased()
        guard !f.isEmpty, f != "?" else { return false }
        if t == f { return false }
        guard t.hasPrefix(f), let next = t.dropFirst(f.count).first else { return true }
        return next.isLetter   // "t1-88" / "t1 fix": same folder; "tools" in "t": different word
    }

    /// Middle truncation keeps both ends of a file path; prose reads better cut at the end.
    public static func isPathLike(_ text: String) -> Bool {
        text.split(separator: " ").contains { $0.filter { $0 == "/" }.count >= 2 }
    }

    /// "folder · detail", either part optional.
    public static func detailLine(folder: String?, detail: String) -> String {
        [folder, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    /// "2 of 5 steps".
    public static func steps(done: Int, total: Int) -> String { "\(done) of \(total) step\(total == 1 ? "" : "s")" }
}

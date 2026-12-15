import Foundation

/// "What's new" notes, bundled in the app (Resources/WhatsNew.json) so the card works offline.
/// scripts/release.sh requires an entry for the version it releases and builds the release notes and
/// the appcast description from it.
public struct WhatsNewEntry: Codable, Equatable, Sendable {
    public struct Bullet: Codable, Equatable, Sendable {
        /// SF Symbol name.
        public var symbol: String
        public var text: String
        public init(symbol: String, text: String) { self.symbol = symbol; self.text = text }
    }
    public var version: String
    public var title: String
    public var bullets: [Bullet]
    public init(version: String, title: String, bullets: [Bullet]) {
        self.version = version; self.title = title; self.bullets = bullets
    }
}

public enum WhatsNew {
    /// Versions shown on one card at most (newest first).
    public static let maxVersions = 3
    public static let minBullets = 3, maxBullets = 6

    public struct File: Codable, Sendable { public var versions: [WhatsNewEntry] }

    public static func parse(_ data: Data) -> [WhatsNewEntry] {
        (try? JSONDecoder().decode(File.self, from: data))?.versions ?? []
    }

    /// Whether the card opens by itself at launch: only after an update (the version went up since
    /// the last launch). A fresh install (nothing recorded) gets the tour instead, not this card.
    public static func showOnLaunch(lastSeen: String?, current: String) -> Bool {
        guard let lastSeen else { return false }
        return compare(current, lastSeen) == .orderedDescending
    }

    /// The entries to show: newer than `lastSeen` and not newer than `current`, newest first, at most
    /// `maxVersions`. With no `lastSeen` (the menu item), the current version's entry (and those
    /// before it, up to the cap).
    public static func entries(_ all: [WhatsNewEntry], since lastSeen: String?, current: String) -> [WhatsNewEntry] {
        let picked = all.filter { e in
            compare(e.version, current) != .orderedDescending
                && (lastSeen.map { compare(e.version, $0) == .orderedDescending } ?? true)
        }
        return Array(picked.sorted { compare($0.version, $1.version) == .orderedDescending }.prefix(maxVersions))
    }

    /// UserDefaults key: the version the app last launched as.
    public static let lastSeenKey = "whatsNew.lastSeenVersion"
    /// The last version that did not record `lastSeenKey`: an install from before has seen up to it.
    public static let untrackedThrough = "1.0.3"

    /// The last-seen version to compare with at launch: the stored one; for an install that predates
    /// the key (tour already seen, hooks wired or usage data), `untrackedThrough`; nil = fresh install.
    public static func lastSeen(stored: String?, existingInstall: Bool) -> String? {
        stored ?? (existingInstall ? untrackedThrough : nil)
    }

    /// The card's height for these entries (deterministic, so the island's shape is known before the
    /// card draws): header, one line per ~`charsPerLine` of each bullet, version captions, the button.
    /// Capped at `maxHeight`; past that the bullets scroll.
    public static let charsPerLine = 52
    public static let maxHeight: Double = 470
    public static func cardHeight(_ entries: [WhatsNewEntry]) -> Double {
        var h = 16.0 + 44 + 12            // padding, Clawd + title, gap
        for (i, e) in entries.enumerated() {
            if entries.count > 1 { h += 18 + (i > 0 ? 8 : 0) }   // "Version 1.0.3 · title"
            for b in e.bullets {
                let lines = max(1, Int((Double(b.text.count) / Double(charsPerLine)).rounded(.up)))
                h += Double(lines) * 15 + 8
            }
        }
        h += 6 + 30 + 14                  // gap, button, bottom padding
        return min(h, maxHeight)
    }

    /// Numeric dotted-version order ("1.0.10" > "1.0.9"); missing parts count as 0.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Problems with the file (empty = fine): what release.sh and the tests check.
    public static func problems(_ all: [WhatsNewEntry], requiring version: String? = nil) -> [String] {
        var out: [String] = []
        if let version, !all.contains(where: { $0.version == version }) { out.append("no entry for \(version)") }
        for e in all {
            if e.title.trimmingCharacters(in: .whitespaces).isEmpty { out.append("\(e.version): empty title") }
            if !(minBullets...maxBullets).contains(e.bullets.count) {
                out.append("\(e.version): \(e.bullets.count) bullets (want \(minBullets)-\(maxBullets))")
            }
            for b in e.bullets where b.text.isEmpty || b.symbol.isEmpty { out.append("\(e.version): empty bullet") }
        }
        let versions = all.map(\.version)
        if Set(versions).count != versions.count { out.append("duplicate versions") }
        return out
    }
}

/// The "Install Updates Automatically" setting's first value, for installs from before it existed.
public enum UpdatePrefs {
    /// Sparkle's stored "check for updates automatically" choice.
    public static let sparkleChecksKey = "SUEnableAutomaticChecks"
    /// On (the new default) unless the user had explicitly turned Sparkle's automatic checks off: that
    /// choice is kept, and the toggle starts off to match.
    public static func initialAutomatic(sparkleChecks: Bool?) -> Bool { sparkleChecks != false }
}

/// When a downloaded update may install and relaunch by itself: only when nobody would notice.
public struct UpdateInstallGate: Equatable, Sendable {
    /// The island is collapsed (no list, no bulge, no what's-new card).
    public var collapsed: Bool
    /// Seconds the what's-new card has been up (nil = not showing). An unanswered card stops counting
    /// as "island open" once it and the user have both been idle for `abandonedCard`; it shows again
    /// after the relaunch because it was never closed.
    public var whatsNewOpenSeconds: TimeInterval?
    /// An answer panel, the tour, the Wardrobe or another window of ours is open.
    public var windowOpen: Bool
    /// A celebration / act is playing.
    public var celebrating: Bool
    /// Seconds since a session was last Working or Needs you (nil = none seen since launch); 0 = now.
    public var secondsSinceBusy: TimeInterval?
    /// Seconds since the last keyboard / mouse input anywhere.
    public var userIdleSeconds: TimeInterval

    public static let quietSessions: TimeInterval = 120
    public static let idleUser: TimeInterval = 60
    public static let abandonedCard: TimeInterval = 30 * 60
    /// How often to look again while it is not a good moment.
    public static let retryEvery: TimeInterval = 60

    public init(collapsed: Bool, whatsNewOpenSeconds: TimeInterval? = nil, windowOpen: Bool, celebrating: Bool, secondsSinceBusy: TimeInterval?, userIdleSeconds: TimeInterval) {
        self.collapsed = collapsed; self.whatsNewOpenSeconds = whatsNewOpenSeconds; self.windowOpen = windowOpen; self.celebrating = celebrating
        self.secondsSinceBusy = secondsSinceBusy; self.userIdleSeconds = userIdleSeconds
    }

    /// nil = install now; else the reason to wait (logged).
    public var waitReason: String? {
        if !collapsed {
            let abandoned = (whatsNewOpenSeconds ?? 0) >= Self.abandonedCard && userIdleSeconds >= Self.abandonedCard
            if !abandoned { return whatsNewOpenSeconds != nil ? "what's new card up" : "island open" }
        }
        if windowOpen { return "a window or panel is open" }
        if celebrating { return "celebrating" }
        if let s = secondsSinceBusy, s < Self.quietSessions { return "a session was busy \(Int(s))s ago" }
        if userIdleSeconds < Self.idleUser { return "user active \(Int(userIdleSeconds))s ago" }
        return nil
    }
}

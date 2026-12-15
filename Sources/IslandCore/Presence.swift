import Foundation
import CoreGraphics

/// The daily hello wave. Kept apart from `IslandStats.lastDay` (which housekeeping marks at
/// midnight): the wave is due on the first presence event (unlock / wake / launch while unlocked)
/// of a new local day, and the day is marked only when the wave actually played.
public struct HelloDay: Codable, Equatable, Sendable {
    public var lastDay: String?
    public init(lastDay: String? = nil) { self.lastDay = lastDay }

    /// Due on a presence event: a new day, and the user is there (screen not locked).
    public func due(_ now: Date, userPresent: Bool, calendar: Calendar = .current) -> Bool {
        userPresent && IslandStats.dayKey(now, calendar) != lastDay
    }
    public mutating func played(_ now: Date, calendar: Calendar = .current) {
        lastDay = IslandStats.dayKey(now, calendar)
    }

    /// The wave is a silent one-second animation, so unlike alerts it is NOT held back while Claude
    /// is frontmost (full-screen Claude included); mute, Focus, other full-screen apps and Reduce Motion still stop it, and so does an island
    /// the user can't see (expanded list covers the wing, no sessions, or panel hidden).
    public static func allowed(_ ctx: AlertContext, muted: Bool, reduceMotion: Bool, wingVisible: Bool) -> Bool {
        wingVisible && !muted && !reduceMotion && !ctx.focusOn && !ctx.quietFullScreen
    }
}

/// Where a click on the island goes (panel-local coordinates). Pure, so the routing rules are
/// unit-tested; the app feeds it the frames its views report.
public enum ClickRoute: Equatable, Sendable {
    case passThrough            // not ours: AppKit menus etc. take it
    case clearRow(String)       // the hovered row's ✕
    case clear                  // header Clear / Clear All?
    case open(String)           // a row
    case button(String)         // an answer button under a needs-you row ("<request id>|<index>" / "|send")
    case toggle                 // anywhere else in the shape (pin / close, as a click always did)
}

public struct ClickLayout: Sendable {
    public struct Row: Sendable {
        public var id: String, frame: CGRect, state: SessionState
        /// The row's preview icon (hover it to read Claude's last message); nil = not laid out yet.
        public var previewIcon: CGRect?
        public init(id: String, frame: CGRect, state: SessionState, previewIcon: CGRect? = nil) {
            self.id = id; self.frame = frame; self.state = state; self.previewIcon = previewIcon
        }
    }
    public var expanded: Bool
    public var shape: CGRect
    /// The scroll view's visible rect: rows only count where they are actually visible.
    public var viewport: CGRect?
    public var rows: [Row]
    public var clearFrame: CGRect?
    /// Controls that handle their own clicks (the "…" and Mute menus).
    public var passThrough: [CGRect]
    /// Answer buttons by key (answer panels under needs-you rows).
    public var buttons: [String: CGRect]
    public init(expanded: Bool, shape: CGRect, viewport: CGRect?, rows: [Row],
                clearFrame: CGRect?, passThrough: [CGRect], buttons: [String: CGRect] = [:]) {
        self.expanded = expanded; self.shape = shape; self.viewport = viewport; self.rows = rows
        self.clearFrame = clearFrame; self.passThrough = passThrough; self.buttons = buttons
    }

    /// The answer button under a point (its visible part only; buttons never overlap).
    public func button(at p: CGPoint) -> String? {
        guard expanded else { return nil }
        return buttons.first { visible($0.value)?.contains(p) == true }?.key
    }

    /// The row ✕ hit area (drawn 16 pt at the row's top-left; a little slack).
    public static func closeHit(_ row: CGRect) -> CGRect { CGRect(x: row.minX - 2, y: row.minY - 3, width: 24, height: 22) }
    /// Needs-you rows have no ✕ (a hidden row would hide a waiting permission prompt).
    public static func hasClose(_ s: SessionState) -> Bool { s != .needsYou }

    /// A row's frame clipped to the visible part of the list (nil = scrolled out of sight).
    public func visible(_ r: CGRect) -> CGRect? {
        guard let viewport else { return r }
        let v = r.intersection(viewport)
        return v.isNull || v.isEmpty ? nil : v
    }

    /// The row under a point (visible part only).
    public func row(at p: CGPoint) -> Row? {
        rows.first { visible($0.frame)?.contains(p) == true }
    }

    /// The row whose preview icon is under a point (a little slack around the icon, visible part of its row only).
    /// Only this opens a preview, so resting anywhere else on a row never does.
    public func previewRow(at p: CGPoint) -> Row? {
        rows.first { r in
            guard let icon = r.previewIcon, let vis = visible(r.frame) else { return false }
            return icon.insetBy(dx: -4, dy: -4).intersection(vis).contains(p)
        }
    }

    /// The ✕ hit zone of a row: its 24 x 22 corner spot, kept inside the row's own visible part
    /// (never on a neighbour row, the header or the footer). nil = not visible.
    public func closeZone(_ r: Row) -> CGRect? {
        guard let vis = visible(r.frame) else { return nil }
        let z = Self.closeHit(r.frame).intersection(vis)
        return z.isNull || z.isEmpty ? nil : z
    }

    /// The row whose ✕ zone contains `p`. The pointer is at the click point, so that row counts as
    /// hovered even if the last mouse move was missed or late.
    public func closeTarget(_ p: CGPoint) -> Row? {
        rows.first { closeZone($0)?.contains(p) == true }
    }

    public func route(_ p: CGPoint) -> ClickRoute {
        guard shape.contains(p) else { return .passThrough }
        guard expanded else { return .toggle }
        if passThrough.contains(where: { $0.contains(p) }) { return .passThrough }
        if let clearFrame, clearFrame.insetBy(dx: -3, dy: -4).contains(p) { return .clear }
        // Decided by the click point, not by stale hover state (a missed move made a ✕ click open the row).
        if let r = closeTarget(p), Self.hasClose(r.state) { return .clearRow(r.id) }
        if let b = button(at: p) { return .button(b) }
        if let r = row(at: p) { return .open(r.id) }
        return .toggle
    }
}

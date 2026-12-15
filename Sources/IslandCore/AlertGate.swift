import Foundation

/// What to do with a bulge+chime alert right now.
public enum AlertDecision: Equatable, Sendable {
    case show   // bulge + chime now
    case hold   // queue it, show a pending dot, replay when the quiet condition ends
    case skip   // drop it (only when the optional Claude-frontmost rule is on); island still updates silently
}

public struct AlertContext: Equatable, Sendable {
    public var claudeFrontmost: Bool
    public var focusOn: Bool
    public var fullScreen: Bool
    /// Off by default (owner request, 2026-12-14): alerts show while Claude is in front too.
    public var suppressWhenClaudeFrontmost: Bool

    /// Full screen that should hold alerts: any full-screen app except Claude itself (the owner runs
    /// Claude full screen all day; holding there meant most alerts never showed).
    public var quietFullScreen: Bool { fullScreen && !claudeFrontmost }

    public init(claudeFrontmost: Bool, focusOn: Bool, fullScreen: Bool, suppressWhenClaudeFrontmost: Bool = false) {
        self.claudeFrontmost = claudeFrontmost
        self.focusOn = focusOn
        self.fullScreen = fullScreen
        self.suppressWhenClaudeFrontmost = suppressWhenClaudeFrontmost
    }
}

public enum AlertGate {
    /// Focus holds; a full-screen app holds unless it is Claude; otherwise show (Claude in front
    /// included). The optional Claude-frontmost rule, when on, still drops alerts there.
    public static func decide(_ c: AlertContext) -> AlertDecision {
        if c.suppressWhenClaudeFrontmost && c.claudeFrontmost { return .skip }
        if c.focusOn || c.quietFullScreen { return .hold }
        return .show
    }
}

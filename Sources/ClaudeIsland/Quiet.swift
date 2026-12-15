import AppKit
import Intents
import IslandCore

/// "Should we stay silent right now?" — Focus/Do Not Disturb, or a full-screen app in front.
/// Checked only when alerts are about to fire or be released (event-driven, nothing polls). The
/// expensive part (window list, DND store) runs off the main thread: `input()` on main, `context` anywhere.
enum Quiet {
    /// Test/demo override: CLAUDE_ISLAND_FORCE_QUIET=1 behaves as if Focus were on; =0 as if nothing
    /// were ever quiet (no Focus, no full screen, Claude not frontmost) - for recording alerts.
    static let forced = ProcessInfo.processInfo.environment["CLAUDE_ISLAND_FORCE_QUIET"] == "1"
    static let neverQuiet = ProcessInfo.processInfo.environment["CLAUDE_ISLAND_FORCE_QUIET"] == "0"

    static func requestFocusAccess() {
        // Started straight from a shell (not by LaunchServices) the privacy prompt would be charged to
        // the shell's app, which lacks our usage string, and macOS kills us. Only ask when launchd is our parent.
        guard getppid() == 1 else { return }
        // Test / recording launches: never prompt. Each ad-hoc signed build is a new code identity to
        // macOS, so the status is .notDetermined again after every rebuild.
        guard ProcessInfo.processInfo.environment["CLAUDE_ISLAND_NO_FOCUS_PROMPT"] != "1" else { return }
        let center = INFocusStatusCenter.default
        if center.authorizationStatus == .notDetermined {
            center.requestAuthorization { _ in }
        }
    }

    /// Skip bulge + chime while the Claude desktop app is frontmost. Off since 2026-12-14 (owner: he
    /// keeps Claude in front, full screen, and missed most alerts). A compile-time constant, never
    /// stored in UserDefaults, so every install gets the new behaviour with no migration.
    static let suppressAlertsWhenClaudeFrontmost = false

    /// What has to be read on the main thread.
    struct Input: Sendable {
        var frontPID: pid_t?
        var frontBundle: String?
        var screenSizes: [CGSize]
    }

    @MainActor static func input() -> Input {
        let front = NSWorkspace.shared.frontmostApplication
        let mine = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        return Input(frontPID: mine ? nil : front?.processIdentifier, frontBundle: front?.bundleIdentifier,
                     screenSizes: NSScreen.screens.map { $0.frame.size })
    }

    static func context(_ i: Input) -> AlertContext {
        if neverQuiet {
            return AlertContext(claudeFrontmost: false, focusOn: false, fullScreen: false,
                                suppressWhenClaudeFrontmost: suppressAlertsWhenClaudeFrontmost)
        }
        return AlertContext(claudeFrontmost: i.frontBundle == ClaudeDesktop.bundleID,
                     focusOn: forced || focusOn,
                     fullScreen: frontmostIsFullScreen(i),
                     suppressWhenClaudeFrontmost: suppressAlertsWhenClaudeFrontmost)
    }

    /// Focus: INFocusStatusCenter when authorized; otherwise best-effort read of the DND assertion
    /// store (usually blocked by privacy protection, in which case we assume Focus is off).
    static var focusOn: Bool {
        let center = INFocusStatusCenter.default
        if center.authorizationStatus == .authorized, let f = center.focusStatus.isFocused {
            return f
        }
        let url = AppPaths.dndDB.appendingPathComponent("Assertions.json")
        guard let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let data = o["data"] as? [[String: Any]] else { return false }
        return data.contains { (($0["storeAssertionRecords"] as? [Any])?.isEmpty == false) }
    }

    /// True when the frontmost app is in a full-screen space (or covers a whole screen, e.g. games).
    /// Signals, none of which need Screen Recording permission:
    ///  * the Dock shows a "Fullscreen Backdrop" window behind full-screen spaces (name, when readable)
    ///  * without names: the Dock has 2+ on-screen windows the size of a screen (wallpaper + backdrop)
    ///  * the frontmost app has a layer-0 window exactly the size of a screen
    /// On notched screens a full-screen window sits below the notch, so it is not screen-sized; a zoomed
    /// window has the same bounds, which is why the Dock backdrop is the main signal.
    static func frontmostIsFullScreen(_ i: Input) -> Bool {
        guard let front = i.frontPID,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        return detectFullScreen(windows: list, frontPID: front, screenSizes: i.screenSizes)
    }

    static func detectFullScreen(windows: [[String: Any]], frontPID: Int32, screenSizes: [CGSize]) -> Bool {
        func size(_ w: [String: Any]) -> CGSize? {
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let width = (b["Width"] as? NSNumber)?.doubleValue,
                  let height = (b["Height"] as? NSNumber)?.doubleValue else { return nil }
            return CGSize(width: width, height: height)
        }
        func screenSized(_ s: CGSize) -> Bool {
            screenSizes.contains { abs($0.width - s.width) < 1 && abs($0.height - s.height) < 1 }
        }
        var dockFullSize = 0
        var frontHasWindow = false
        for w in windows {
            let owner = w[kCGWindowOwnerName as String] as? String
            let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard let sz = size(w) else { continue }
            if owner == "Dock" {
                if (w[kCGWindowName as String] as? String) == "Fullscreen Backdrop" { return true }
                if screenSized(sz) && layer < 0 { dockFullSize += 1 }
            }
            if pid == frontPID && layer == 0 {
                frontHasWindow = true
                if screenSized(sz) { return true }
            }
        }
        return frontHasWindow && dockFullSize >= 2
    }
}

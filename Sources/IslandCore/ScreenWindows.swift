import CoreGraphics
import Foundation

/// Reads the system's own windows out of a `CGWindowListCopyWindowInfo` list. Bounds, owner and layer
/// need no Screen Recording permission; window names do, so names are only a shortcut.
public enum ScreenWindows {
    static func bounds(_ w: [String: Any]) -> CGRect? {
        guard let b = w["kCGWindowBounds"] as? [String: Any],
              let x = (b["X"] as? NSNumber)?.doubleValue, let y = (b["Y"] as? NSNumber)?.doubleValue,
              let width = (b["Width"] as? NSNumber)?.doubleValue,
              let height = (b["Height"] as? NSNumber)?.doubleValue else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Processes that draw the wallpaper and the "Fullscreen Backdrop" behind a full-screen space:
    /// the Dock up to macOS 26, WindowManager from macOS 27.
    static let backdropOwners: Set<String> = ["Dock", "WindowManager"]

    /// True when the frontmost app is in a full-screen space (or covers a whole screen, e.g. games).
    ///  * a "Fullscreen Backdrop" window is on screen (name, when readable)
    ///  * without names: 2+ backdrop-owner windows of a screen's size on the same screen (wallpaper + backdrop)
    ///  * the frontmost app has a layer-0 window exactly the size of a screen
    /// On notched screens a full-screen window sits below the notch, so it is not screen-sized; a zoomed
    /// window has the same bounds, which is why the backdrop is the main signal.
    public static func isFullScreen(windows: [[String: Any]], frontPID: Int32, screenSizes: [CGSize]) -> Bool {
        var backdrops: [String: Int] = [:]   // per screen: two displays each have a wallpaper
        var frontHasWindow = false
        for w in windows {
            guard let r = bounds(w) else { continue }
            let layer = (w["kCGWindowLayer"] as? NSNumber)?.intValue ?? 0
            let screenSized = screenSizes.contains { abs($0.width - r.width) < 1 && abs($0.height - r.height) < 1 }
            if let owner = w["kCGWindowOwnerName"] as? String, backdropOwners.contains(owner) {
                if (w["kCGWindowName"] as? String) == "Fullscreen Backdrop" { return true }
                if screenSized, layer < 0 { backdrops["\(r.minX),\(r.minY)", default: 0] += 1 }
            }
            if (w["kCGWindowOwnerPID"] as? NSNumber)?.int32Value == frontPID, layer == 0 {
                frontHasWindow = true
                if screenSized { return true }
            }
        }
        return frontHasWindow && backdrops.values.contains { $0 >= 2 }
    }

    /// x-ranges of the visible status items in the menu-bar row. macOS 27 draws the whole bar as one
    /// window as wide as the screen (MenuBarAgent): that is the bar itself, not an item in the way.
    public static func statusItems(windows: [[String: Any]], me: Int32, statusLevel: Int, barTop: Double,
                                   barHeight: Double, screenSizes: [CGSize]) -> [ClosedRange<Double>] {
        windows.compactMap { w in
            guard (w["kCGWindowLayer"] as? NSNumber)?.intValue == statusLevel,
                  (w["kCGWindowOwnerPID"] as? NSNumber)?.int32Value != me, let r = bounds(w),
                  abs(r.minY - barTop) < 2, r.height <= barHeight + 4, r.width > 0,
                  !screenSizes.contains(where: { r.width >= $0.width - 2 }) else { return nil }
            return Double(r.minX)...Double(r.maxX)
        }
    }
}

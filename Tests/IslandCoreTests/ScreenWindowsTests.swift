import XCTest
@testable import IslandCore

/// Window lists as macOS 27.3 and macOS 26 report them on a 1710 x 1107 notched screen.
final class ScreenWindowsTests: XCTestCase {
    private let screen = [CGSize(width: 1710, height: 1107)]
    private func w(_ owner: String, _ pid: Int, _ layer: Int, _ x: Double, _ y: Double, _ wd: Double, _ h: Double, _ name: String? = nil) -> [String: Any] {
        var d: [String: Any] = ["kCGWindowOwnerName": owner, "kCGWindowOwnerPID": pid, "kCGWindowLayer": layer,
                                "kCGWindowBounds": ["X": x, "Y": y, "Width": wd, "Height": h]]
        if let name { d["kCGWindowName"] = name }
        return d
    }
    private var bar27: [String: Any] { w("MenuBarAgent", 1053, 25, 0, 0, 1710, 34) }
    private func items(_ l: [[String: Any]]) -> [ClosedRange<Double>] {
        ScreenWindows.statusItems(windows: l, me: 1, statusLevel: 25, barTop: 0, barHeight: 33.5, screenSizes: screen)
    }

    func testWholeMenuBarWindowIsNotAnObstacle() {
        XCTAssertEqual(items([bar27]), [])
        XCTAssertFalse(WingLayout.compute(notchMinX: 762.5, notchMaxX: 947.5, obstacles: items([bar27])).chin)
    }

    func testSingleStatusItemsStillCount() {
        let old = [w("Control Center", 9, 25, 968, 0, 38, 33), w("Control Center", 9, 25, 1006, 0, 40, 33), w("Me", 1, 25, 700, 0, 40, 33)]
        XCTAssertEqual(items(old), [968...1006, 1006...1046])
        XCTAssertTrue(WingLayout.compute(notchMinX: 762.5, notchMaxX: 947.5, obstacles: items(old)).chin)
    }

    func testFullScreenOnMacOS27() {
        let app = w("Claude", 7, 0, 0, 34, 1710, 1073)
        let wall = w("WindowManager", 951, -2147483624, 0, 0, 1710, 1107)
        let back = w("WindowManager", 951, -2147483622, 0, 0, 1710, 1107)
        func full(_ l: [[String: Any]]) -> Bool { ScreenWindows.isFullScreen(windows: l, frontPID: 7, screenSizes: screen) }
        XCTAssertTrue(full([bar27, app, back, wall]), "names unreadable: wallpaper + backdrop")
        XCTAssertTrue(full([app, w("WindowManager", 951, -2147483622, 0, 0, 1710, 1107, "Fullscreen Backdrop")]))
        XCTAssertFalse(full([app, wall]), "a zoomed window on the desktop")
        XCTAssertFalse(full([app, wall, w("WindowManager", 951, -2147483624, 1710, 0, 1710, 1107)]), "two displays, a wallpaper each")
    }

    func testFullScreenOnMacOS26() {
        let app = w("Claude", 7, 0, 0, 33, 1710, 1074)
        let dock = w("Dock", 5, -2147483624, 0, 0, 1710, 1107)
        XCTAssertTrue(ScreenWindows.isFullScreen(windows: [app, dock, dock], frontPID: 7, screenSizes: screen))
        XCTAssertFalse(ScreenWindows.isFullScreen(windows: [app, dock], frontPID: 7, screenSizes: screen))
    }
}

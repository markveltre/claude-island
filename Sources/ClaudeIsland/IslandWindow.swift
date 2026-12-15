import AppKit
import Carbon.HIToolbox
import SwiftUI
import IslandCore

/// Where the notch is. On a Mac without a notch we pretend there is a zero-width one at the top
/// centre of the main screen.
struct NotchGeometry: Equatable {
    var screenFrame: NSRect
    var notchWidth: CGFloat
    var height: CGFloat
    var hasNotch: Bool

    static func current() -> NotchGeometry {
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        if let s = notched, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let w = s.frame.width - l.width - r.width
            return NotchGeometry(screenFrame: s.frame, notchWidth: max(w, 0), height: s.safeAreaInsets.top, hasNotch: true)
        }
        let s = NSScreen.main ?? NSScreen.screens.first
        let frame = s?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let menuBar = max(NSStatusBar.system.thickness, frame.maxY - (s?.visibleFrame.maxY ?? frame.maxY - 24))
        return NotchGeometry(screenFrame: frame, notchWidth: 0, height: menuBar, hasNotch: false)
    }

    var notchMinX: CGFloat { screenFrame.midX - notchWidth / 2 }
    var notchMaxX: CGFloat { screenFrame.midX + notchWidth / 2 }

    static let chinHeight: CGFloat = 20
    static let chinWidthNoNotch: CGFloat = 84
    static let expandedWidth: CGFloat = 420
    static let bulgeWidth: CGFloat = 330
    static let bulgeHeight: CGFloat = 56
}

/// Everything the view needs to draw one mode. The panel (`window`) has one fixed size, big enough
/// for the largest state, anchored at the notch; only the black shape inside it changes, and SwiftUI
/// springs between shapes (the panel frame is never animated). Rects are panel-local, top-left origin.
struct IslandLayout: Equatable {
    var window: NSRect = .zero     // screen coordinates, fixed per screen geometry
    var shape: CGRect = .zero      // the visible black shape for the current mode (top edge at y = 0)
    var radius: CGFloat = 8        // its bottom corner radius
    var strip: CGRect = .zero      // collapsed strip (notch + wings, or notch + chin)
    var notchHeight: CGFloat = 0
    var wings = WingLayout(left: 0, right: 0, chin: false)
    var showTop = false            // false: nothing beside the notch (no sessions)
    var hidden = false             // no notch and no sessions: panel ordered out

    static let hoverMargin: CGFloat = 12
    static let overshoot: CGFloat = 16    // spare room for the spring's overshoot
    static let emptyWidth: CGFloat = 220

    static let rowHeight: CGFloat = 64
    static let footerHeight: CGFloat = 20
    /// Extra height of a hovered row showing what Claude last said (up to 4 lines + "x min ago").
    static let previewHeight: CGFloat = 80
    /// Most extra height for a preview plus answer panels (two full panels); beyond that the list scrolls.
    static let maxExtra: CGFloat = max(previewHeight, 2 * CGFloat(AnswerLayout.maxHeight))

    /// Rows (at most 6 visible, then it scrolls) + bottom padding + the shortcut footer.
    static func listHeight(rows: Int) -> CGFloat {
        rows == 0 ? 30 : CGFloat(min(rows, 6)) * rowHeight + 8 + footerHeight
    }

    static func make(geo g: NotchGeometry, mode: IslandMode, rows: Int, hasSessions: Bool, wings: WingLayout,
                     preview: Bool = false, answers: CGFloat = 0, card: CGFloat = 0) -> IslandLayout {
        var L = IslandLayout()
        L.wings = wings
        L.showTop = hasSessions
        L.notchHeight = g.height
        // Fixed panel: widest state + overshoot room, tallest state + overshoot room.
        let maxStrip = g.notchWidth + 2 * (WingLayout.maxRight + 8)
        let w = max(NotchGeometry.expandedWidth, NotchGeometry.bulgeWidth, maxStrip + 40) + 2 * overshoot
        let h = g.height + 34 + listHeight(rows: 6) + maxExtra + overshoot
        L.window = NSRect(x: (g.screenFrame.midX - w / 2).rounded(), y: g.screenFrame.maxY - h, width: w, height: h)
        let mid = g.screenFrame.midX - L.window.minX          // notch centre, panel-local
        let notchMinX = mid - g.notchWidth / 2

        if !hasSessions {
            L.strip = CGRect(x: notchMinX, y: 0, width: g.notchWidth, height: g.height)
        } else if !wings.chin {
            L.strip = CGRect(x: notchMinX - wings.left, y: 0, width: g.notchWidth + wings.left + wings.right, height: g.height)
        } else if g.hasNotch {
            L.strip = CGRect(x: notchMinX, y: 0, width: g.notchWidth, height: g.height + NotchGeometry.chinHeight)
        } else {   // no notch: a small pill hanging from the top edge
            L.strip = CGRect(x: mid - NotchGeometry.chinWidthNoNotch / 2, y: 0,
                             width: NotchGeometry.chinWidthNoNotch, height: g.height + NotchGeometry.chinHeight)
        }
        switch mode {
        case .collapsed:
            L.shape = L.strip
            L.radius = wings.chin ? 9 : 8
            L.hidden = !g.hasNotch && !hasSessions
        case .bulge:
            let bw = max(NotchGeometry.bulgeWidth, L.strip.width)
            L.shape = CGRect(x: mid - bw / 2, y: 0, width: bw, height: L.strip.height + NotchGeometry.bulgeHeight)
            L.radius = 20
        case .whatsNew:
            let cw = max(WhatsNewCardView.width, L.strip.width)
            L.shape = CGRect(x: mid - cw / 2, y: 0, width: cw, height: L.strip.height + min(card, h - L.strip.height - overshoot))
            L.radius = 22
        case .expanded:
            let ew = hasSessions ? max(NotchGeometry.expandedWidth, L.strip.width + 40) : max(emptyWidth, L.strip.width + 40)
            let extra = hasSessions ? min((preview ? previewHeight : 0) + answers, maxExtra) : 0
            L.shape = CGRect(x: mid - ew / 2, y: 0, width: ew, height: g.height + (hasSessions ? 34 : 0) + listHeight(rows: rows) + extra)
            L.radius = hasSessions ? 22 : 14
        }
        return L
    }

    /// Screen point -> panel-local point (top-left origin).
    func local(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x - window.minX, y: window.maxY - p.y) }
}

/// Things in the menu-bar row the island must not cover, as global x-ranges.
/// `query` is thread-safe and is run off the main thread (CGWindowList costs ~7-18 ms; AX calls go to
/// another process and are capped by a 0.1 s messaging timeout in case that app is hung).
enum MenuBarObstacles {
    struct Input: Sendable {
        var cgTop: Double         // menu-bar top in CG coordinates (y = 0 at the top of the primary display)
        var barHeight: Double
        var frontPID: pid_t?
        var me: pid_t
        var screenSizes: [CGSize]
        var readMenus: Bool       // AX read of the app's menu titles (on app switch, not on polls)
    }

    struct Result: Sendable {
        var statusItems: [ClosedRange<Double>]
        var menus: [ClosedRange<Double>]?   // nil: not read this time
        var fullScreen: Bool                // frontmost app is in a full-screen space
    }

    @MainActor static func input(_ g: NotchGeometry, readMenus: Bool) -> Input {
        let primaryH = NSScreen.screens.first?.frame.height ?? g.screenFrame.height
        return Input(cgTop: Double(primaryH - g.screenFrame.maxY), barHeight: Double(g.height),
                     frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                     me: ProcessInfo.processInfo.processIdentifier,
                     screenSizes: NSScreen.screens.map { $0.frame.size }, readMenus: readMenus)
    }

    static let axTimeout: Float = 0.1

    static func query(_ i: Input) -> Result {
        var out: [ClosedRange<Double>] = []
        var fullScreen = false
        let cgTop = i.cgTop
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        // Visible status items: window bounds need no Screen Recording permission.
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            if let front = i.frontPID, front != i.me {
                fullScreen = Quiet.detectFullScreen(windows: list, frontPID: front, screenSizes: i.screenSizes)
            }
            for w in list where (w[kCGWindowLayer as String] as? Int) == statusLevel
                && (w[kCGWindowOwnerPID as String] as? Int32) != i.me {
                guard let b = w[kCGWindowBounds as String] as? [String: Any],
                      let x = (b["X"] as? NSNumber)?.doubleValue, let y = (b["Y"] as? NSNumber)?.doubleValue,
                      let wd = (b["Width"] as? NSNumber)?.doubleValue, let h = (b["Height"] as? NSNumber)?.doubleValue,
                      abs(y - cgTop) < 2, h <= i.barHeight + 4, wd > 0 else { continue }
                out.append(x...(x + wd))
            }
        }
        // App menu titles, only if Accessibility is already granted (never prompts).
        guard i.readMenus else { return Result(statusItems: out, menus: nil, fullScreen: fullScreen) }
        var menus: [ClosedRange<Double>] = []
        if AXIsProcessTrusted(), let front = i.frontPID {
            let app = AXUIElementCreateApplication(front)
            AXUIElementSetMessagingTimeout(app, axTimeout)   // a hung app must not stall us
            var bar: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let bar,
               CFGetTypeID(bar) == AXUIElementGetTypeID() {
                var kids: CFTypeRef?
                AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids)
                for item in (kids as? [AXUIElement]) ?? [] {
                    var pos: CFTypeRef?, size: CFTypeRef?
                    var p = CGPoint.zero, s = CGSize.zero
                    if AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &pos) == .success,
                       AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
                       let pos, let size {
                        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
                        AXValueGetValue(size as! AXValue, .cgSize, &s)
                        if s.width > 0, abs(Double(p.y) - cgTop) < 2 { menus.append(Double(p.x)...Double(p.x + s.width)) }
                    }
                }
            }
        }
        return Result(statusItems: out, menus: menus, fullScreen: fullScreen)
    }
}

final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar + 1   // above the menu bar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click on the (never-key) panel go straight to SwiftUI.
final class FirstClickHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Moves over the panel itself. Once the app has been active (Wardrobe, Share), AppKit stops
    /// handing these never-key-panel moves to the event monitors; an always-active tracking area
    /// still gets them (only while the panel takes mouse events, i.e. the cursor is on the shape).
    var onMove: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); onMove?() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onMove?() }
}

/// Owns the fixed-size, mostly transparent panel. Clicks and hovers outside the visible shape pass
/// through to whatever is underneath: the panel ignores mouse events unless the cursor is inside the
/// current shape (driven by the mouse monitor below). Hover opens / closes via HoverMachine.
@MainActor
final class IslandController {
    let panel = IslandPanel()
    let model: AppModel
    private(set) var geometry = NotchGeometry.current()
    private var observers: [NSObjectProtocol] = []
    private var monitors: [Any] = []
    private var hover = HoverMachine()
    private var hoverTimer: Timer?
    private var fullScreen = false
    /// Shape used for click-through: during a shape change, the smaller of the old and new shape
    /// (the view springs between them for ~0.4 s), so clicks just outside a still-small shape pass through.
    private var hitShape: CGRect = .zero
    private var hitSettle: DispatchWorkItem?
    private var scheduledDeadline: Date?
    /// The front app when the owner clicked the island open (nil = not opened by a click): 1-4 keys.
    private var keysFront: pid_t?

    init(model: AppModel) {
        self.model = model
        let root = IslandRootView(model: model)
        let host = FirstClickHostingView(rootView: root)
        // The panel's frame is set by hand (relayout); without this the hosting view re-measures the
        // whole SwiftUI tree for window min / max sizes on every update.
        host.sizingOptions = []
        panel.contentView = host
        panel.ignoresMouseEvents = true
        model.onModeChange = { [weak self] m in self?.modeChanged(m) }
        model.onSessionsChange = { [weak self] in self?.relayout(); self?.remeasure() }
        model.onClick = { [weak self] in self?.click() }
        model.onPreviewChange = { [weak self] in self?.relayout() }
        model.onAnswersChange = { [weak self] in self?.relayout(); self?.updateAnswerKeys() }
        model.onQuickToggle = { [weak self] in guard let self else { return }; self.keysFront = nil; self.apply(self.hover.toggle()); self.updateAnswerKeys() }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.geometry = NotchGeometry.current(); self?.relayout(); self?.remeasure() }
            })
        // Menus / status items change when apps switch; re-measure then.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.remeasure(); self?.updateAnswerKeys() }   // app switch: 1-4 go back
            })
        // Entering or leaving a full-screen space changes the menu bar without an app switch (Esc out of a
        // full-screen video); the slowed full-screen poll would take up to ~20 s to notice, so re-measure now.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.remeasure() }
            })
        installMouseMonitors()
        (panel.contentView as? FirstClickHostingView<IslandRootView>)?.onMove = { [weak self] in self?.mouseMoved() }
    }

    private var pollTimer: Timer?
    private var lastLogged: WingLayout?
    private var wings = WingLayout(left: WingLayout.maxLeft, right: WingLayout.maxRight, chin: false)
    private var measuring = false
    private let measureQueue = DispatchQueue(label: "island.menubar", qos: .utility)

    func show() {
        relayout()
        remeasure()
    }

    /// Applies the layout for the current mode with the last measured wings (cheap, main thread).
    /// The panel frame only changes when the screen geometry does.
    func relayout() {
        let L = IslandLayout.make(geo: geometry, mode: model.mode, rows: model.sessions.count,
                                  hasSessions: !model.sessions.isEmpty, wings: wings, preview: model.previewId != nil,
                                  answers: CGFloat(model.answerPanelsHeight + model.nestHeight), card: model.whatsNewHeight)
        if L.shape != model.layout.shape {
            let old = model.layout.shape
            let mid = old.intersection(L.shape)
            hitShape = old.isEmpty || mid.isNull ? L.shape : mid
            hitSettle?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hitShape = self.model.layout.shape
                self.updateHitTesting(at: NSEvent.mouseLocation)
            }
            hitSettle = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: w)
        }
        if L != model.layout { model.layout = L }
        if panel.frame != L.window { panel.setFrame(L.window, display: false) }
        if L.hidden { panel.orderOut(nil) } else if !panel.isVisible { panel.orderFrontRegardless() }
        updateHitTesting(at: NSEvent.mouseLocation)
        updatePollTimer()
    }

    /// Last AX read of the frontmost app's menu titles (reused by polls until the next app switch).
    private var menus: (pid: pid_t?, ranges: [ClosedRange<Double>]) = (nil, [])
    private var pollInterval: TimeInterval = 0

    /// Re-reads menu-bar obstacles off the main thread, then re-applies the layout on main.
    /// At most one query in flight, so a hung frontmost app cannot pile them up.
    /// `readMenus`: also read app menu titles via AX (on app switch / screen change, not on polls).
    func remeasure(readMenus: Bool = true) {
        guard !measuring else { return }
        measuring = true
        let input = MenuBarObstacles.input(geometry, readMenus: readMenus)
        let g = geometry
        measureQueue.async { [weak self] in
            let r = MenuBarObstacles.query(input)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.measuring = false
                    if let m = r.menus { self.menus = (input.frontPID, m) }
                    let menus = self.menus.pid == input.frontPID ? self.menus.ranges : []
                    let obstacles = r.statusItems + menus
                    let w = WingLayout.compute(notchMinX: Double(g.notchMinX), notchMaxX: Double(g.notchMaxX),
                                               obstacles: obstacles)
                    if w != self.lastLogged {
                        self.lastLogged = w
                        let near = obstacles.filter { $0.lowerBound >= Double(g.notchMaxX) - 1 }.map(\.lowerBound).min()
                        IslandLog.write("layout wings=\(Int(w.left))/\(Int(w.right)) chin=\(w.chin) obstacles=\(obstacles.count) notch=\(Int(g.notchMinX))-\(Int(g.notchMaxX)) firstRightItem=\(near.map { String(Int($0)) } ?? "none") fullScreen=\(r.fullScreen)")
                    }
                    self.pollInterval = r.fullScreen ? 1 : 15
                    self.fullScreen = r.fullScreen
                    if w != self.wings { self.wings = w; self.relayout() } else { self.updatePollTimer() }
                }
            }
        }
    }

    /// Polls only while the collapsed strip is showing (collapsed, at least one session):
    /// every 1 s while a full-screen space is in front (its menu bar slides in on hover with no
    /// notification), otherwise every 15 s (status items can appear or resize without one).
    private func updatePollTimer() {
        let want = model.mode == .collapsed && !model.sessions.isEmpty && pollInterval > 0
        if want, let t = pollTimer, t.timeInterval == pollInterval { return }
        pollTimer?.invalidate()
        pollTimer = nil
        guard want else { return }
        let t = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = pollInterval * 0.3
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private var lastNearTop = Date.distantPast
    private var skippedPolls = 0

    /// One poll tick. In a full-screen space the menu bar only slides in while the pointer is at the
    /// top of the screen, so the 1 s poll (a window-list query, ~10 ms each) runs only then and for
    /// a few seconds after; otherwise it is the same slow 15 s check as outside full screen.
    private func poll() {
        if fullScreen {
            let now = Date()
            if NSEvent.mouseLocation.y > geometry.screenFrame.maxY - 80 { lastNearTop = now }
            if now.timeIntervalSince(lastNearTop) > 4 {
                skippedPolls += 1
                if skippedPolls < 15 { return }
            }
        }
        skippedPolls = 0
        remeasure(readMenus: false)
    }

    // MARK: mouse

    /// Global monitor: mouse events headed for other apps (incl. the menu bar under our transparent
    /// area). Local monitor: events that reach our panel. Mouse monitors need no Accessibility.
    private func installMouseMonitors() {
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] e in
            // Moves over the panel come from its tracking area (FirstClickHostingView); handle each once.
            let onPanel = e.window != nil && e.window === self?.panel
            if !onPanel { MainActor.assumeIsolated { self?.mouseMoved() } }
            return e
        }) { monitors.append(m) }
        // Clicks on the island are routed here, not left to SwiftUI gestures: once the app has been
        // active (Wardrobe, Share), SwiftUI drops clicks in this never-key panel. Menus (AppKit) and
        // anything not claimed below still go through.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] e in
            // ctrl-click is a context-menu click: leave it to AppKit / SwiftUI.
            let onPanel = e.window != nil && e.window === self?.panel && !e.modifierFlags.contains(.control)
            let handled = onPanel && MainActor.assumeIsolated {
                guard let self else { return false }
                return self.model.routeClick(self.model.layout.local(NSEvent.mouseLocation))
            }
            return handled ? nil : e
        }) { monitors.append(m) }
        // Esc closes the what's-new card only when the key press is ours (our app active). Never a
        // global hot key: the card can be up when the user comes back, and Esc in Terminal must still
        // reach Claude Code.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            let mine = e.keyCode == UInt16(kVK_Escape) && MainActor.assumeIsolated { self?.model.mode == .whatsNew }
            if mine { MainActor.assumeIsolated { self?.model.dismissWhatsNew() } }
            return mine ? nil : e
        }) { monitors.append(m) }
        // A click anywhere else closes an open island (pinned or not), and the what's-new card.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.outsideClick() }
        }) { monitors.append(m) }
    }

    /// Hot path (every mouse move, system-wide): a few comparisons, no allocation.
    private func mouseMoved() {
        let p = NSEvent.mouseLocation
        let L = model.layout
        // Far below the island and nothing pending: nothing to do.
        if p.y < L.window.maxY - 60 - L.shape.height, !hover.isOpen, hover.deadline == nil, panel.ignoresMouseEvents {
            if model.lookEyes != nil { model.look(pointerX: nil, spriteMidX: 0) }
            return
        }
        updateHitTesting(at: p)
        let q = L.local(p)
        // Eyes follow the pointer in the proximity zone while collapsed (one compare when unchanged).
        if model.mode == .collapsed, L.showTop {
            let mid = L.wings.chin ? L.strip.midX - 34 : L.strip.minX + CGFloat(L.wings.left) / 2
            model.look(pointerX: q.y < L.shape.height + 60 ? q.x : nil, spriteMidX: mid)
        } else if model.lookEyes != nil {
            model.look(pointerX: nil, spriteMidX: 0)
        }
        if model.mode == .expanded { model.pointerMoved(L.shape.contains(q) ? q : nil) }
        if model.mode == .whatsNew {
            // The card stays until "Got it" / Esc: no hover open / close, just the button's highlight.
            let over = model.whatsNewButtonFrame?.contains(q) == true ? WhatsNewCardView.buttonKey : nil
            if model.hoveredButton != over { model.hoveredButton = over }
            return
        }
        let trigger = (model.mode == .bulge ? L.shape : L.strip).insetBy(dx: -IslandLayout.hoverMargin, dy: -IslandLayout.hoverMargin)
        let openArea = L.shape.insetBy(dx: -IslandLayout.hoverMargin, dy: -IslandLayout.hoverMargin)
        let sample = HoverMachine.Sample(x: q.x, y: q.y, inTrigger: trigger.contains(q), inOpenArea: openArea.contains(q),
                                         buttonDown: NSEvent.pressedMouseButtons != 0,
                                         hasSessions: !model.sessions.isEmpty, menuBarHidden: fullScreen)
        apply(hover.mouse(sample, at: Date()))
    }

    /// Click-through: the panel takes mouse events only while the cursor is inside the visible shape.
    private func updateHitTesting(at p: NSPoint) {
        let L = model.layout
        let inside = !L.hidden && hitShape.contains(L.local(p))
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    private func apply(_ a: HoverMachine.Action?) {
        if model.mode == .whatsNew { scheduleHoverTimer(); return }   // only "Got it" / Esc close the card
        switch a {
        case .open?: model.setMode(.expanded)
        case .close?: model.setMode(.collapsed)
        case nil: break
        }
        scheduleHoverTimer()
    }

    /// One timer per deadline (not per mouse event).
    private func scheduleHoverTimer() {
        guard hover.deadline != scheduledDeadline else { return }
        scheduledDeadline = hover.deadline
        hoverTimer?.invalidate()
        hoverTimer = nil
        guard let d = hover.deadline else { return }
        let t = Timer(fire: d, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduledDeadline = nil
                self.apply(self.hover.tick(at: Date()))
            }
        }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        hoverTimer = t
    }

    private func click() {
        apply(hover.click())
        keysFront = hover.pinned && model.mode == .expanded ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        updateAnswerKeys()
    }

    private func outsideClick() {
        if model.mode == .whatsNew { model.dismissWhatsNew(); return }
        // Global monitor: the click went to another app, so it was outside the island.
        if hover.isOpen || model.mode == .expanded { apply(hover.dismiss()); if model.mode == .expanded { model.setMode(.collapsed) } }
    }

    private func modeChanged(_ m: IslandMode) {
        // Keep the hover machine in step with mode changes made elsewhere (row opened, status menu,
        // scripted expand): anything else than expanded closes it; an outside expand counts as pinned.
        if m != .expanded, hover.isOpen { _ = hover.dismiss() }
        if m != .expanded { model.pointerMoved(nil); keysFront = nil }
        if m == .expanded, !hover.isOpen { _ = hover.click() }
        if m != .whatsNew, model.hoveredButton == WhatsNewCardView.buttonKey { model.hoveredButton = nil }
        scheduleHoverTimer()
        relayout()
        updateAnswerKeys()
    }

    // MARK: 1-4 keys

    /// Plain 1-4 hot keys pick an answer, registered ONLY while the list is open because the owner clicked
    /// the island (not hover, not the quick key), the app in front is still the one from that click, and a
    /// question with buttons is showing (AnswerKeys.active); released the moment any of that stops (an app
    /// switch included), so the digits go to other apps otherwise. Carbon hot keys need no permission.
    private lazy var answerKeys: [HotKey] = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4].enumerated().map { i, code in
        let k = HotKey(keyCode: code, modifiers: 0, id: 20 + UInt32(i))
        k.onPress = { [weak self] in
            guard let self, let r = self.model.keyboardAnswerTarget else { return }
            IslandLog.write("answer key \(i + 1) request=\(r.id)")
            self.model.pickAnswer(r.id, i)
        }
        return k
    }

    func updateAnswerKeys() {
        let target = model.keyboardAnswerTarget
        let count = target.flatMap { r in r.questions[safe: model.answerDrafts[r.id]?.current ?? 0]?.options.count } ?? 0
        if !hover.pinned { keysFront = nil }   // hover-open, or toggled by the quick key: needs a new click
        let on = AnswerKeys.active(expanded: model.mode == .expanded, pinned: hover.pinned, clickedOpen: keysFront != nil,
                                   frontAtClick: keysFront, frontNow: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let want = on ? count : 0
        for (i, k) in answerKeys.enumerated() { k.isEnabled = i < want }
    }
}

/// A Carbon global hot key: needs no Accessibility / Input Monitoring permission. One application
/// event handler dispatches presses by id.
@MainActor
final class HotKey {
    var onPress: (() -> Void)?
    let keyCode: UInt32, modifiers: UInt32, id: UInt32
    private var ref: EventHotKeyRef?
    private(set) var lastStatus: OSStatus = noErr

    private static var byId: [UInt32: HotKey] = [:]
    private static var handler: EventHandlerRef?

    init(keyCode: Int, modifiers: Int, id: UInt32) {
        self.keyCode = UInt32(keyCode); self.modifiers = UInt32(modifiers); self.id = id
    }

    /// Registered or not; setting returns silently, check `lastStatus` for a failed registration
    /// (e.g. the combination is taken by another app).
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { register() } else { unregister() }
        }
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard st == noErr else { return st }
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.byId[id]?.onPress?() } }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    private func register() {
        Self.installHandler()
        let hid = EventHotKeyID(signature: OSType(0x434C_4953), id: id)   // 'CLIS'
        lastStatus = RegisterEventHotKey(keyCode, modifiers, hid, GetApplicationEventTarget(), 0, &ref)
        if lastStatus == noErr { Self.byId[id] = self } else { ref = nil; isEnabled = false }
    }

    private func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.byId[id] = nil
    }
}

/// The quick key: one constant. ⌃⌥Space (⌥Space alone is often taken by Alfred / Raycast / ChatGPT).
enum QuickKey {
    static let keyCode = kVK_Space
    static let modifiers = controlKey | optionKey
    static let display = "\u{2303}\u{2325}Space"
}

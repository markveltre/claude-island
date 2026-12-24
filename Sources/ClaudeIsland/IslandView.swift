import SwiftUI
import IslandCore

private let orange = Color(red: 0.851, green: 0.467, blue: 0.341)
/// One spring for every shape change (open, close, bulge in and out).
let spring = Animation.spring(response: 0.38, dampingFraction: 0.85)   // ~0.6% overshoot
/// Content fades in once the shape is on its way, and out before it shrinks (no squished text).
private let contentIn = AnyTransition.opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    .animation(.easeOut(duration: 0.18).delay(0.1))
private let contentOut = AnyTransition.opacity.animation(.easeIn(duration: 0.08))
private let content = AnyTransition.asymmetric(insertion: contentIn, removal: contentOut)

struct IslandRootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let L = model.layout
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: L.radius, bottomTrailingRadius: L.radius, style: .continuous)
        ZStack(alignment: .topLeading) {
            // The black shape grows out of the notch: its top edge stays at the screen edge.
            shape.fill(Color.black)
                .frame(width: L.shape.width, height: L.shape.height)
                .offset(x: L.shape.minX)
                .opacity(L.showTop || model.mode != .collapsed ? 1 : 0)
            ZStack(alignment: .topLeading) {
                if model.mode != .expanded && L.showTop {
                    WingContent(model: model, layout: L)
                        .frame(width: L.strip.width, height: L.strip.height)
                        .offset(x: L.strip.minX)
                        .transition(content)
                    if let a = model.act, a.act.confetti > 0, !AppModel.reduceMotion {
                        ConfettiView(since: a.since, count: a.act.confetti, px: 2, length: a.act.duration)
                            .frame(width: L.strip.width, height: L.strip.height)
                            .offset(x: L.strip.minX)
                            .id(a.since)
                    }
                }
                if model.mode == .bulge, let b = model.bulge {
                    BulgeView(model: model, bulge: b)
                        .frame(width: L.shape.width, height: NotchGeometry.bulgeHeight)
                        .offset(x: L.shape.minX, y: L.strip.height)
                        .transition(content)
                }
                if model.mode == .whatsNew, let card = model.whatsNew {
                    WhatsNewCardView(model: model, card: card)
                        .frame(width: L.shape.width, height: max(L.shape.height - L.strip.height, 0), alignment: .top)
                        .offset(x: L.shape.minX, y: L.strip.height)
                        .transition(content)
                }
                if model.mode == .expanded {
                    ExpandedList(model: model)
                        .frame(width: L.shape.width, height: max(L.shape.height - L.notchHeight, 0), alignment: .top)
                        .offset(x: L.shape.minX, y: L.notchHeight)
                        .transition(content)
                }
            }
            .frame(width: L.window.width, height: L.window.height, alignment: .topLeading)
            // Content never shows outside the (animating) shape.
            .mask(alignment: .topLeading) {
                shape.frame(width: L.shape.width, height: L.shape.height).offset(x: L.shape.minX)
            }
        }
        .frame(width: L.window.width, height: L.window.height, alignment: .topLeading)
        .coordinateSpace(name: "panel")   // = IslandLayout's panel-local coordinates (rows report frames in it)
        .contentShape(Rectangle())   // the panel only receives events inside the shape (see IslandController)
        // Clicks: AppModel.routeClick (via the controller's mouse monitor), not SwiftUI gestures.
        .contextMenu { AppMenuItems() }
        .animation(spring, value: L.shape)
        .animation(spring, value: L.radius)
        .animation(spring, value: model.mode)
    }
}

/// What sits beside the notch: the sprite on the left wing and status dots on the right wing, or -
/// when status items / menus leave no room beside the notch - both in a small chin under the notch.
struct WingContent: View {
    @ObservedObject var model: AppModel
    let layout: IslandLayout

    var body: some View {
        let head = model.headline
        let sleepy = model.sleepyAfterCelebration && model.mode != .bulge && (head?.state == .done || head?.state == .idle)
        let mood = model.mode == .whatsNew ? .waving : model.mode == .bulge ? Mood(model.bulge?.state ?? .done)
            : sleepy ? .sleepy : (head.map { Mood($0.state) } ?? .sleepy)
        let animating = model.mode == .bulge || (head.map { model.shouldAnimate($0) } ?? false)
        let w = layout.wings
        let bar = layout.notchHeight
        if w.chin {
            HStack(spacing: 8) {
                critter(mood: mood, animating: animating, size: 18)
                StatusDotsView(model: model, width: 60)
            }
            .frame(width: layout.strip.width, height: NotchGeometry.chinHeight)
            .frame(height: layout.strip.height, alignment: .bottom)   // the chin is the strip's bottom part
        } else {
            HStack(spacing: 0) {
                critter(mood: mood, animating: animating, size: min(CGFloat(w.left) - 4, 24))
                    .frame(width: CGFloat(w.left), height: bar)
                Spacer(minLength: 0)
                StatusDotsView(model: model, width: CGFloat(w.right) - 4)
                    .frame(width: CGFloat(w.right), height: bar)
            }
        }
    }
}

extension WingContent {
    /// The wing sprite: an act while one plays (celebration, surprise, reaction), else the mood with
    /// the outfit, eyes on the pointer and a sweat drop after a failed tool; a crossed bell while muted.
    @ViewBuilder func critter(mood: Mood, animating: Bool, size: CGFloat) -> some View {
        let worn = model.worn + (model.sweating ? [Accessory.sweat] : [])
        Group {
            if let a = model.act {
                ActCritter(act: a.act, since: a.since, size: size, worn: worn, reduceMotion: AppModel.reduceMotion)
            } else {
                PixelCritter(mood: mood, animating: animating, size: size, worn: worn, eyes: model.lookEyes)
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.isMuted {
                Image(systemName: "bell.slash.fill")
                    .font(.system(size: 6.5, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                    .offset(x: 3, y: -2)
                    .accessibilityLabel(Text("Muted"))
            }
        }
    }
}

/// One status dot. With a current-turn task list it is an 8 pt pie filling clockwise from 12 o'clock
/// in the state colour over a faint disc of the same colour; a finished list shows briefly as a full
/// green dot. The fill springs when a step completes; nothing animates otherwise.
struct DotView: View {
    let dot: StatusDot
    let color: Color

    var body: some View {
        let s = CGFloat(dot.size)
        Group {
            if let p = dot.progress {
                if p.tone == .complete {
                    Circle().fill(StatusDotsView.done)
                } else {
                    ZStack {
                        Circle().fill(color.opacity(0.28))
                        Pie(fraction: p.fraction).fill(color)
                    }
                }
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: s, height: s)
        .animation(spring, value: dot.progress?.fraction)
        .animation(spring, value: dot.size)
    }
}

/// A pie slice from 12 o'clock, clockwise; `fraction` animates.
struct Pie: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard fraction > 0 else { return p }
        let c = CGPoint(x: r.midX, y: r.midY)
        p.move(to: c)
        p.addArc(center: c, radius: min(r.width, r.height) / 2, startAngle: .degrees(-90),
                 endAngle: .degrees(-90 + 360 * min(fraction, 1)), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// One dot per session, most urgent first (see StatusDots): orange = working, amber blinking =
/// needs you, green = done (dim once seen), grey = idle. The blink is a Core Animation loop on the
/// dot's layer (LayerPulse), so nothing here redraws on a timer.
struct StatusDotsView: View {
    @ObservedObject var model: AppModel
    let width: CGFloat

    static let working = orange
    static let needsYou = Color(red: 1.0, green: 0.72, blue: 0.18)
    static let done = Color(red: 0.32, green: 0.82, blue: 0.45)

    var body: some View {
        let r = StatusDots.layout(model.sessions, width: Double(width), seenAt: model.seenAt, now: Date())
        HStack(spacing: StatusDots.spacing) {
            ForEach(Array(r.dots.enumerated()), id: \.offset) { i, d in
                if d.animating {
                    // Gentle blink, 1.2 s per cycle, each dot a little offset from the one before it.
                    LayerPulse(low: 0.35, half: 0.6, phase: Double(i) * 0.2) { DotView(dot: d, color: color(d)) }
                        .frame(width: CGFloat(d.size), height: CGFloat(d.size))
                } else {
                    DotView(dot: d, color: color(d)).opacity(d.fresh ? 1 : 0.45)
                }
            }
            if r.overflow > 0 {
                Text("+\(r.overflow)")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize()
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(StatusDots.accessibilityLabel(model.sessions)))
    }

    private func color(_ d: StatusDot) -> Color {
        switch d.state {
        case .working: Self.working
        case .needsYou: Self.needsYou
        case .done: Self.done
        case .idle: .white.opacity(0.3)
        }
    }
}

struct BulgeView: View {
    @ObservedObject var model: AppModel
    let bulge: Bulge
    /// false only for offscreen renders (ImageRenderer can't draw the Core Animation loop).
    var animating = true
    var body: some View {
        HStack(spacing: 10) {
            PixelCritter(mood: Mood(bulge.state), animating: animating, size: 34, worn: model.worn)   // same outfit as the wing
            VStack(alignment: .leading, spacing: 2) {
                Text(bulge.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.tail)
                Text(bulge.subtitle).font(.system(size: 11)).foregroundStyle(bulge.state == .needsYou ? orange : .green.opacity(0.9))
                    .lineLimit(1).truncationMode(RowText.isPathLike(bulge.subtitle) ? .middle : .tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }
}

struct ExpandedList: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        VStack(spacing: 0) {
            if !model.sessions.isEmpty {
            HStack {
                Text("Claude sessions").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(contrast == .increased ? 0.85 : 0.55))
                Spacer()
                if model.canClear { ClearButton(model: model).transition(.opacity) }
                Menu { AppMenuItems() } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.white.opacity(0.55))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .reportFrame(model, "menu")
            }
            .padding(.horizontal, 16)
            .frame(height: 34)
            }
            if model.sessions.isEmpty {
                Text("No sessions")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    .frame(height: 30)
            } else {
                // One shared clock for elapsed timers; it only exists while the list is open, and only
                // ticks every second while some row counts seconds (working / needs you).
                TimelineView(.periodic(from: .now, by: model.sessions.contains(where: rowTicks) ? 1 : 30)) { ctx in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(model.sessions) { s in
                                let t = rowTicks(s) ? ctx.date : RowClock.drawTime(s, now: ctx.date)
                                SessionRow(model: model, session: s, now: t,
                                           estimate: model.estimate(for: s, now: t),
                                           animate: model.shouldAnimate(s))
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction { model.open(s) }
                                    .transition(.asymmetric(insertion: .opacity,
                                                            removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .top))))
                            }
                        }
                        .padding(.bottom, 8)
                        .animation(spring, value: model.previewId)
                        .animation(spring, value: model.answerPanelsHeight)
                        .animation(spring, value: model.nestHeight)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model] in model.listViewport = $0 }
                    .onDisappear { [model] in model.listViewport = nil }
                }
                HStack(spacing: 8) {
                    Text(model.quickKeyUnavailable ? "Shortcut \(QuickKey.display) unavailable"
                                                   : "\(QuickKey.display)  jump to what needs you")
                    Spacer(minLength: 0)
                    Menu { MuteMenuItems(model: model) } label: {
                        Label(model.muteLabel, systemImage: model.isMuted ? "bell.slash.fill" : "bell")
                            .labelStyle(.titleAndIcon)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .reportFrame(model, "mute")
                }
                .font(.system(size: 9.5)).foregroundStyle(.white.opacity(contrast == .increased ? 0.75 : 0.4))
                .padding(.horizontal, 16)
                .frame(height: IslandLayout.footerHeight, alignment: .top)
            }
        }
    }

    /// A row whose clock (or a folded helper's) counts seconds.
    private func rowTicks(_ s: Session) -> Bool {
        RowClock.ticks(s) || (model.children[s.id] ?? []).contains(where: RowClock.ticks)
    }
}

struct SessionRow: View {
    @ObservedObject var model: AppModel
    let session: Session
    let now: Date
    /// Time left for the request (working rows only).
    let estimate: TimeLeft?
    let animate: Bool
    @State private var dwell: DispatchWorkItem?
    @Environment(\.colorSchemeContrast) private var contrast
    private var hover: Bool { model.hoveredRow == session.id }
    /// Resting on the row's preview icon opens the preview (Mark: resting anywhere on a row opened it by accident).
    private var onIcon: Bool { model.previewIconRow == session.id }
    static let previewDwell: TimeInterval = 0.25

    private var previewing: Bool { model.previewId == session.id }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // Same outfit as the wing Clawd. Hats draw above the sprite box; the row (vertically centred
            // sprite, 64 pt) has room for them, so nothing is clipped and the row height is unchanged.
            PixelCritter(mood: Mood(session.state), animating: animate, size: 30, worn: model.worn)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.displayName).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.tail)
                        .help(session.displayName)
                    StateTag(state: session.state)
                    Spacer(minLength: 4)
                    if let c = RowClock.make(session, now: now) {
                        Text(c.text)
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1).fixedSize()
                            .accessibilityLabel(Text(c.spoken))
                    }
                }
                Text(detailLine)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(contrast == .increased ? 0.9 : 0.65))
                    .lineLimit(1).truncationMode(RowText.isPathLike(detail) ? .middle : .tail)
                    .help(session.state == .working ? (session.toolDetail ?? "") : "")
                HStack(spacing: 6) {
                    if session.progress.isLatest {
                        MiniBar(fraction: Double(session.progress.done) / Double(max(session.progress.total, 1)))
                            .opacity(session.progress.hasCurrent ? 1 : 0.45)   // not this turn's (or turn over)
                        Text(RowText.steps(done: session.progress.done, total: session.progress.total))
                            .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                    }
                    Spacer(minLength: 0)
                    if let estimate {
                        Text(estimate.text).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                            .fixedSize()
                            .help("A guess from how long your requests in this folder usually take")
                            .accessibilityLabel(Text(estimate.spoken))
                    }
                }
                .frame(height: !session.progress.isLatest && estimate == nil ? 0 : 12)
                .clipped()
            }
            Image(systemName: previewing ? "text.bubble.fill" : "text.bubble")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(previewing || onIcon ? 0.9 : (hover ? 0.55 : 0.3)))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(onIcon ? 0.12 : 0)))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model, id = session.id] in
                    model.previewIconFrames[id] = $0
                }
                .help("Rest here to read Claude's last message")
                .accessibilityLabel(Text("Preview the last message"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.showPreview(previewing ? nil : session) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(height: IslandLayout.rowHeight)
        .overlay(alignment: .bottom) {
            if previewing { PreviewBlock(preview: model.previews[session.id], now: now).offset(y: IslandLayout.previewHeight).transition(.opacity.animation(.easeOut(duration: 0.18).delay(0.08))) }
        }
        .padding(.bottom, previewing ? IslandLayout.previewHeight : 0)
        .overlay(alignment: .bottom) {
            // Claude's question with its options as buttons (or "Sent" for a moment after answering).
            if let r = model.answerRequest(for: session) {
                AnswerPanel(model: model, request: r).offset(y: answerHeight)
                    .transition(.opacity.animation(.easeOut(duration: 0.18).delay(0.08)))
            } else if model.answerSent(for: session) {
                AnswerSentLine().offset(y: answerHeight).transition(.opacity)
            }
        }
        .padding(.bottom, answerHeight)
        .overlay(alignment: .bottom) {
            // Helper runs this session started (claude -p via Bash, …), folded into one line.
            if let kids = model.children[session.id], !kids.isEmpty {
                NestBlock(model: model, parent: session, kids: kids, now: now).offset(y: nestHeight)
                    .transition(.opacity)
            }
        }
        .padding(.bottom, nestHeight)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(hover ? 0.08 : 0)).padding(.horizontal, 6))
        .overlay(alignment: .topLeading) {
            // Notification Center style: a small round ✕ on the hovered row removes it from the island.
            if hover && ClickLayout.hasClose(session.state) {   // never on needs-you rows
                // Clicks arrive through AppModel.routeClick (AppModel.closeHit), not a SwiftUI gesture.
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color(white: contrast == .increased ? 0.4 : 0.26)))
                    .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { withAnimation(spring) { model.clearRow(session.id) } }
                .offset(x: 2, y: 0)
                .transition(.opacity.animation(.easeOut(duration: 0.12)))
                .help("Clear from the island (the session keeps running)")
                .accessibilityLabel(Text("Clear \(session.displayName)"))
            }
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model, id = session.id] in
            model.rowFrames[id] = $0
        }
        .onChange(of: onIcon) { _, on in
            // Opens from the icon; once open it stays while the pointer is anywhere on the row (or its preview).
            dwell?.cancel()
            guard on, !previewing else { return }
            let w = DispatchWorkItem { [model, id = session.id] in
                // Still open and still on the icon (a click may have closed the list meanwhile); latest session state.
                guard model.mode == .expanded, model.previewIconRow == id,
                      let s = model.sessions.first(where: { $0.id == id }) else { return }
                model.showPreview(s)
            }
            dwell = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewDwell, execute: w)
        }
        .onDisappear { dwell?.cancel() }
        .onChange(of: hover) { _, h in
            guard !h else { return }
            dwell?.cancel()
            if previewing { model.showPreview(nil) }
        }
        .help(session.state == .needsYou ? "Open this session" : "Bring this session forward")
    }

    private var nestHeight: CGFloat {
        CGFloat(Nesting.height(children: model.children[session.id]?.count ?? 0, expanded: model.nestExpanded.contains(session.id)))
    }

    /// Height of the answer panel (or the "Sent" line) under this row.
    private var answerHeight: CGFloat {
        if let r = model.answerRequest(for: session), let q = r.questions[safe: model.answerDrafts[r.id]?.current ?? 0] {
            return CGFloat(AnswerLayout.height(options: q.options.count, multiSelect: q.multiSelect))
        }
        return model.answerSent(for: session) ? CGFloat(AnswerLayout.sentHeight) : 0
    }

    /// "folder · detail", or just the detail when the title already names the folder.
    private var detailLine: String {
        RowText.detailLine(folder: RowText.showsFolder(title: session.displayName, folder: session.folderName) ? session.folderName : nil,
                           detail: detail)
    }

    private var detail: String {
        let d = rawDetail
        // "Finished" / "Idle" already say what the pill says: show something that adds, or nothing.
        if d == RowText.state(session.state) || (session.state == .idle && d == "Ready") { return "" }
        return d
    }

    private var rawDetail: String {
        if session.state == .needsYou, let r = session.attentionReason { return r }
        if let sum = model.summary(for: session) { return sum }
        return session.displayStep   // the plan item in progress, when this turn has a task list
    }
}

/// What Claude last said (or the question it is waiting on), under a hovered row.
struct PreviewBlock: View {
    let preview: AppModel.Preview?
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(preview?.text ?? "\u{2026}")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(preview?.isQuestion == true ? 0.95 : 0.8))
                .lineLimit(4).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let at = preview?.at {
                Text((preview?.isQuestion == true ? "asked " : "") + Self.ago(now.timeIntervalSince(at)))
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
            }
        }
        .padding(.leading, 54).padding(.trailing, 16)
        .frame(height: IslandLayout.previewHeight, alignment: .topLeading)
    }

    static func ago(_ s: TimeInterval) -> String {
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        return "\(Int(s / 3600)) h ago"
    }
}

struct StateTag: View {
    let state: SessionState
    var body: some View {
        let text = RowText.state(state)
        let color: Color = switch state {
        case .needsYou: orange
        case .working: .white.opacity(0.75)
        case .done: .green
        case .idle: .white.opacity(0.4)
        }
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().stroke(color.opacity(0.6), lineWidth: 0.8))
            .fixedSize()
    }
}

struct MuteMenuItems: View {
    @ObservedObject var model: AppModel
    /// Titles depend on the time of day; the list (and so this menu) is rebuilt each time it opens.
    var body: some View {
        let now = Date()
        Button(Mute.title(.oneHour, now: now)) { model.mute(.oneHour) }
        Button(Mute.title(.untilTomorrow, now: now)) { model.mute(.untilTomorrow) }
        Button(Mute.title(nil, now: now)) { model.mute(nil) }.disabled(!model.isMuted)
    }
}

struct AppMenuItems: View {
    var body: some View {
        Button("Do a Trick") { AppDelegate.shared?.model.doTrick() }
        Button("Wardrobe and Moves\u{2026}") { WardrobeWindow.show() }
        Button("Show Tutorial\u{2026}") { OnboardingWindow.show() }
        Divider()
        Button("What's New\u{2026}") { AppDelegate.shared?.model.showWhatsNewFromMenu() }
        Button("Check for Updates\u{2026}") { Updates.shared.checkForUpdates() }
            .disabled(!Updates.shared.enabled)
            .help(Updates.shared.enabled ? "" : Updates.shared.disabledHelp)
        if Updates.shared.enabled {
            AutoUpdateToggle()
        }
        Button("About Claude Island") { AppDelegate.showAbout() }
        Button(ShareApp.menuTitle) { AppDelegate.shared?.share() }
        Divider()
        Button("Quit Claude Island") { NSApp.terminate(nil) }
    }
}

/// Small always-orange progress bar (system ProgressView greys out in a non-key panel).
struct MiniBar: View {
    let fraction: Double
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.15))
            Capsule().fill(orange).frame(width: max(3, 70 * min(max(fraction, 0), 1)))
        }
        .frame(width: 70, height: 4)
    }
}

/// Header "Clear" capsule (idle / done rows only). First click morphs it into "Clear All?" on the
/// same control; a second click clears with a spring; it reverts after 3 s or when the list closes.
/// Clicks arrive through AppModel.routeClick (see IslandController), not a SwiftUI gesture.
struct ClearButton: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let confirming = model.clearConfirming
        HStack(spacing: 4) {
            if confirming { Image(systemName: "xmark.circle.fill").font(.system(size: 9.5, weight: .semibold)) }
            Text(confirming ? "Clear All?" : "Clear")
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.white.opacity(confirming || contrast == .increased ? 1 : 0.75))
        .padding(.horizontal, 9)
        .frame(height: 20)
        .background(Capsule().fill(confirming ? Color(nsColor: .systemRed).opacity(0.85)
                                              : Color.white.opacity(contrast == .increased ? 0.24 : 0.13)))
        .fixedSize()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model] in model.clearButtonFrame = $0 }
        .onDisappear { [model] in model.clearButtonFrame = nil }
        .help(confirming ? "Remove every idle and done session from the island" : "Clear idle and done sessions")
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(confirming ? "Confirm clear all" : "Clear idle and done sessions"))
        .accessibilityAction { model.tapClear() }
    }
}

extension View {
    /// Reports an AppKit-backed control's frame so the click router lets its clicks through.
    func reportFrame(_ model: AppModel, _ key: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model] in model.menuFrames[key] = $0 }
            .onDisappear { [model] in model.menuFrames[key] = nil }
    }
}

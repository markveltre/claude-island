import AppKit
import SwiftUI
import IslandCore

/// The first-run tour: an Apple-style welcome sheet in its own window (big visual on top, short
/// title, one or two sentences, Back / Continue, page dots, Skip). Opens by itself once on a new
/// Mac (OnboardingGate), and any time from "Show Tutorial…". The visuals are small live renders of
/// the real island pieces (Clawd, status dots, rows, tags), still under Reduce Motion.
@MainActor
enum OnboardingWindow {
    private static var window: NSWindow?
    private static var keyMonitor: Any?
    private static var closeObserver: NSObjectProtocol?
    private static var state: OnboardingState?

    static let size = CGSize(width: 600, height: 520)

    /// At launch: first run opens the tour; an existing install (hooks wired or usage data) is
    /// marked as onboarded without showing anything.
    static func showOnLaunchIfNeeded() {
        let d = AppPaths.defaults
        let flag = d.object(forKey: OnboardingGate.shownKey) as? Bool
        let action = OnboardingGate.onLaunch(flag: flag, hooksInstalled: Connect.status().hasInstall,
                                             hasUsageData: OnboardingGate.hasUsageData(support: AppPaths.support))
        switch action {
        case .nothing: break
        case .seed:
            d.set(true, forKey: OnboardingGate.shownKey)
            IslandLog.write("onboarding: existing install, marked as seen (not shown)")
        case .show:
            if ProcessInfo.processInfo.environment["CLAUDE_ISLAND_NO_ONBOARDING"] == "1" { return }
            d.set(true, forKey: OnboardingGate.shownKey)
            IslandLog.write("onboarding: first launch, showing the tour")
            show()
        }
    }

    static func show(start: OnboardingPage = .welcome) {
        if let state, window != nil {
            state.go(to: start)
        } else {
            let st = OnboardingState(start: start)
            state = st
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Welcome to Claude Island"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.isMovableByWindowBackground = true
            let fx = NSVisualEffectView()
            fx.material = .underWindowBackground
            fx.blendingMode = .behindWindow
            fx.state = .active
            let host = NSHostingView(rootView: OnboardingView(state: st, close: { close() }))
            host.translatesAutoresizingMaskIntoConstraints = false
            fx.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: fx.leadingAnchor), host.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
                host.topAnchor.constraint(equalTo: fx.topAnchor), host.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            ])
            w.contentView = fx
            w.center()
            window = w
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                let code = e.keyCode, num = e.windowNumber
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let w = window, w.windowNumber == num, let st = state else { return false }
                    return st.handleKey(code)
                }
                return handled ? nil : e
            }
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { tearDown() }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() { window?.close() }

    private static func tearDown() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
        closeObserver = nil
        window?.contentView = nil   // stop the live renders
        window = nil
        state = nil
    }

    /// `ClaudeIsland --render-onboarding <dir>`: every page to PNG with ImageRenderer, no window.
    static func render(to dir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var failures: Int32 = 0
        var shots: [(String, OnboardingPage, HookInstaller.Status)] = OnboardingPage.allCases.enumerated().map {
            (String(format: "%02d-%@", $0.offset + 1, $0.element.rawValue), $0.element, .notConnected)
        }
        shots.append(("03b-connect-connected", .connect, .connected))
        for (name, page, status) in shots {
            let st = OnboardingState(start: page, status: status)
            let view = OnboardingView(state: st, close: {}, rendering: true)
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.16, green: 0.16, blue: 0.17))
                .environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: view)
            r.scale = 2
            guard let img = r.cgImage,
                  let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                FileHandle.standardError.write(Data("render failed: \(name)\n".utf8)); failures += 1; continue
            }
            let url = dir.appendingPathComponent("\(name).png")
            do { try png.write(to: url); print(url.path) } catch { failures += 1 }
        }
        return failures == 0 ? 0 : 1
    }
}

@MainActor
final class OnboardingState: ObservableObject {
    @Published private(set) var nav: OnboardingNav
    @Published var status: HookInstaller.Status
    @Published var connectError: String?
    /// Direction of the last move, for the slide transition.
    @Published private(set) var forward = true
    private let fixedStatus: Bool

    init(start: OnboardingPage, status: HookInstaller.Status? = nil) {
        nav = OnboardingNav(start: start)
        fixedStatus = status != nil
        self.status = status ?? Connect.status()
    }

    func go(to page: OnboardingPage) {
        forward = true
        nav = OnboardingNav(start: page)
        refresh()
    }

    func next(close: () -> Void) {
        forward = true
        if !nav.next() { close() }
        refresh()
    }

    func back() {
        forward = false
        nav.back()
        refresh()
    }

    func refresh() {
        if !fixedStatus { status = Connect.status() }
    }

    func connect() {
        connectError = Connect.connect()
        refresh()
    }

    /// ←/→ move, Return continues, Esc closes. True if handled.
    func handleKey(_ code: UInt16) -> Bool {
        switch code {
        case 123: back(); return true
        case 124, 36, 76: next(close: { OnboardingWindow.close() }); return true
        case 53: OnboardingWindow.close(); return true
        default: return false
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var state: OnboardingState
    let close: () -> Void
    var rendering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animate: Bool { !rendering && !reduceMotion }

    var body: some View {
        let page = state.nav.page
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if !state.nav.isLast {
                    Button("Skip") { close() }
                        .buttonStyle(TourButtonStyle(kind: .plain))
                        .accessibilityHint(Text("Closes the tour. Reopen it from Show Tutorial in the menu."))
                }
            }
            .frame(height: 28)
            .padding(.horizontal, 18).padding(.top, 8)

            Group {
                VStack(spacing: 0) {
                    TourVisual(page: page, status: state.status, animate: animate)
                        .frame(width: 520, height: 230)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(TourText.visualLabel(page)))
                    Text(page.title)
                        .font(.system(size: 24, weight: .bold))
                        .padding(.top, 26)
                        .accessibilityAddTraits(.isHeader)
                    Text(TourText.body(page, status: state.status))
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .frame(width: 440)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                    if page == .welcome || page == .connect || page == .done {
                        extra(page).padding(.top, 12)
                    }
                    Spacer(minLength: 0)
                }
            }
            .id(page)
            .transition(transition)

            footer(page)
                .padding(.horizontal, 24).padding(.bottom, 22)
        }
        .animation(animate ? .spring(response: 0.42, dampingFraction: 0.9) : .easeInOut(duration: 0.15), value: state.nav)
    }

    private var transition: AnyTransition {
        guard animate else { return .opacity }
        let edge: Edge = state.forward ? .trailing : .leading
        return .asymmetric(insertion: .move(edge: edge).combined(with: .opacity),
                           removal: .move(edge: edge == .trailing ? .leading : .trailing).combined(with: .opacity))
    }

    @ViewBuilder private func extra(_ page: OnboardingPage) -> some View {
        switch page {
        case .welcome:
            Text(AppInfo.disclaimer)
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center).frame(width: 420)
        case .connect:
            ConnectStatusLine(status: state.status, error: state.connectError)
        case .done:
            HStack(spacing: 14) {
                Button("Read the guide on GitHub") { NSWorkspace.shared.open(AppInfo.readmeURL) }
                    .buttonStyle(TourButtonStyle(kind: .link))
                if Updates.shared.enabled {
                    Button("Check for Updates\u{2026}") { Updates.shared.checkForUpdates() }
                        .buttonStyle(TourButtonStyle(kind: .plain))
                }
            }
            .font(.system(size: 12))
        default: EmptyView()
        }
    }

    @ViewBuilder private func footer(_ page: OnboardingPage) -> some View {
        ZStack {
            PageDots(nav: state.nav)
            HStack(spacing: 10) {
                if !state.nav.isFirst {
                    Button("Back") { state.back() }.buttonStyle(TourButtonStyle(kind: .secondary))
                }
                Spacer()
                if page == .connect && !state.status.isConnected {
                    Button("Not Now") { state.next(close: close) }
                        .buttonStyle(TourButtonStyle(kind: .secondary))
                        .accessibilityHint(Text("Skips connecting. The island still works from Claude's logs."))
                    Button(state.status.hasInstall ? "Repair" : "Connect") { state.connect() }
                        .buttonStyle(TourButtonStyle(kind: .primary))
                        .disabled({ if case .unavailable = state.status { return true }; return false }())
                        .accessibilityHint(Text("Adds 10 small status hooks to Claude Code's settings, after backing them up."))
                } else {
                    Button(state.nav.isLast ? "Get Started" : "Continue") { state.next(close: close) }
                        .buttonStyle(TourButtonStyle(kind: .primary))
                }
            }
        }
        .frame(height: 34)
    }
}

/// Words for each page (kept here so the visuals and the text change together).
enum TourText {
    static func body(_ page: OnboardingPage, status: HookInstaller.Status) -> String {
        switch page {
        case .welcome:
            "Your Claude Code sessions, live in the notch. See what's working, what's done and what needs you, without switching windows."
        case .howItWorks:
            "Each Claude Code session reports its status through small hooks. Without them, Claude Island reads Claude's own logs instead. Everything stays on this Mac."
        case .connect:
            "Adds 10 small status hooks to ~/.claude/settings.json, plus one that lets you answer Claude's questions from the island. Your file is backed up first, nothing else in it changes, and you can remove them anytime from the menu."
        case .reading:
            "One dot per session: orange is working (the pie fills as its task list moves), amber needs you, green is finished, gray is idle. In the list, each row says how long Claude has been at it and roughly how long is left, or how long it took."
        case .opening:
            "Hover near the notch to open the list, click to keep it open. Click a row to jump to that session; rest on a row's speech-bubble icon to read Claude's last message. Helper runs that a session starts on its own fold into one line under its row."
        case .quickKey:
            "When Claude asks you to choose, its choices show right on the island: click one and Claude carries on, just as if you'd answered in the chat. Press \(QuickKey.display) from anywhere to jump to the next session that needs you."
        case .tidy:
            "Clear finished chats with the \u{2715} on a row or Clear (the sessions keep running). Mute for an hour or until tomorrow. The island holds alerts in Focus and while another app is full screen; it still pops up over Claude, even full screen."
        case .wardrobe:
            "Dress Clawd up in the Wardrobe. Seasonal outfits switch on by themselves, and new items unlock as you finish work. In its Moves tab, pick what Clawd does on the closed island (dance, backflip, guitar\u{2026}) and how often."
        case .done:
            "Everything lives in the menu bar icon and the island's \u{2026} menu: Show Tutorial, Wardrobe and Moves, Mute, Connect or Disconnect. Updates install by themselves while you're away, and What's New shows what changed."
        }
    }

    static func visualLabel(_ page: OnboardingPage) -> String {
        switch page {
        case .welcome: "The island around the MacBook notch, with Clawd waving on the left and status dots on the right."
        case .howItWorks: "Claude Code sends status through a hook to Claude Island, all on this Mac."
        case .connect: "Claude Code's settings file gets 10 status hooks, with a backup."
        case .reading: "The four dot colours and Clawd's moods."
        case .opening: "The open session list with a pointer resting on a row's preview icon and its preview."
        case .quickKey: "A session asking which date library to use, with its choices as buttons on the island, and the keys Control, Option and Space."
        case .tidy: "A row's clear button, the Clear button and the Mute menu."
        case .wardrobe: "Clawd in a Santa hat with a coffee mug, other hats, and a dancing Clawd."
        case .done: "The Claude Island menu bar menu."
        }
    }
}

// MARK: - Controls

struct TourButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain, link }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label.font(.system(size: 13, weight: kind == .primary ? .semibold : .regular))
        switch kind {
        case .plain:
            label.foregroundStyle(.secondary).opacity(configuration.isPressed ? 0.6 : 1)
        case .link:
            label.foregroundStyle(Color.accentColor).opacity(configuration.isPressed ? 0.6 : 1)
        case .primary, .secondary:
            label
                .foregroundStyle(kind == .primary ? Color.white : Color.primary)
                .padding(.horizontal, 18).frame(minWidth: 96, minHeight: 30)
                .background(Capsule().fill(kind == .primary ? Color.accentColor : Color.primary.opacity(0.1)))
                .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
                .contentShape(Capsule())
        }
    }
}

struct PageDots: View {
    let nav: OnboardingNav
    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<nav.count, id: \.self) { i in
                Circle().fill(Color.primary.opacity(i == nav.index ? 0.85 : 0.22)).frame(width: 6.5, height: 6.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(nav.accessibilityPosition))
    }
}

struct ConnectStatusLine: View {
    let status: HookInstaller.Status
    let error: String?
    var body: some View {
        Group {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                switch status {
                case .connected:
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .partial(let n):
                    Label("Partly connected (\(n) of \(HookInstaller.events.count) hooks). Repair adds the rest.", systemImage: "wrench.and.screwdriver.fill").foregroundStyle(.orange)
                case .notConnected:
                    Label("Not connected yet. Without hooks the island still works from Claude's logs, with fewer details (no permission alerts).", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                case .unavailable(let why):
                    Label(why, systemImage: "info.circle").foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 11.5, weight: status.isConnected ? .semibold : .regular))
        .multilineTextAlignment(.center)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Visuals

private let clawdOrange = Color(red: 0.851, green: 0.467, blue: 0.341)

/// The dark rounded "screen" each page's picture sits on.
struct TourVisual: View {
    let page: OnboardingPage
    let status: HookInstaller.Status
    let animate: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.20, green: 0.13, blue: 0.24)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            content
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08)))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .welcome: WelcomeVisual(animate: animate)
        case .howItWorks: HowVisual(animate: animate)
        case .connect: ConnectVisual(status: status, animate: animate)
        case .reading: ReadingVisual(animate: animate)
        case .opening: OpeningVisual(animate: animate)
        case .quickKey: QuickKeyVisual(animate: animate)
        case .tidy: TidyVisual(animate: animate)
        case .wardrobe: WardrobeVisual(animate: animate)
        case .done: DoneVisual()
        }
    }
}

/// A slice of menu bar with the notch, and the island's wings around it.
struct MiniNotch<Left: View, Right: View>: View {
    var width: CGFloat = 300
    @ViewBuilder var left: Left
    @ViewBuilder var right: Right
    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(Color.black.opacity(0.35)).frame(height: 30)
            UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous)
                .fill(Color.black)
                .frame(width: width, height: 32)
            HStack(spacing: 0) {
                left.frame(width: 64, height: 30)
                Spacer(minLength: 0)
                right.frame(width: 64, height: 30)
            }
            .frame(width: width)
        }
        .frame(maxWidth: .infinity)
    }
}

struct Dot: View {
    let color: Color
    var fraction: Double?
    var size: CGFloat = 7
    var body: some View {
        Group {
            if let fraction {
                ZStack { Circle().fill(color.opacity(0.28)); Pie(fraction: fraction).fill(color) }
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: size, height: size)
    }
}

struct DotRow: View {
    var body: some View {
        HStack(spacing: 4) {
            Dot(color: StatusDotsView.needsYou)
            Dot(color: StatusDotsView.working, fraction: 0.4, size: 9)
            Dot(color: StatusDotsView.done)
        }
    }
}

/// A static session row built from the island's own pieces.
struct MiniRow: View {
    let title: String
    let folder: String
    let detail: String
    let state: SessionState
    var time = "12s"
    var progress: Double?
    var animate = false
    var highlighted = false

    var body: some View {
        HStack(spacing: 10) {
            PixelCritter(mood: Mood(state), animating: animate, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    StateTag(state: state)
                    Spacer(minLength: 4)
                    Text(time).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                }
                Text(RowText.detailLine(folder: folder, detail: detail)).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                if let progress {
                    HStack(spacing: 6) {
                        MiniBar(fraction: progress)
                        Text(RowText.steps(done: Int(progress * 6), total: 6)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(highlighted ? 0.09 : 0)).padding(.horizontal, 4))
    }
}

/// Black panel hanging from the notch (the open island).
struct MiniPanel<Content: View>: View {
    var width: CGFloat = 330
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 26)
            content
        }
        .frame(width: width)
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 16, bottomTrailingRadius: 16, style: .continuous).fill(Color.black))
    }
}

struct WelcomeVisual: View {
    let animate: Bool
    var body: some View {
        VStack(spacing: 0) {
            MiniNotch(width: 300) {
                PixelCritter(mood: .waving, animating: animate, size: 22, worn: [.santa])
            } right: { DotRow() }
            Spacer()
            PixelCritter(mood: .waving, animating: animate, size: 96)
            Spacer()
        }
    }
}

struct HowVisual: View {
    let animate: Bool
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                Node(symbol: "terminal.fill", title: "Claude Code", subtitle: "each session")
                Flow(label: "status hook")
                Node(symbol: "rectangle.topthird.inset.filled", title: "Claude Island", subtitle: "in the notch")
            }
            HStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyingglass")
                Text("No hooks? It reads Claude's logs instead.")
            }
            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                Text("Stays on this Mac. Nothing is sent anywhere.")
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85))
        }
    }

    struct Node: View {
        let symbol: String, title: String, subtitle: String
        var body: some View {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(clawdOrange)
                    .frame(width: 70, height: 56)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    struct Flow: View {
        let label: String
        var body: some View {
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { _ in Circle().fill(Color.white.opacity(0.5)).frame(width: 4, height: 4) }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                }
                Text(label).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            }
            .padding(.bottom, 30)
        }
    }
}

struct ConnectVisual: View {
    let status: HookInstaller.Status
    let animate: Bool
    var body: some View {
        HStack(spacing: 26) {
            VStack(alignment: .leading, spacing: 3) {
                Text("~/.claude/settings.json").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
                    .padding(.bottom, 4)
                ForEach(["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop"], id: \.self) { ev in
                    HStack(spacing: 6) {
                        Image(systemName: status.isConnected ? "checkmark" : "plus").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(status.isConnected ? Color.green : clawdOrange)
                        Text(ev).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.white.opacity(0.75))
                    }
                }
                Text("and 4 more").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.45)))
            VStack(spacing: 10) {
                PixelCritter(mood: status.isConnected ? .hop : .working, animating: animate, size: 64)
                Label(status.isConnected ? "Connected" : "Backed up first", systemImage: status.isConnected ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(status.isConnected ? Color.green : Color.white.opacity(0.75))
            }
        }
    }
}

struct ReadingVisual: View {
    let animate: Bool
    var body: some View {
        VStack(spacing: 30) {
            MiniNotch(width: 300) {
                PixelCritter(mood: .working, animating: animate, size: 22)
            } right: {
                HStack(spacing: 4) {
                    Dot(color: StatusDotsView.working, fraction: 0.35, size: 9)
                    Dot(color: StatusDotsView.needsYou)
                    Dot(color: StatusDotsView.done)
                    Dot(color: .white.opacity(0.3))
                    Text("+2").font(.system(size: 8.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                }
            }
            HStack(alignment: .top, spacing: 22) {
                legend(Dot(color: StatusDotsView.working, fraction: 0.35, size: 12), "Working", .working)
                legend(Dot(color: StatusDotsView.needsYou, size: 12), "Needs you", .waving)
                legend(Dot(color: StatusDotsView.done, size: 12), "Finished", .hop)
                legend(Dot(color: .white.opacity(0.3), size: 12), "Idle", .sleepy)
            }
            Spacer(minLength: 0)
        }
    }

    private func legend(_ dot: Dot, _ name: String, _ mood: Mood) -> some View {
        VStack(spacing: 8) {
            PixelCritter(mood: mood, animating: animate, size: 40)
            HStack(spacing: 5) { dot; Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85)) }
        }
    }
}

struct OpeningVisual: View {
    let animate: Bool
    var body: some View {
        VStack(spacing: 0) {
            MiniPanel(width: 360) {
                VStack(spacing: 0) {
                    MiniRow(title: "Add a dark mode toggle", folder: "web-app", detail: "Running: npm test", state: .working, time: "4m 10s", progress: 0.34, animate: animate)
                    MiniRow(title: "Fix the broken links", folder: "docs-site", detail: "", state: .done, time: "took 2m 9s", highlighted: true)
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "cursorarrow").font(.system(size: 16)).foregroundStyle(.white)
                                .shadow(radius: 2).offset(x: -110, y: 18)
                        }
                    Text("Fixed 4 links in README.md and checked the rest return 200.")
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 50).padding(.trailing, 14).padding(.bottom, 10)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct QuickKeyVisual: View {
    let animate: Bool
    var body: some View {
        VStack(spacing: 22) {
            MiniPanel(width: 330) {
                MiniRow(title: "Add a booking calendar", folder: "booking", detail: "Has a question for you", state: .needsYou, time: "waiting 10s", animate: animate)
                HStack(spacing: 6) {
                    choice(1, "date-fns", star: true)
                    choice(2, "Day.js")
                }
                .padding(.leading, 48).padding(.trailing, 12).padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                Keycap("\u{2303}", "control"); Keycap("\u{2325}", "option"); Keycap("Space", nil, wide: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func choice(_ n: Int, _ label: String, star: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text("\(n)").font(.system(size: 8, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 13, height: 13).background(Circle().fill(Color.white.opacity(0.1)))
            Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white)
            if star { Image(systemName: "star.fill").font(.system(size: 7)).foregroundStyle(Color(red: 0.851, green: 0.467, blue: 0.341)) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.11)))
    }

    struct Keycap: View {
        let glyph: String
        let name: String?
        var wide = false
        init(_ g: String, _ n: String?, wide: Bool = false) { glyph = g; name = n; self.wide = wide }
        var body: some View {
            VStack(spacing: 1) {
                Text(glyph).font(.system(size: wide ? 14 : 20, weight: .medium))
                if let name { Text(name).font(.system(size: 8.5)).foregroundStyle(.white.opacity(0.6)) }
            }
            .foregroundStyle(.white)
            .frame(width: wide ? 130 : 54, height: 48)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.18)))
        }
    }
}

struct TidyVisual: View {
    let animate: Bool
    var body: some View {
        VStack(spacing: 16) {
            MiniPanel(width: 360) {
                VStack(spacing: 0) {
                    HStack {
                        Text("Claude sessions").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                        Spacer()
                        Text("Clear").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 8).frame(height: 18).background(Capsule().fill(Color.white.opacity(0.13)))
                    }
                    .padding(.horizontal, 14).frame(height: 26)
                    MiniRow(title: "Fix the flaky test", folder: "api-server", detail: "", state: .done, time: "took 1m 7s", highlighted: true)
                        .overlay(alignment: .topLeading) {
                            Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                                .frame(width: 15, height: 15).background(Circle().fill(Color(white: 0.26))).offset(x: 2)
                        }
                    HStack {
                        Text("\(QuickKey.display)  jump to what needs you")
                        Spacer()
                        Label("Mute", systemImage: "bell")
                    }
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
                    .padding(.horizontal, 14).frame(height: 24)
                }
            }
            HStack(spacing: 18) {
                quiet("moon.fill", "Focus")
                quiet("arrow.up.left.and.arrow.down.right", "Full screen")
                quiet("bell.slash.fill", "Muted")
            }
            Spacer(minLength: 0)
        }
    }

    private func quiet(_ symbol: String, _ name: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11))
            Text(name).font(.system(size: 10.5))
        }
        .foregroundStyle(.white.opacity(0.75))
    }
}

struct WardrobeVisual: View {
    let animate: Bool
    var body: some View {
        HStack(alignment: .bottom, spacing: 18) {
            ForEach([Accessory.party, .crown, .wizard], id: \.self) { hat in
                PixelCritter(mood: .hop, animating: false, size: 40, worn: [hat])
            }
            PixelCritter(mood: .hop, animating: animate, size: 100, worn: [.santa, .coffee])
            ForEach([Accessory.cowboy, .propeller], id: \.self) { hat in
                PixelCritter(mood: .hop, animating: false, size: 40, worn: [hat])
            }
            LoopingAct(act: .dance, size: 40, animate: animate)
        }
        .padding(.top, 20)
    }
}

/// An act played on a loop (every 3 s), or held mid-move when still.
struct LoopingAct: View {
    let act: Act
    let size: CGFloat
    let animate: Bool
    var body: some View {
        let px = size / CGFloat(ClawdSprite.width)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate)) { ctx in
            let t = animate ? ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: max(3, act.duration + 1)) : 0.45
            let f = act.frame(at: t)
            ClawdFigure(look: ClawdLook(pose: f.pose, worn: f.extras, props: f.props, hue: f.hue), size: size)
                .rotationEffect(.degrees(f.rotation))
                .offset(x: CGFloat(f.dx) * px, y: CGFloat(f.dy) * px * CGFloat(ClawdSprite.pixelAspect))
        }
    }
}

struct DoneVisual: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 13)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.2)))
            }
            .padding(.trailing, 120).frame(height: 24)
            .background(Color.black.opacity(0.35))
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 3.5) {
                    ForEach(["Show Sessions", "Jump to What Needs You", "Mute", "Do a Trick", "Wardrobe and Moves\u{2026}", "Show Tutorial\u{2026}",
                             "Disconnect from Claude Code", "What's New\u{2026}", "Check for Updates\u{2026}", "About Claude Island"], id: \.self) { item in
                        Text(item).font(.system(size: 11)).foregroundStyle(.white.opacity(0.9))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(width: 210, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.17)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.12)))
                .padding(.trailing, 40)
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
    }
}

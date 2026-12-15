import AppKit
import SwiftUI
import IslandCore

private let orange = Color(red: 0.851, green: 0.467, blue: 0.341)

/// The notes bundled in the app (Resources/WhatsNew.json).
enum WhatsNewNotes {
    static var all: [WhatsNewEntry] {
        guard let url = Bundle.main.url(forResource: "WhatsNew", withExtension: "json"),
              let d = try? Data(contentsOf: url) else { return [] }
        return WhatsNew.parse(d)
    }
    static var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
}

extension AppModel {
    /// At launch, before the tour decides anything: after an update, the card drops from the notch
    /// (a moment after launch, so the island is in place). The running version is recorded as seen
    /// when the card is closed ("Got it", Esc, a click outside), so a card still up at quit (or at a
    /// quiet-moment install) shows again at the next launch. Otherwise it is recorded right away.
    func whatsNewOnLaunch(existingInstall: Bool) {
        let d = AppPaths.defaults
        let current = WhatsNewNotes.currentVersion
        let last = WhatsNew.lastSeen(stored: d.string(forKey: WhatsNew.lastSeenKey), existingInstall: existingInstall)
        let entries = WhatsNew.showOnLaunch(lastSeen: last, current: current)
            ? WhatsNew.entries(WhatsNewNotes.all, since: last, current: current) : []
        guard !entries.isEmpty, ProcessInfo.processInfo.environment["CLAUDE_ISLAND_NO_ONBOARDING"] != "1" else {
            d.set(current, forKey: WhatsNew.lastSeenKey)
            return
        }
        IslandLog.write("whats new: updated \(last ?? "?") -> \(current), showing \(entries.map(\.version))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.showWhatsNew(WhatsNewCard(headline: "Updated to \(current)", entries: entries))
        }
    }

    /// "What's New…" in the menu: the running version's notes (and the two before it).
    func showWhatsNewFromMenu() {
        let current = WhatsNewNotes.currentVersion
        let entries = WhatsNew.entries(WhatsNewNotes.all, since: nil, current: current)
        guard !entries.isEmpty else { return }
        showWhatsNew(WhatsNewCard(headline: "What's new in \(current)", entries: entries))
    }

    func showWhatsNew(_ card: WhatsNewCard) {
        if mode != .whatsNew { whatsNewSince = Date() }
        whatsNew = card
        if mode == .whatsNew { onModeChange?(.whatsNew) } else { setMode(.whatsNew) }
    }

    /// "Got it", Esc (ours only) or a click outside: the version counts as seen. Alerts that arrived meanwhile show now (or stay held if it is quiet).
    func dismissWhatsNew() {
        guard mode == .whatsNew else { return }
        AppPaths.defaults.set(WhatsNewNotes.currentVersion, forKey: WhatsNew.lastSeenKey)
        setMode(.collapsed)
        releaseHeldAlerts()
    }

    var whatsNewHeight: CGFloat { whatsNew.map { CGFloat(WhatsNew.cardHeight($0.entries)) } ?? 0 }

    /// For Updates: install only when nobody would notice.
    func updateInstallGate(now: Date = Date()) -> UpdateInstallGate {
        UpdateInstallGate(collapsed: mode == .collapsed,
                          whatsNewOpenSeconds: mode == .whatsNew ? whatsNewSince.map { now.timeIntervalSince($0) } : nil,
                          windowOpen: NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } || !answerRequests.isEmpty,
                          celebrating: act != nil,
                          secondsSinceBusy: lastBusyAt.map { now.timeIntervalSince($0) },
                          userIdleSeconds: Updates.userIdleSeconds())
    }
}

/// The card itself: Clawd (current outfit) waving, the headline, short bullets with symbols, "Got it".
/// Clicks arrive through AppModel.routeClick (the button reports its frame), like every island click.
struct WhatsNewCardView: View {
    @ObservedObject var model: AppModel
    let card: WhatsNewCard
    /// false only for offscreen renders (ImageRenderer can't draw the Core Animation loop).
    var animating = true
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                PixelCritter(mood: .waving, animating: animating && !AppModel.reduceMotion, size: 40, worn: model.worn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.headline).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    if let t = card.entries.first?.title {
                        Text(t).font(.system(size: 11.5)).foregroundStyle(orange)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: 44)
            .padding(.bottom, 12)
            let notes = VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(card.entries.enumerated()), id: \.element.version) { i, e in
                        if card.entries.count > 1 {
                            Text(i == 0 ? "Version \(e.version)" : "Version \(e.version) \u{00B7} \(e.title)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(contrast == .increased ? 0.75 : 0.45))
                                .padding(.top, i > 0 ? 8 : 0)
                        }
                        ForEach(e.bullets, id: \.text) { b in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: b.symbol)
                                    .font(.system(size: 12, weight: .medium)).foregroundStyle(orange)
                                    .frame(width: 18)
                                    .accessibilityHidden(true)
                                Text(b.text).font(.system(size: 11.5))
                                    .foregroundStyle(.white.opacity(contrast == .increased ? 0.95 : 0.82))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            // Scroll only when the notes outgrow the card's cap (and never offscreen, where a
            // ScrollView draws nothing).
            if animating && WhatsNew.cardHeight(card.entries) >= WhatsNew.maxHeight {
                ScrollView(.vertical, showsIndicators: false) { notes }.frame(minHeight: 0, maxHeight: .infinity)
            } else {
                notes.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
            }
            HStack {
                Spacer()
                Text("Got it")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 16).frame(height: 26)
                    .background(Capsule().fill(model.hoveredButton == Self.buttonKey ? orange.opacity(0.85) : orange))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model] in model.whatsNewButtonFrame = $0 }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { model.dismissWhatsNew() }
            }
            .frame(height: 30)
            .padding(.top, 6)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(card.headline))
    }

    static let buttonKey = "whatsNew.gotIt"
    static let width: CGFloat = 400
}

/// "Install Updates Automatically" as a checkmark item in the island's menu (public builds only).
struct AutoUpdateToggle: View {
    @State private var on = Updates.shared.automatic
    var body: some View {
        Toggle("Install Updates Automatically", isOn: $on)
            .onChange(of: on) { _, v in Updates.shared.automatic = v }
            .onAppear { on = Updates.shared.automatic }
    }
}

/// `--render-whatsnew <dir> [<WhatsNew.json>]`: the card offscreen (ImageRenderer), as after updating
/// from 1.0.3 to 1.0.4, after skipping a few versions (three, the cap), with increased contrast.
@MainActor
enum WhatsNewRenders {
    static func render(to dir: URL, notes: URL?) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let all = notes.flatMap { try? Data(contentsOf: $0) }.map(WhatsNew.parse) ?? WhatsNewNotes.all
        guard let newest = all.map(\.version).max(by: { WhatsNew.compare($0, $1) == .orderedAscending }) else {
            FileHandle.standardError.write(Data("no what's-new entries\n".utf8)); return 1
        }
        var failures: Int32 = 0
        let model = AppModel()
        model.worn = [.santa]
        func shot(_ name: String, since: String?, headline: String, contrast: ColorSchemeContrast = .standard, hover: Bool = false) {
            let card = WhatsNewCard(headline: headline, entries: WhatsNew.entries(all, since: since, current: newest))
            model.hoveredButton = hover ? WhatsNewCardView.buttonKey : nil
            let h = CGFloat(WhatsNew.cardHeight(card.entries))
            let view = WhatsNewCardView(model: model, card: card, animating: false)
                .frame(width: WhatsNewCardView.width, height: h, alignment: .top)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous).fill(.black))
                .padding(12)
                .background(Color(white: 0.85))
                .environment(\.colorScheme, .dark)
                .environment(\._colorSchemeContrast, contrast)
            let rr = ImageRenderer(content: view)
            rr.scale = 2
            guard let img = rr.cgImage, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                failures += 1; return
            }
            let url = dir.appendingPathComponent("\(name).png")
            do { try png.write(to: url); print(url.path) } catch { failures += 1 }
        }
        let previous = all.map(\.version).filter { WhatsNew.compare($0, newest) == .orderedAscending }
            .max { WhatsNew.compare($0, $1) == .orderedAscending }
        shot("01-updated", since: previous, headline: "Updated to \(newest)")
        shot("02-skipped-versions", since: "1.0.0", headline: "Updated to \(newest)")
        shot("03-increased-contrast", since: previous, headline: "Updated to \(newest)", contrast: .increased, hover: true)
        shot("04-from-menu", since: nil, headline: "What's new in \(newest)")
        return failures == 0 ? 0 : 1
    }
}

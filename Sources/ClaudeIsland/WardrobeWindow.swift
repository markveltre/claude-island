import AppKit
import SwiftUI
import IslandCore

/// The wardrobe: a small vibrant window with a large live preview of Clawd and a grid of items per
/// slot. One instance; closing it frees its views (nothing animates while it is closed).
@MainActor
enum WardrobeWindow {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?

    static func close() { window?.close() }

    static func show() {
        guard let model = AppDelegate.shared?.model else { return }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 660),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Wardrobe and Moves"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.isMovableByWindowBackground = true

            let fx = NSVisualEffectView()
            fx.material = .underWindowBackground
            fx.blendingMode = .behindWindow
            fx.state = .active
            let host = NSHostingView(rootView: WardrobeTabs(model: model, state: model.wardrobe))
            host.translatesAutoresizingMaskIntoConstraints = false
            fx.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: fx.leadingAnchor), host.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
                host.topAnchor.constraint(equalTo: fx.topAnchor), host.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            ])
            w.contentView = fx
            w.center()
            window = w
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated {
                    // Drop the views so the preview's timeline stops; the window object is rebuilt next time.
                    window?.contentView = nil
                    window = nil
                    if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
                    closeObserver = nil
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Outfits and Moves, switched at the top.
struct WardrobeTabs: View {
    enum Tab: String, CaseIterable { case outfits = "Outfits", moves = "Moves" }
    let model: AppModel
    @ObservedObject var state: WardrobeState
    @State var tab: Tab = .outfits

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            .padding(.top, 36)      // under the transparent title bar
            .padding(.bottom, 12)
            switch tab {
            case .outfits: WardrobeView(model: model, state: state)
            case .moves: MovesView(model: model, state: state)
            }
        }
        .frame(minWidth: 470, minHeight: 520)
    }
}

struct WardrobeView: View {
    /// Actions only (not observed): the view re-renders on wardrobe changes, not session churn.
    let model: AppModel
    @ObservedObject var state: WardrobeState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                preview
                Toggle(isOn: Binding(get: { state.seasonalOn }, set: { model.setSeasonal($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Seasonal outfits").font(.system(size: 13, weight: .medium))
                        Text("Santa hat in December, pumpkin in October, sunglasses in summer, coffee before 11. Picking an item for a slot overrides it.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.6)))
                ForEach([Slot.hat, .face, .held], id: \.self) { slot in
                    section(slot)
                }
                Text(statsLine).font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    // MARK: preview

    private var preview: some View {
        // Live: Clawd looks around at 1.5 fps while the window is open (still with Reduce Motion).
        TimelineView(.animation(minimumInterval: 1 / 1.5, paused: reduceMotion)) { ctx in
            let poses = ["open", "left", "open", "right"]
            let eyes = reduceMotion ? "open" : poses[Int(ctx.date.timeIntervalSinceReferenceDate * 1.5) % poses.count]
            ClawdFigure(look: ClawdLook(pose: ClawdSprite.Pose(eyes: eyes), worn: state.worn), size: 150)
        }
        .padding(.top, 54)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.black))
        .overlay(alignment: .bottomLeading) {
            Text(state.worn.isEmpty ? "No outfit" : state.worn.map(\.title).joined(separator: " \u{00B7} "))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(contrast == .increased ? 0.9 : 0.6))
                .padding(12)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Preview: Clawd wearing \(state.worn.isEmpty ? "nothing" : state.worn.map(\.title).joined(separator: ", "))"))
    }

    // MARK: grid

    private func section(_ slot: Slot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title(slot)).font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 120), spacing: 8)], spacing: 8) {
                tile(slot, .auto)
                tile(slot, .none)
                ForEach(Accessory.wearable(slot), id: \.self) { a in tile(slot, .item(a)) }
            }
        }
    }

    private func title(_ s: Slot) -> String {
        switch s { case .hat: "Hats"; case .face: "Face"; case .held: "Held" }
    }

    @ViewBuilder private func tile(_ slot: Slot, _ c: Choice) -> some View {
        let selected = (state.choices[slot] ?? .auto) == c
        let item: Accessory? = if case .item(let a) = c { a } else { nil }
        let locked = item.map { !Unlocks.isUnlocked($0, state.stats) } ?? false
        Button {
            guard !locked else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { model.choose(c, for: slot) }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black)
                    switch c {
                    case .auto:
                        let s = Outfit.seasonal(slot, now: Date())
                        if let s, state.seasonalOn { thumb(s) } else {
                            Image(systemName: "calendar").font(.system(size: 18)).foregroundStyle(.white.opacity(0.6))
                        }
                    case .none:
                        Image(systemName: "circle.slash").font(.system(size: 18)).foregroundStyle(.white.opacity(0.5))
                    case .item(let a):
                        thumb(a).saturation(locked ? 0 : 1).opacity(locked ? 0.35 : 1)
                    }
                    if locked {
                        Image(systemName: "lock.fill").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
                    }
                }
                .frame(height: 64)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.white.opacity(contrast == .increased ? 0.35 : 0.08),
                                  lineWidth: selected ? 2.5 : 1))
                VStack(spacing: 1) {
                    Text(label(c)).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
                    if let item, let p = Unlocks.progress(item, state.stats) {
                        Text(p).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else if case .auto = c {
                        Text(state.seasonalOn ? (Outfit.seasonal(slot, now: Date())?.title ?? "Nothing now") : "Off")
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .foregroundStyle(locked ? .secondary : .primary)
                .frame(height: 28, alignment: .top)   // same height with or without a second line
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .help(locked ? "Locked: \(item.flatMap { Unlocks.progress($0, state.stats) } ?? "")" : label(c))
        .accessibilityLabel(Text(label(c) + (locked ? ", locked" : "") + (selected ? ", selected" : "")))
    }

    private func label(_ c: Choice) -> String {
        switch c { case .auto: "Seasonal"; case .none: "None"; case .item(let a): a.title }
    }

    /// Clawd wearing just this item, small (pixel art, not an SF Symbol).
    private func thumb(_ a: Accessory) -> some View {
        ClawdFigure(look: ClawdLook(worn: [a]), size: 40).offset(y: 8)
    }

    private var statsLine: String {
        let s = state.stats
        return "\(s.finishedSessions) sessions finished \u{00B7} \(s.daysUsed) days \u{00B7} \(s.bigDays) big days"
    }
}

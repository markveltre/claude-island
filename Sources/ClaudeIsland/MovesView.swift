import SwiftUI
import IslandCore

/// The Moves tab: which moves Clawd does on the closed island, and how often. A tile performs its
/// move while the pointer is on it; a click switches it on or off.
struct MovesView: View {
    /// Actions only (not observed), as in WardrobeView.
    let model: AppModel
    @ObservedObject var state: WardrobeState
    /// Offscreen renders: plain stacks (no scroll view), nothing hovered.
    var rendering = false
    @State private var hovered: Act?
    @State private var since = Date()
    /// The tile that plays along after "Do a Trick Now".
    @State private var trick: Act?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if rendering { content } else { ScrollView { content } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: trickNow) {
                Label("Do a Trick Now", systemImage: "sparkles").font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(reduceMotion)
            pace
            if reduceMotion {
                Label("Reduce Motion is on in System Settings, so Clawd stays still.", systemImage: "figure.stand")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Text("Moves").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(allOn ? "Turn All Off" : "Turn All On") {
                    var m = state.moves
                    m.off = allOn ? Set(Act.moves) : []
                    model.setMoves(m)
                }
                .buttonStyle(.link).font(.system(size: 11))
            }
            grid
            Text(footer).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private var allOn: Bool { state.moves.off.isEmpty }

    private var footer: String {
        if state.moves.off.count == Act.moves.count { return "Every move is off, so Clawd stays still." }
        if state.moves.available(Date()).isEmpty { return "The only move that's on is out of season." }
        return "Hover to preview, click to turn on or off. Alerts always come first, and Clawd stays still while muted, in Focus, or when another app is full screen."
    }

    // MARK: how often

    private var pace: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("How often").font(.system(size: 13, weight: .medium))
                Spacer()
                Text(state.moves.frequency.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Picker("How often", selection: Binding(get: { state.moves.frequency }, set: { f in change { $0.frequency = f } })) {
                ForEach(MoveFrequency.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Divider()
            Toggle(isOn: Binding(get: { state.moves.whileWorking }, set: { on in change { $0.whileWorking = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Also while chats are working").font(.system(size: 13, weight: .medium))
                    Text("Clawd goes back to typing between moves.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.6)))
    }

    private func change(_ edit: (inout MoveSettings) -> Void) {
        var m = state.moves
        edit(&m)
        model.setMoves(m)
    }

    private func trickNow() {
        guard let a = model.doTrick() else { return }
        since = Date()
        trick = a
        let began = since
        DispatchQueue.main.asyncAfter(deadline: .now() + a.duration) { if since == began { trick = nil } }
    }

    // MARK: tiles

    private var grid: some View {
        Grid(alignment: .top, horizontalSpacing: 8, verticalSpacing: 12) {
            ForEach(Array(stride(from: 0, to: Act.moves.count, by: 4)), id: \.self) { i in
                GridRow { ForEach(Act.moves[i..<min(i + 4, Act.moves.count)], id: \.self) { tile($0) } }
            }
        }
    }

    private func tile(_ a: Act) -> some View {
        let on = state.moves.isOn(a), season = a.inSeason(Date())
        let playing = (hovered == a || trick == a) && !reduceMotion
        return Button { change { $0.toggle(a) } } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black)
                    Group {
                        if playing {
                            ActCritter(act: a, since: since, size: 40, worn: state.worn, repeats: true)
                        } else {
                            ActStill(act: a, size: 40, worn: state.worn)
                        }
                    }
                    .offset(y: 6)
                    .saturation(on || playing ? 1 : 0).opacity(on || playing ? 1 : 0.4)
                }
                .frame(height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.white.opacity(0.5)))
                        .background(Circle().fill(on ? .white : .clear).padding(2))
                        .padding(5)
                }
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(on ? Color.accentColor : Color.white.opacity(contrast == .increased ? 0.35 : 0.08), lineWidth: on ? 2 : 1))
                VStack(spacing: 1) {
                    Text(a.title).font(.system(size: 11, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                    if a == .snowball {
                        Text(season ? "Winter only" : "Back in December").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .foregroundStyle(on ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { since = Date(); hovered = a; trick = nil } else if hovered == a { hovered = nil }
        }
        .accessibilityLabel(Text(a.title + (on ? ", on" : ", off")))
    }
}

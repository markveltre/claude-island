import SwiftUI
import IslandCore

/// Under a parent row: "2 helper runs · 1 working" with a disclosure chevron; unfolded, one quiet
/// line per helper (state dot, name, what it is doing, time). Helpers have no buttons of their own:
/// they are headless runs with nothing to jump to.
struct NestBlock: View {
    @ObservedObject var model: AppModel
    let parent: Session
    let kids: [Session]
    let now: Date
    @Environment(\.colorSchemeContrast) private var contrast
    static let keyPrefix = "nest|"
    private var key: String { Self.keyPrefix + parent.id }
    private var expanded: Bool { model.nestExpanded.contains(parent.id) }
    private var hover: Bool { model.hoveredButton == key }
    private var dim: Double { contrast == .increased ? 0.85 : 0.55 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .animation(spring, value: expanded)
                Text(Nesting.summary(kids.map(\.state)))
                    .font(.system(size: 10.5)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(hover ? 0.9 : dim))
            .frame(height: Nesting.lineHeight)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model, key] in model.answerButtonFrames[key] = $0 }
            .onDisappear { [model, key] in model.answerButtonFrames[key] = nil }
            .help(expanded ? "Hide the helper runs" : "Show the helper runs this session started")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(Nesting.summary(kids.map(\.state))))
            .accessibilityHint(Text(expanded ? "Hides them" : "Shows them"))
            .accessibilityValue(Text(expanded ? "shown" : "hidden"))
            .accessibilityAction { model.toggleNest(parent.id) }

            if expanded {
                ForEach(kids.prefix(Nesting.maxShown)) { k in child(k) }
                if kids.count > Nesting.maxShown {
                    Text("+\(kids.count - Nesting.maxShown) more")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(dim * 0.8))
                        .frame(height: Nesting.childHeight).padding(.leading, 20)
                }
            }
        }
        .padding(.leading, 48).padding(.trailing, 14)
        .frame(height: Nesting.height(children: kids.count, expanded: expanded), alignment: .top)
        .clipped()
    }

    private func child(_ k: Session) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color(k.state)).frame(width: 6, height: 6)
            Text(k.displayName).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            Text(k.state == .done || k.state == .idle ? RowText.state(k.state) : k.displayStep)
                .font(.system(size: 10.5)).foregroundStyle(.white.opacity(dim)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let c = RowClock.make(k, now: now) {
                Text(c.text).font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(dim * 0.8))
                    .lineLimit(1).fixedSize()
                    .accessibilityLabel(Text(c.spoken))
            }
        }
        .frame(height: Nesting.childHeight)
        .padding(.leading, 20)
        .accessibilityElement(children: .combine)
    }

    private func color(_ s: SessionState) -> Color {
        switch s {
        case .working: StatusDotsView.working
        case .needsYou: StatusDotsView.needsYou
        case .done: StatusDotsView.done
        case .idle: .white.opacity(0.35)
        }
    }
}

import SwiftUI
import IslandCore

private let orange = Color(red: 0.851, green: 0.467, blue: 0.341)

/// Claude's question with its options as buttons, under a needs-you row. One question at a time
/// ("Question 1 of 2"); a multi-select question shows toggles and a Send button. Clicks arrive through
/// AppModel.routeClick (the buttons report their frames), like every other click on the island.
struct AnswerPanel: View {
    @ObservedObject var model: AppModel
    let request: AnswerRequest
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let draft = model.answerDrafts[request.id] ?? AnswerDraft()
        let index = min(draft.current, request.questions.count - 1)
        let q = request.questions[index]
        VStack(alignment: .leading, spacing: CGFloat(AnswerLayout.spacing)) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    if let h = q.header, !h.isEmpty {
                        Text(h.uppercased()).font(.system(size: 8.5, weight: .bold)).foregroundStyle(orange)
                    }
                    if request.questions.count > 1 {
                        Text("Question \(index + 1) of \(request.questions.count)")
                            .font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                    }
                    if q.multiSelect {
                        Text("Pick any").font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                    }
                }
                Text(LastMessage.stripMarkdown(q.text))
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.95))
                    .lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: CGFloat(AnswerLayout.questionHeight) - 4, alignment: .topLeading)
            .accessibilityElement(children: .combine)
            Grid(horizontalSpacing: CGFloat(AnswerLayout.spacing), verticalSpacing: CGFloat(AnswerLayout.spacing)) {
                ForEach(Array(stride(from: 0, to: q.options.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(start..<min(start + 2, q.options.count), id: \.self) { i in
                            optionButton(q, i, picked: draft.isPicked(q.options[i].label, in: request))
                        }
                    }
                }
            }
            if q.multiSelect {
                HStack {
                    Spacer(minLength: 0)
                    sendButton(enabled: q.options.contains { draft.isPicked($0.label, in: request) })
                }
            }
        }
        .padding(.leading, 54).padding(.trailing, 16).padding(.top, 2)
        .frame(height: CGFloat(AnswerLayout.height(options: q.options.count, multiSelect: q.multiSelect)), alignment: .topLeading)
    }

    /// Claude marks its suggestion with " (Recommended)" at the end of the label (its tool instructions
    /// ask it to). Shown as a small star instead, so the label itself fits; the answer sent is the full label.
    static func recommended(_ label: String) -> (label: String, recommended: Bool) {
        let suffix = " (Recommended)"
        guard label.hasSuffix(suffix), label.count > suffix.count else { return (label, false) }
        return (String(label.dropLast(suffix.count)), true)
    }

    private func key(_ suffix: String) -> String { "\(request.id)|\(suffix)" }

    private func optionButton(_ q: AnswerRequest.Question, _ i: Int, picked: Bool) -> some View {
        let o = q.options[i]
        let k = key(String(i))
        let hover = model.hoveredButton == k
        return HStack(spacing: 6) {
            Text("\(i + 1)")
                .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(picked ? .white : .white.opacity(0.55))
                .frame(width: 15, height: 15)
                .background(Circle().fill(Color.white.opacity(picked ? 0.25 : 0.1)))
            let shown = Self.recommended(o.label)
            Text(shown.label)
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white)
                .lineLimit(1).truncationMode(.tail)
            if shown.recommended {
                Image(systemName: "star.fill").font(.system(size: 8))
                    .foregroundStyle(picked ? .white : orange)
                    .help("Claude recommends this one")
            }
            Spacer(minLength: 0)
            if q.multiSelect {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(picked ? 1 : 0.4))
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: CGFloat(AnswerLayout.buttonHeight), maxHeight: CGFloat(AnswerLayout.buttonHeight))
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(picked ? orange.opacity(0.9) : Color.white.opacity(hover ? 0.2 : (contrast == .increased ? 0.18 : 0.11)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(contrast == .increased ? 0.35 : 0), lineWidth: 0.8)
        )
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model] in model.answerButtonFrames[k] = $0 }
        .onDisappear { [model] in model.answerButtonFrames[k] = nil }
        .help(o.detail ?? o.label)
        .accessibilityElement()
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(Text((q.multiSelect ? "" : "Answer ") + Self.recommended(o.label).label
                                 + (Self.recommended(o.label).recommended ? ", recommended" : "")))
        .accessibilityHint(Text(o.detail ?? (q.multiSelect ? "Toggles this choice" : "Sends this answer to Claude")))
        .accessibilityAction { model.pickAnswer(request.id, i) }
    }

    private func sendButton(enabled: Bool) -> some View {
        let k = key("send")
        let hover = model.hoveredButton == k
        return HStack(spacing: 4) {
            Text("Send")
            Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold))
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(enabled ? 1 : 0.45))
        .padding(.horizontal, 14)
        .frame(height: CGFloat(AnswerLayout.sendHeight) - 4)
        .background(Capsule().fill(enabled ? orange.opacity(hover ? 1 : 0.9) : Color.white.opacity(0.1)))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel")) } action: { [model] in model.answerButtonFrames[k] = $0 }
        .onDisappear { [model] in model.answerButtonFrames[k] = nil }
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Send answer"))
        .accessibilityHint(Text(enabled ? "Sends your choices to Claude" : "Pick at least one choice first"))
        .accessibilityAction { model.submitAnswer(request.id) }
    }
}

/// Shown for a moment after the owner answered, until Claude's next step arrives.
struct AnswerSentLine: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text("Sent to Claude").foregroundStyle(.white.opacity(0.8))
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.leading, 54)
        .frame(maxWidth: .infinity, minHeight: CGFloat(AnswerLayout.sentHeight), alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

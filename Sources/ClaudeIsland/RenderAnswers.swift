import AppKit
import SwiftUI
import IslandCore

/// `ClaudeIsland --render-answers <dir>`: the answer panel in its states as PNGs (offscreen
/// ImageRenderer, no window), drawn with the real SessionRow / AnswerPanel on the island's black.
@MainActor
enum AnswerRenders {
    static func render(to dir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let single = #"{"session_id":"demo","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which date library should we use for the booking page?","header":"Library","options":[{"label":"date-fns (Recommended)","description":"Small, tree-shakable"},{"label":"Day.js","description":"Tiny, Moment-like API"},{"label":"Luxon","description":"Time zones built in"}],"multiSelect":false}]}}"#
        let multi = #"{"session_id":"demo","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which checks should run before every release?","header":"Checks","options":[{"label":"Unit tests","description":""},{"label":"Lint","description":""},{"label":"Screenshots","description":""},{"label":"Size budget","description":""}],"multiSelect":true},{"question":"Ship today?","header":"Ship","options":[{"label":"Yes"},{"label":"Tomorrow"}],"multiSelect":false}]}}"#
        let now = Date()
        var failures: Int32 = 0
        func shot(_ name: String, _ text: String?, picks: [Int] = [], hover: Int? = nil, second: Bool = false, sent: Bool = false,
                  contrast: ColorSchemeContrast = .standard) {
            let model = AppModel()
            var s = Session(id: "demo", now: now.addingTimeInterval(-42))
            s.state = .needsYou
            s.cwd = "/Users/demo/Projects/Booking"
            s.firstPrompt = "Add a booking calendar"
            s.attentionReason = "Has a question for you"
            var r: AnswerRequest?
            if let text {
                r = AnswerRequest.parse(text, id: "q-1-2", createdAt: now)
                model.answerRequests = r.map { [$0] } ?? []
                var d = AnswerDraft()
                if second, let r { _ = d.pick(1, in: r); _ = d.submit(in: r) }
                for i in picks { if let r { _ = d.pick(i, in: r) } }
                if let r { model.answerDrafts[r.id] = d }
                model.hoveredButton = hover.map { "q-1-2|\($0)" }
            }
            if sent { model.answersSent["demo"] = now }
            let h: CGFloat = r.map { r in
                let q = r.questions[second ? 1 : 0]
                return CGFloat(AnswerLayout.height(options: q.options.count, multiSelect: q.multiSelect))
            } ?? (sent ? CGFloat(AnswerLayout.sentHeight) : 0)
            let view = SessionRow(model: model, session: s, now: now, estimate: nil, animate: false)
                .frame(width: NotchGeometry.expandedWidth)
                .padding(.vertical, 8)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous).fill(.black))
                .frame(height: IslandLayout.rowHeight + h + 16)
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
        shot("01-single-choice", single)
        shot("02-single-hover", single, hover: 1)
        shot("03-multi-select-two-picked", multi, picks: [0, 2], hover: 4)
        shot("04-multi-select-none-picked", multi)
        shot("05-second-question", multi, second: true)
        shot("06-sent", nil, sent: true)
        shot("07-increased-contrast", single, contrast: .increased)
        return failures == 0 ? 0 : 1
    }

    /// `--render-nesting <dir>`: a parent row with its helper runs folded and unfolded.
    static func renderNesting(to dir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        var failures: Int32 = 0
        func kid(_ id: String, _ name: String, _ st: SessionState, _ step: String, _ ago: Double) -> Session {
            var k = Session(id: id, now: now.addingTimeInterval(-ago))
            k.state = st; k.firstPrompt = name; k.stepLabel = step; k.cwd = "/tmp/run"
            return k
        }
        let kids = [kid("k1", "Summarise the changelog", .working, "Reading CHANGELOG.md", 12),
                    kid("k2", "Check the links", .working, "Running curl", 40),
                    kid("k3", "Draft release notes", .done, "Finished", 95)]
        for (name, expanded, contrast) in [("01-folded", false, ColorSchemeContrast.standard), ("02-unfolded", true, .standard),
                                           ("03-unfolded-increased-contrast", true, .increased)] {
            let model = AppModel()
            model.worn = [.santa]   // the parent's Clawd wears the outfit, as on every other row
            var s = Session(id: "parent", now: now.addingTimeInterval(-300))
            s.state = .working; s.cwd = "/Users/demo/Projects/Release"; s.firstPrompt = "Prepare the 2.0 release"
            s.stepLabel = "Waiting on helpers"
            model.children = ["parent": kids]
            if expanded { model.nestExpanded = ["parent"] }
            let h = CGFloat(Nesting.height(children: kids.count, expanded: expanded))
            let view = SessionRow(model: model, session: s, now: now, estimate: nil, animate: false)
                .frame(width: NotchGeometry.expandedWidth)
                .padding(.vertical, 8)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous).fill(.black))
                .frame(height: IslandLayout.rowHeight + h + 16)
                .environment(\.colorScheme, .dark)
                .environment(\._colorSchemeContrast, contrast)
            let rr = ImageRenderer(content: view)
            rr.scale = 2
            guard let img = rr.cgImage, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                failures += 1; continue
            }
            let url = dir.appendingPathComponent("\(name).png")
            do { try png.write(to: url); print(url.path) } catch { failures += 1 }
        }
        return failures == 0 ? 0 : 1
    }
}

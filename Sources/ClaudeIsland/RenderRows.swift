import AppKit
import SwiftUI
import IslandCore

/// `ClaudeIsland --render-rows <dir>`: the open list's rows in each state, plus the bulge, as PNGs
/// (offscreen ImageRenderer, no window), wearing December's outfit. For before/after checks.
@MainActor
enum RowRenders {
    static func task(_ id: String, _ status: String) -> JSONObject { ["id": id, "content": "Step \(id)", "status": status] }

    static func sessions(now: Date) -> [Session] {
        func make(_ id: String, _ st: SessionState, title: String?, prompt: String?, cwd: String, step: String,
                  stepAgo: Double, stateAgo: Double, requestAgo: Double, reason: String? = nil) -> Session {
            var s = Session(id: id, now: now.addingTimeInterval(-requestAgo))
            s.state = st; s.title = title; s.firstPrompt = prompt; s.cwd = cwd
            s.stepLabel = step; s.stepStartedAt = now.addingTimeInterval(-stepAgo)
            s.stateSince = now.addingTimeInterval(-stateAgo); s.attentionReason = reason
            RowRenders.extra(&s, now: now, requestAgo: requestAgo, stateAgo: stateAgo)
            return s
        }
        var working = make("w", .working, title: nil, prompt: "Add a dark mode toggle", cwd: "/Users/demo/web-app",
                           step: "Running: npm test", stepAgo: 21, stateAgo: 250, requestAgo: 250)
        working.progress.newTurn()
        working.progress.apply(tool: "TodoWrite", input: ["todos": ["1", "2", "3", "4", "5"].enumerated().map {
            task($0.element, $0.offset < 2 ? "completed" : ($0.offset == 2 ? "in_progress" : "pending")) }])
        let needs = make("n", .needsYou, title: nil, prompt: "Migrate the users table", cwd: "/Users/demo/api-server",
                         step: "Bash", stepAgo: 180, stateAgo: 180, requestAgo: 400, reason: "Wants permission: Bash")
        let done = make("d", .done, title: nil, prompt: "Fix the broken links", cwd: "/Users/demo/docs-site",
                        step: "Finished", stepAgo: 30, stateAgo: 30, requestAgo: 282)
        let idle = make("i", .idle, title: "SOC II", prompt: nil, cwd: "/Users/demo/soc2-evidence",
                        step: "Idle", stepAgo: 1500, stateAgo: 1500, requestAgo: 1800)
        let folder = make("f", .working, title: "t1-88", prompt: nil, cwd: "/private/tmp/t1",
                          step: "Reading /Users/demo/Projects/ClaudeIsland/Sources/IslandCore/SessionStore.swift", stepAgo: 5, stateAgo: 65, requestAgo: 65)
        let long = make("l", .done, title: nil, prompt: "Rewrite the onboarding flow so first-time users see the connect step before anything else and can skip it",
                        cwd: "/Users/demo/Projects/ClaudeIsland", step: "Finished", stepAgo: 3, stateAgo: 3, requestAgo: 3725)
        return [needs, working, folder, done, long, idle]
    }

    static func render(to dir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        var failures: Int32 = 0
        let model = AppModel()
        model.worn = [.santa]
        RowRenders.prepare(model, now: now)
        let rows = sessions(now: now)
        func write(_ name: String, _ v: some View) {
            let rr = ImageRenderer(content: v.environment(\.colorScheme, .dark))
            rr.scale = 2
            guard let img = rr.cgImage, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                failures += 1; return
            }
            let url = dir.appendingPathComponent("\(name).png")
            do { try png.write(to: url); print(url.path) } catch { failures += 1 }
        }
        let list = VStack(spacing: 0) {
            ForEach(rows) { s in
                SessionRow(model: model, session: s, now: now, estimate: model.estimate(for: s, now: now), animate: false)
            }
        }
        .frame(width: NotchGeometry.expandedWidth)
        .padding(.top, 4).padding(.bottom, 8)
        .clipped()   // the real list is a ScrollView, which clips like this
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous).fill(.black))
        write("rows", list)
        write("bulge-needs-you", BulgeView(model: model, bulge: Bulge(title: "Migrate the users table", subtitle: "Wants permission: Bash", state: .needsYou), animating: false)
            .frame(width: NotchGeometry.bulgeWidth).background(Color.black))
        write("bulge-done", BulgeView(model: model, bulge: Bulge(title: "Fix the broken links", subtitle: "Fixed 4 links in README.md", state: .done), animating: false)
            .frame(width: NotchGeometry.bulgeWidth).background(Color.black))
        // The collapsed strip on a 33.5 pt notch, beside the notch and as a chin under it.
        let geo = NotchGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1710, height: 1107), notchWidth: 185, height: 33.5, hasNotch: true)
        for (name, w) in [("strip-wings", WingLayout(left: 26, right: 34, chin: false)), ("strip-chin", WingLayout(left: 0, right: 0, chin: true))] {
            let L = IslandLayout.make(geo: geo, mode: .collapsed, rows: rows.count, hasSessions: true, wings: w)
            if L.window != L.window.integral || L.window.maxY != geo.screenFrame.maxY { print("panel not on whole points: \(L.window)"); failures += 1 }
            write(name, WingContent(model: model, layout: L).frame(width: L.strip.width, height: L.strip.height)
                .background(Color.black).clipped().padding(8).background(Color.blue))
        }
        return failures == 0 ? 0 : 1
    }

    static func extra(_ s: inout Session, now: Date, requestAgo: Double, stateAgo: Double) {
        s.requestStartedAt = now.addingTimeInterval(-requestAgo)
        if s.state == .done { s.lastRequestSeconds = requestAgo - stateAgo }
    }
    /// Three past requests of ~7 min in web-app's folder, so its row can show time left.
    static func prepare(_ m: AppModel, now: Date) {
        for t in [400.0, 420, 440] { m.store.requests.record(folder: "/Users/demo/web-app", seconds: t) }
    }
}

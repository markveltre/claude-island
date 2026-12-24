import AppKit
import SwiftUI
import IslandCore

/// `ClaudeIsland --render-moves <dir>`: every move as a film strip in the real wing (26 x 33.5 pt),
/// drawn from the layers the island animates, plus the Moves tab. Offscreen, no window.
/// `ClaudeIsland --measure-moves [seconds]`: the app's processor use, still and then Nonstop, in a
/// window that is never shown.
/// `ClaudeIsland --check-moves`: the app's own logic for when moves stop and start (no window, silent).
@MainActor
enum MoveRenders {
    static func render(to dir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var failures: Int32 = 0
        func save(_ img: CGImage?, _ name: String) {
            let url = dir.appendingPathComponent("\(name).png")
            guard let img, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]),
                  (try? png.write(to: url)) != nil else { failures += 1; return }
            print(url.path)
        }
        for (name, acts) in [("moves-new", Array(Act.moves.filter { !old.contains($0) })), ("moves-old", old)] {
            save(sheet(acts, worn: [.santa]), name)
        }
        let model = AppModel()
        model.wardrobe.worn = [.santa]
        var m = MoveSettings(); m.toggle(.sneeze); m.toggle(.peek)
        model.wardrobe.moves = m
        for (name, scheme) in [("tab-light", ColorScheme.light), ("tab-dark", .dark)] {
            let v = MovesView(model: model, state: model.wardrobe, rendering: true).padding(.top, 16).frame(width: 470)
                .background(scheme == .dark ? Color(white: 0.15) : Color(white: 0.95)).environment(\.colorScheme, scheme)
            let r = ImageRenderer(content: v)
            r.scale = 2
            save(r.cgImage, name)
        }
        return failures == 0 ? 0 : 1
    }

    private static let old: [Act] = [.backflip, .moonwalk, .juggle, .peek, .yawnStretch, .sneeze]

    /// One row per move, 12 moments across.
    private static func sheet(_ acts: [Act], worn: [Accessory]) -> CGImage? {
        let cell = CGSize(width: 26, height: 33.5), gap: CGFloat = 3, columns = 12, scale: CGFloat = 4
        let size = CGSize(width: CGFloat(columns) * (cell.width + gap), height: CGFloat(acts.count) * (cell.height + gap))
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        for (row, a) in acts.enumerated() {
            let box = ActFilm.box(22)
            let v = ActPlayerView(frame: CGRect(origin: .zero, size: box.size))
            let film = v.place(.init(act: a, since: Date(), worn: worn, size: 22), scale: scale)
            for c in 0..<columns {
                v.show(film, at: c * (film.images.count - 1) / columns)
                let r = CGRect(x: CGFloat(c) * (cell.width + gap), y: size.height - CGFloat(row + 1) * (cell.height + gap) + gap, width: cell.width, height: cell.height)
                ctx.saveGState()
                ctx.setFillColor(.black)
                ctx.fill(r)
                ctx.clip(to: r)
                ctx.translateBy(x: r.midX - box.centre.x, y: r.midY - (box.size.height - box.centre.y))
                v.layer?.render(in: ctx)
                ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }

    static func measure(seconds: Double) -> Int32 {
        guard AppPaths.isScratch else { FileHandle.standardError.write(Data("set CLAUDE_ISLAND_SUPPORT to a scratch folder\n".utf8)); return 2 }
        let geo = NotchGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1710, height: 1107), notchWidth: 185, height: 33.5, hasNotch: true)
        let model = AppModel()
        model.worn = [.santa]
        model.layout = IslandLayout.make(geo: geo, mode: .collapsed, rows: 1, hasSessions: true, wings: WingLayout(left: 26, right: 34, chin: false))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: model.layout.window.size), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: IslandRootView(model: model))   // never ordered in
        w.contentView?.layoutSubtreeIfNeeded()
        func cpu() -> Double {
            var r = rusage(); getrusage(RUSAGE_SELF, &r)
            return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
        }
        func run(_ name: String, _ body: (Date) -> Void) {
            let c0 = cpu(), t0 = Date(), end = t0.addingTimeInterval(seconds)
            while Date() < end { body(end) }
            print(String(format: "%@: %.2f%% of one core", name, (cpu() - c0) / Date().timeIntervalSince(t0) * 100))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        run("still") { RunLoop.main.run(until: $0) }
        var i = 0, looks = 0
        func next() {
            let a = Act.moves[i % Act.moves.count]; i += 1
            model.play(a)
            looks = max(looks, ActFilm.make(.init(act: a, worn: [.santa], size: 22, scale: w.backingScaleFactor)).looks)
            RunLoop.main.run(until: Date().addingTimeInterval(a.duration + 0.35))
        }
        run("nonstop, first round (drawing the films)") { _ in next() }
        run("nonstop, films ready") { _ in next() }
        print("moves played: \(i), most bitmaps in one move: \(looks)")
        return 0
    }

    /// Needs a scratch CLAUDE_ISLAND_SUPPORT and CLAUDE_ISLAND_FORCE_QUIET=0. Events are fed as a
    /// replay, so nothing chimes.
    static func check() -> Int32 {
        guard AppPaths.isScratch, Quiet.neverQuiet else {
            FileHandle.standardError.write(Data("set CLAUDE_ISLAND_SUPPORT to a scratch folder and CLAUDE_ISLAND_FORCE_QUIET=0\n".utf8)); return 2
        }
        guard !AppModel.reduceMotion, !AppModel.screenLocked, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { print("skipped: Reduce Motion, or screen locked / asleep"); return 3 }
        var failures: Int32 = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }
        func send(_ m: AppModel, _ k: EventKind, _ id: String) {
            var e = HookEvent(kind: k, sessionId: id, cwd: "/tmp/\(id)", receivedAt: Date())
            e.prompt = "go"; if k == .permissionRequest { e.toolName = "Bash" }
            m.ingest([e], replay: true)
        }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        /// Moves started within `s` seconds.
        func moves(_ m: AppModel, within s: Double) -> Int {
            var n = 0, last: Date?
            let end = Date().addingTimeInterval(s)
            while Date() < end { wait(0.05); if let a = m.act, a.since != last { last = a.since; n += 1 } }
            return n
        }
        let m = AppModel()
        m.layout.showTop = true
        send(m, .userPromptSubmit, "a")
        expect(m.play(.dance) && m.act != nil, "a move plays while a chat works")
        send(m, .permissionRequest, "a")
        expect(m.sessions.first?.state == .needsYou && m.act == nil, "a chat needing you stops it at once")
        wait(0.05)
        expect(m.doTrick(.dance) == .dance, "Do a Trick plays while that chat waits")
        m.refresh()
        expect(m.act != nil, "... and is not cut off by it")
        wait(0.05)
        send(m, .userPromptSubmit, "b"); send(m, .permissionRequest, "b")
        expect(m.act == nil, "... but a new chat needing you stops the trick")
        m.doTrick(.dance); m.setMode(.bulge)
        expect(m.act == nil, "an alert stops it")
        m.setMode(.expanded); m.doTrick(.dance)
        expect(m.mode == .collapsed && m.act != nil, "a trick from the open list closes the list and plays")
        m.setMode(.expanded)
        expect(m.act == nil, "opening the list stops it")
        m.setMode(.collapsed); m.play(.dance); m.mute(.oneHour)
        expect(m.act == nil, "Mute stops it")
        m.mute(nil)
        m.play(.fistPump); m.setMode(.bulge)
        expect(m.act?.act == .fistPump, "a finished-chat celebration is not a move and carries on")

        // Side by side, on their own timers.
        func nonstop(_ edit: (inout MoveSettings) -> Void) -> AppModel {
            let x = AppModel(); x.layout.showTop = true
            var set = MoveSettings(); set.off = Set(Act.moves).subtracting([.jumpAround]); set.frequency = .nonstop
            edit(&set)
            x.wardrobe.moves = MoveSettings()
            send(x, .userPromptSubmit, "w")
            x.setMoves(set)
            return x
        }
        let busy = nonstop { _ in }, idleOnly = nonstop { $0.whileWorking = false }, allOff = nonstop { $0.off = Set(Act.moves) }
        var never = 0
        let watch = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { if idleOnly.act != nil || allOff.act != nil { never += 1 } } }
        RunLoop.main.add(watch, forMode: .common)
        let n = moves(busy, within: 15)
        expect((3...4).contains(n), "Nonstop keeps going with typing in between (\(n) moves in 15 s)")
        expect(never == 0, "nothing plays while chats work if that is off, or with every move off")
        busy.play(.jumpAround)
        var off = busy.moves; off.toggle(.jumpAround); busy.setMoves(off)
        expect(busy.act == nil, "switching a move off stops it mid-move")
        busy.play(.dance); busy.stopMove(); off.toggle(.jumpAround); busy.setMoves(off)
        expect(moves(busy, within: 7) >= 1, "Nonstop picks up again after an interruption")
        watch.invalidate()
        return failures == 0 ? 0 : 1
    }
}

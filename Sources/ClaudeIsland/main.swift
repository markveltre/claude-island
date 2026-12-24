import AppKit
import IslandCore

// Command-line modes (no window, no Dock icon, no menu bar item), for tests and docs:
//   ClaudeIsland --hooks status|install|uninstall <settings.json> <support dir> [<hook source>]
//   ClaudeIsland --render-onboarding <dir>      every tour page to PNG (offscreen ImageRenderer)
//   ClaudeIsland --render-answers <dir>         the answer panel's states to PNG (offscreen)
//   ClaudeIsland --render-rows <dir>           list rows in each state + bulges, to PNG (offscreen)
//   ClaudeIsland --render-moves <dir>          every move as a film strip + the Moves tab, to PNG (offscreen)
//   ClaudeIsland --check-moves                 when moves stop and start (scratch support dir, FORCE_QUIET=0)
//   ClaudeIsland --measure-moves [seconds]     processor use of Nonstop moves (needs a scratch CLAUDE_ISLAND_SUPPORT)
//   ClaudeIsland --print-nesting                live sessions and which fold under which (read-only)
//   ClaudeIsland --render-nesting <dir>         helper lines under a row, to PNG (offscreen)
//   ClaudeIsland --render-whatsnew <dir> [<WhatsNew.json>]   the what's-new card, to PNG (offscreen)
//   ClaudeIsland --answer-once <support dir> <option number> [seconds]
//       test stand-in for the island: waits for one question from hooks/island-answer in
//       <support dir>/requests and answers option <n> (1-based) of every question with the app's own code
let args = CommandLine.arguments
if args.count >= 2, let code = CLI.run(Array(args.dropFirst())) {
    exit(code)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // no Dock icon (LSUIElement=1 in the bundle too)
    app.run()
}

enum CLI {
    /// nil: not a CLI invocation (launch the app normally).
    static func run(_ a: [String]) -> Int32? {
        switch a.first {
        case "--hooks":
            guard a.count >= 4 else { return usage() }
            let inst = HookInstaller(settings: URL(fileURLWithPath: a[2]), support: URL(fileURLWithPath: a[3], isDirectory: true))
            do {
                switch a[1] {
                case "status":
                    print(inst.status())
                case "install":
                    guard a.count >= 5 else { return usage() }
                    let r = try inst.install(hookSource: URL(fileURLWithPath: a[4]))
                    if let b = r.backup { print("backup: \(b.path)") }
                    print(r.message)
                case "uninstall":
                    let r = try inst.uninstall()
                    if let b = r.backup { print("backup: \(b.path)") }
                    print(r.message)
                default: return usage()
                }
                return 0
            } catch {
                FileHandle.standardError.write(Data("ClaudeIsland: \(error)\n".utf8))
                return 1
            }
        case "--render-whatsnew":
            guard a.count >= 2 else { return usage() }
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return WhatsNewRenders.render(to: URL(fileURLWithPath: a[1], isDirectory: true),
                                              notes: a.count >= 3 ? URL(fileURLWithPath: a[2]) : nil)
            }
        case "--render-rows":
            guard a.count >= 2 else { return usage() }
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return RowRenders.render(to: URL(fileURLWithPath: a[1], isDirectory: true))
            }
        case "--render-moves":
            guard a.count >= 2 else { return usage() }
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return MoveRenders.render(to: URL(fileURLWithPath: a[1], isDirectory: true))
            }
        case "--check-moves":
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return MoveRenders.check()
            }
        case "--measure-moves":
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return MoveRenders.measure(seconds: a.count >= 2 ? Double(a[1]) ?? 20 : 20)
            }
        case "--print-nesting":
            return printNesting()
        case "--render-nesting":
            guard a.count >= 2 else { return usage() }
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return AnswerRenders.renderNesting(to: URL(fileURLWithPath: a[1], isDirectory: true))
            }
        case "--answer-once":
            guard a.count >= 3, let n = Int(a[2]), n >= 1 else { return usage() }
            return answerOnce(dir: URL(fileURLWithPath: a[1], isDirectory: true).appendingPathComponent("requests"),
                              option: n - 1, seconds: a.count >= 4 ? Double(a[3]) ?? 120 : 120)
        case "--render-answers":
            guard a.count >= 2 else { return usage() }
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return AnswerRenders.render(to: URL(fileURLWithPath: a[1], isDirectory: true))
            }
        case "--render-onboarding":
            guard a.count >= 2 else { return usage() }
            return MainActor.assumeIsolated {
                NSApplication.shared.setActivationPolicy(.prohibited)   // never shows anything
                return OnboardingWindow.render(to: URL(fileURLWithPath: a[1], isDirectory: true))
            }
        default:
            return nil   // e.g. -NSDocumentRevisionsDebugMode from Xcode: just launch
        }
    }

    /// Read-only: the live Claude Code sessions (~/.claude/sessions) and which would fold under which.
    static func printNesting() -> Int32 {
        let dir = AppPaths.claudeHome.appendingPathComponent("sessions")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }
        let entries = files.compactMap { FileManager.default.contents(atPath: dir.appendingPathComponent($0).path).flatMap(RegistryEntry.parse) }
            .filter { ProcessTools.isAlive($0.pid) }
        let nodes = entries.map { Nesting.Node(id: $0.sessionId, pid: $0.pid, cwd: $0.cwd) }
        var snap = ProcessTools.nestingSnapshot(withCwds: false, sessionPids: entries.map(\.pid))
        snap.apps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }.map(\.processIdentifier))
        let links = Nesting.links(nodes, snap)
        for e in entries.sorted(by: { $0.pid < $1.pid }) {
            let under = links[e.sessionId].map { " -> under \($0.prefix(8))" } ?? " (top level)"
            print("pid \(e.pid) session \(e.sessionId.prefix(8)) \(e.entrypoint ?? "?")\(under)")
        }
        return 0
    }

    /// See the header: what the island does on a click, without any UI.
    static func answerOnce(dir: URL, option: Int, seconds: Double) -> Int32 {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter(AnswerRequest.isRequestFile)
            for name in names.sorted() {
                let url = dir.appendingPathComponent(name)
                guard let text = try? String(contentsOf: url, encoding: .utf8),
                      let r = AnswerRequest.parse(text, id: String(name.dropLast(5)), createdAt: Date()) else { continue }
                var d = AnswerDraft()
                var outcome = AnswerDraft.Outcome.pending
                for q in r.questions {
                    outcome = d.pick(option, in: r)
                    if q.multiSelect { outcome = d.submit(in: r) }
                }
                guard case .complete(let picks) = outcome, let out = r.hookOutput(picks) else {
                    FileHandle.standardError.write(Data("ClaudeIsland: option \(option + 1) does not fit \(name)\n".utf8)); return 1
                }
                let tmp = dir.appendingPathComponent(".tmp.answer-cli")
                try? Data(out.utf8).write(to: tmp)
                guard rename(tmp.path, dir.appendingPathComponent("\(r.id).answer").path) == 0 else { return 1 }
                print("answered \(r.id): " + picks.map { "\($0.key) -> \($0.value.joined(separator: ", "))" }.sorted().joined(separator: "; "))
                return 0
            }
            usleep(100_000)
        }
        FileHandle.standardError.write(Data("ClaudeIsland: no question within \(Int(seconds)) s\n".utf8))
        return 1
    }

    static func usage() -> Int32 {
        FileHandle.standardError.write(Data("""
        usage: ClaudeIsland --hooks status|install|uninstall <settings.json> <support dir> [<hook source>]
               ClaudeIsland --render-onboarding <dir>
               ClaudeIsland --render-answers <dir>
               ClaudeIsland --render-rows <dir>
               ClaudeIsland --print-nesting
               ClaudeIsland --render-nesting <dir>
               ClaudeIsland --answer-once <support dir> <option number> [seconds]

        """.utf8))
        return 2
    }
}

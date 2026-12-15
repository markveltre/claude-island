import AppKit
import IslandCore

/// The app's side of connecting to Claude Code: real paths for HookInstaller, menu / tour actions.
@MainActor
enum Connect {
    /// ~/.claude/settings.json; tests and scratch instances point it elsewhere with $CLAUDE_SETTINGS.
    static var settingsURL: URL {
        if let o = ProcessInfo.processInfo.environment["CLAUDE_SETTINGS"], !o.isEmpty { return URL(fileURLWithPath: o) }
        return AppPaths.claudeHome.appendingPathComponent("settings.json")
    }

    static var installer: HookInstaller { HookInstaller(settings: settingsURL, support: AppPaths.support) }
    static var bundledHook: URL? { Bundle.main.url(forResource: "island-hook", withExtension: nil) }

    static func status() -> HookInstaller.Status { installer.status() }

    /// Runs the bundled installer. Returns a user-facing error, or nil on success.
    static func connect() -> String? {
        guard let src = bundledHook else { return "The hook script is missing from the app. Download Claude Island again." }
        do {
            let r = try installer.install(hookSource: src)
            IslandLog.write("connect: \(r.message); backup \(r.backup?.lastPathComponent ?? "-")")
            return nil
        } catch {
            IslandLog.write("connect: refused - \(error)")
            return "\(error)"
        }
    }

    static func disconnect() -> String? {
        do {
            let r = try installer.uninstall()
            IslandLog.write("disconnect: \(r.message); backup \(r.backup?.lastPathComponent ?? "-")")
            return nil
        } catch {
            IslandLog.write("disconnect: refused - \(error)")
            return "\(error)"
        }
    }

    /// After an update, keep the installed hook script in step with the bundled one.
    static func refreshHookIfNeeded() {
        guard let src = bundledHook, status() == .connected else { return }
        if installer.refreshHookIfStale(hookSource: src) { IslandLog.write("connect: refreshed the installed hook script from the app bundle") }
    }

    /// Menu "Disconnect": confirm first (plain words), then remove.
    static func confirmDisconnect() {
        let a = NSAlert()
        a.messageText = "Disconnect from Claude Code?"
        a.informativeText = "Claude Island removes its hooks (10 status hooks and the one that lets you answer questions from the island) from ~/.claude/settings.json (it backs the file up first). Your other settings and hooks stay as they are. The island keeps working from Claude's logs, with fewer details."
        a.addButton(withTitle: "Disconnect")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if let err = disconnect() { showError("Couldn't disconnect", err) }
    }

    static func showError(_ title: String, _ detail: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

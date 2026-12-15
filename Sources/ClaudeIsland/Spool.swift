import Foundation
import Darwin
import IslandCore

enum AppPaths {
    /// Where the app keeps preferences (mute). A scratch instance ($CLAUDE_ISLAND_SUPPORT set) uses its
    /// own suite so tests never mute the real app.
    static let isScratch = !(ProcessInfo.processInfo.environment["CLAUDE_ISLAND_SUPPORT"] ?? "").isEmpty
    nonisolated(unsafe) static let defaults: UserDefaults = {
        return isScratch ? UserDefaults(suiteName: "com.markveltre.ClaudeIsland.scratch") ?? .standard : .standard
    }()
    /// ~/Library/Application Support/ClaudeIsland, or $CLAUDE_ISLAND_SUPPORT (tests / demos use a
    /// scratch dir so they never touch real history).
    static let support: URL = {
        let url: URL
        if let o = ProcessInfo.processInfo.environment["CLAUDE_ISLAND_SUPPORT"], !o.isEmpty {
            url = URL(fileURLWithPath: o, isDirectory: true)
        } else {
            url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ClaudeIsland", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static var spool: URL { support.appendingPathComponent("spool", isDirectory: true) }
    static var pidFile: URL { support.appendingPathComponent("app.pid") }
    /// ~/.claude, or $CLAUDE_ISLAND_CLAUDE_HOME (tests: an empty dir hides real sessions from a test instance).
    static let claudeHome: URL = {
        if let o = ProcessInfo.processInfo.environment["CLAUDE_ISLAND_CLAUDE_HOME"], !o.isEmpty {
            return URL(fileURLWithPath: o, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }()
    /// Focus / Do Not Disturb store (read best-effort, watched for changes).
    static var dndDB: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)
    }
}

enum ClaudeDesktop {
    /// Verified on this Mac: /Applications/Claude.app CFBundleIdentifier. The CLI and terminals don't match.
    static let bundleID = "com.anthropic.claudefordesktop"
}

/// Receives hook events: `hooks/island-hook` drops one file per event into the spool directory;
/// a DispatchSource on the directory wakes us (kernel event, no polling), we read the files in write
/// order, delete them, and hand the events to the main queue.
final class SpoolReader {
    private let queue = DispatchQueue(label: "island.spool")
    private var source: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private let onEvents: ([HookEvent]) -> Void
    /// Files older than this at startup are from a previous run: discarded unread.
    static let staleAtLaunch: TimeInterval = 5 * 60

    init(onEvents: @escaping ([HookEvent]) -> Void) { self.onEvents = onEvents }

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.spool, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        // The hook only writes while this pid is alive.
        try? "\(getpid())\n".write(to: AppPaths.pidFile, atomically: true, encoding: .utf8)

        dirFD = open(AppPaths.spool.path, O_EVTONLY)
        guard dirFD >= 0 else { NSLog("ClaudeIsland: cannot watch spool"); return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: dirFD, eventMask: .write, queue: queue)
        src.setEventHandler { [weak self] in self?.drain(discardOlderThan: nil) }
        src.setCancelHandler { [fd = dirFD] in close(fd) }
        src.resume()
        source = src
        queue.async { self.drain(discardOlderThan: Self.staleAtLaunch) }
    }

    func stop() {
        // Remove the pid file first so hooks stop spooling immediately.
        if let s = try? String(contentsOf: AppPaths.pidFile, encoding: .utf8),
           s.trimmingCharacters(in: .whitespacesAndNewlines) == String(getpid()) {
            try? FileManager.default.removeItem(at: AppPaths.pidFile)
        }
        source?.cancel()
    }

    private func drain(discardOlderThan maxAge: TimeInterval?) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: AppPaths.spool, includingPropertiesForKeys: keys) else { return }
        let now = Date()
        var files: [(url: URL, mtime: Date)] = []
        for u in urls {
            let name = u.lastPathComponent
            let m = (try? u.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? Date.distantPast
            if name.hasPrefix("ev-") && u.pathExtension == "json" {
                files.append((u, m))
            } else if name.hasPrefix(".tmp."), now.timeIntervalSince(m) > 60 {
                try? fm.removeItem(at: u)   // leftover temp file from a killed hook
            }
        }
        // Write order (APFS mtimes are sub-millisecond), name as tie-breaker.
        files.sort { a, b in a.mtime != b.mtime ? a.mtime < b.mtime : a.url.lastPathComponent < b.url.lastPathComponent }
        var events: [HookEvent] = []
        for (url, mtime) in files {
            defer { try? fm.removeItem(at: url) }
            if let maxAge, now.timeIntervalSince(mtime) > maxAge { continue }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            if var e = HookEvent.parseSpooled(data, fileName: url.lastPathComponent, receivedAt: mtime) {
                // A turn can end with helpers still running in the background; check before it counts as done.
                if e.kind == .stop, let path = e.transcriptPath, let tail = BackgroundTasks.tail(path: path) {
                    e.backgroundTasks = BackgroundTasks.pending(transcript: tail, now: now)
                }
                events.append(e)
            }
        }
        if !events.isEmpty {
            let cb = onEvents
            DispatchQueue.main.async { cb(events) }
        }
    }
}

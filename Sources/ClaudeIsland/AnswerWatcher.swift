import Foundation
import Darwin
import IslandCore

extension AppPaths {
    /// Where `hooks/island-answer` leaves questions it is waiting on (see IslandCore/Answers.swift).
    static var requests: URL { support.appendingPathComponent("requests", isDirectory: true) }
}

/// Watches `<support>/requests` for questions the answer hook is holding open (DispatchSource on the
/// folder, no polling), parses them off the main thread and hands the current set to main.
/// Writes answers and withdrawals; every write is a temp file + rename, so the hook never reads half a file.
final class AnswerWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "island.answers")
    private var source: DispatchSourceFileSystemObject?
    private let onChange: ([AnswerRequest]) -> Void
    /// Parsed requests by file name + mtime, so a folder change re-reads only new files.
    private var cache: [String: (mtime: Date, request: AnswerRequest)] = [:]
    static let maxBytes = 1 << 20

    init(onChange: @escaping ([AnswerRequest]) -> Void) { self.onChange = onChange }

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.requests, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let fd = open(AppPaths.requests.path, O_EVTONLY)
        guard fd >= 0 else { NSLog("ClaudeIsland: cannot watch requests"); return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
        src.setEventHandler { [weak self] in self?.scan() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
        queue.async { self.scan() }
    }

    func stop() { source?.cancel() }

    /// Re-reads the folder (also called by housekeeping: a hook killed with SIGKILL leaves its file).
    func rescan() { queue.async { self.scan() } }

    private func scan() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fm.contentsOfDirectory(at: AppPaths.requests, includingPropertiesForKeys: keys) else { return }
        let now = Date()
        var live: [AnswerRequest] = []
        var names = Set<String>()
        for u in urls {
            let name = u.lastPathComponent
            let rv = try? u.resourceValues(forKeys: Set(keys))
            let mtime = rv?.contentModificationDate ?? .distantPast
            if name.hasPrefix(".tmp."), now.timeIntervalSince(mtime) > 60 { try? fm.removeItem(at: u); continue }
            if name.hasSuffix(".answer") {
                // An answer whose request is gone (the hook ended before reading it): nobody will read it.
                let q = u.deletingPathExtension().appendingPathExtension("json")
                if !fm.fileExists(atPath: q.path), now.timeIntervalSince(mtime) > 5 { try? fm.removeItem(at: u) }
                continue
            }
            guard AnswerRequest.isRequestFile(name) else { continue }
            let id = String(name.dropLast(5))
            names.insert(name)
            if let c = cache[name], c.mtime == mtime {
                if Self.hookAlive(c.request.hookPid) { live.append(c.request) } else { Self.remove(id) }
                continue
            }
            guard (rv?.fileSize ?? 0) <= Self.maxBytes, let data = try? Data(contentsOf: u),
                  let r = AnswerRequest.parse(String(decoding: data, as: UTF8.self), id: id, createdAt: mtime),
                  Self.hookAlive(r.hookPid) else {
                // Not a question the island can answer (or its hook is gone): withdraw it, so the hook
                // stops waiting at once. Claude Code's own question card is showing all along.
                Self.remove(id)
                continue
            }
            cache[name] = (mtime, r)
            live.append(r)
        }
        cache = cache.filter { names.contains($0.key) }
        live.sort { $0.createdAt < $1.createdAt }
        let cb = onChange
        DispatchQueue.main.async { cb(live) }
    }

    static func hookAlive(_ pid: Int32?) -> Bool {
        guard let pid else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: writes (main thread; tiny files)

    /// The owner's answer: the exact hook output, written atomically next to the request.
    @discardableResult
    static func writeAnswer(_ id: String, _ output: String) -> Bool {
        let dir = AppPaths.requests
        let tmp = dir.appendingPathComponent(".tmp.answer-\(id)")
        guard (try? Data(output.utf8).write(to: tmp)) != nil else { return false }
        guard rename(tmp.path, dir.appendingPathComponent("\(id).answer").path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return true
    }

    /// Withdraws a request: the hook sees its file gone and exits without answering.
    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: AppPaths.requests.appendingPathComponent("\(id).json"))
    }
}

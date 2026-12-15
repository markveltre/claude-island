import Foundation

/// Connects Claude Island to Claude Code: merges / unmerges our hook entries in settings.json.
/// A Swift port of `scripts/hooks_config.py` (same marker, events, manifest and backup names, same
/// output bytes), so the app needs no python3 on a downloader's Mac and either tool can undo the other.
///
/// Rules (never break these - the file is the user's whole Claude Code configuration):
///   * refuse (change nothing) unless the file exists and is a JSON object with a usable "hooks" table
///   * back the file up before every change: <settings>.claude-island-backup-<time>-<pid>
///   * only ever add / remove entries whose command contains `marker`; other hooks are untouched
///   * keep key order, indent and trailing newline; uninstall restores the original bytes when nothing
///     else changed meanwhile
public struct HookInstaller: Sendable {
    public static let marker = "/bin/island-hook\""
    public static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                                "Notification", "PermissionRequest", "Stop", "SubagentStop", "SessionEnd"]
    public static let toolEvents: Set<String> = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"]
    public static let timeoutSeconds = 2
    /// The answer hook (hooks/island-answer): one PermissionRequest entry for AskUserQuestion only. It
    /// waits for the owner to click an answer on the island, so its timeout is long; it gives up by itself
    /// at ~590 s and whenever the question is answered in the chat (see DECISIONS.md).
    public static let answerMarker = "/bin/island-answer\""
    public static let answerEvent = "PermissionRequest"
    public static let answerMatcher = "AskUserQuestion"
    public static let answerTimeoutSeconds = 600

    public let settings: URL
    public let support: URL
    public var hookFile: URL { support.appendingPathComponent("bin/island-hook") }
    public var answerFile: URL { support.appendingPathComponent("bin/island-answer") }
    public var manifest: URL { support.appendingPathComponent("install-manifest.json") }
    /// The command string written into settings.json (quoted: the path contains "Application Support").
    public var command: String { "\"\(hookFile.path)\"" }
    public var answerCommand: String { "\"\(answerFile.path)\"" }
    /// The answer hook ships next to the status hook (repo `hooks/`, app bundle Resources).
    public static func answerSource(for hookSource: URL) -> URL {
        hookSource.deletingLastPathComponent().appendingPathComponent("island-answer")
    }

    public init(settings: URL, support: URL) {
        self.settings = settings
        self.support = support
    }

    public struct Refused: Error, CustomStringConvertible, Sendable {
        public let description: String
    }

    // MARK: status

    public enum Status: Equatable, Sendable {
        /// All events wired, the answer hook wired, and both hook files in place.
        case connected
        /// Some of ours are present (older install, or the hook file is missing): Connect repairs it.
        case partial(wired: Int)
        case notConnected
        /// No settings.json yet (Claude Code never started) or it can't be read; the reason is user-facing.
        case unavailable(String)

        public var isConnected: Bool { self == .connected }
        /// Anything of ours is installed (connected or partial).
        public var hasInstall: Bool {
            switch self { case .connected, .partial: true; default: false }
        }
    }

    public static func wiredEvents(in settings: OJSON) -> Set<String> {
        guard let hooks = settings["hooks"]?.members else { return [] }
        var found = Set<String>()
        for m in hooks where (m.value.items ?? []).contains(where: { groupHas($0, marker) }) { found.insert(m.key) }
        return found
    }

    /// The answer hook's entry is present (PermissionRequest).
    public static func answerWired(in settings: OJSON) -> Bool {
        (settings["hooks"]?[answerEvent]?.items ?? []).contains { groupHas($0, answerMarker) }
    }

    /// Status from the settings text alone (`hookFilePresent` is checked separately on disk).
    public static func status(settingsText: String?, hookFilePresent: Bool) -> Status {
        guard let text = settingsText else {
            return .unavailable("Claude Code hasn't created its settings file yet. Start Claude Code once, then connect.")
        }
        guard let json = try? OJSON.parse(text), json.members != nil else {
            return .unavailable("Claude Code's settings file isn't valid JSON, so Claude Island won't touch it.")
        }
        let wired = wiredEvents(in: json).intersection(events).count
        let answer = answerWired(in: json)
        if wired == 0 && !answer { return .notConnected }
        if wired == events.count && answer && hookFilePresent { return .connected }
        return .partial(wired: wired)
    }

    public func status() -> Status {
        let fm = FileManager.default
        let text = fm.fileExists(atPath: settings.path) ? (try? String(contentsOf: settings, encoding: .utf8)) ?? "\u{0}" : nil
        return Self.status(settingsText: text, hookFilePresent: fm.isExecutableFile(atPath: hookFile.path)
                           && fm.isExecutableFile(atPath: answerFile.path))
    }

    // MARK: check

    /// Usable settings file, or Refused with a human-readable reason. Returns the original text.
    @discardableResult
    public func check() throws -> String {
        let p = settings.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue else {
            throw Refused(description: "\(p) does not exist. Start Claude Code once (it creates the file), then run this again. Nothing changed.")
        }
        guard let text = try? String(contentsOf: settings, encoding: .utf8) else {
            throw Refused(description: "\(p) can't be read as text; not touching it. Nothing changed.")
        }
        let d: OJSON
        do { d = try OJSON.parse(text) } catch {
            throw Refused(description: "\(p) is not valid JSON (\(error)); not touching it. Nothing changed.")
        }
        guard d.members != nil else {
            throw Refused(description: "\(p) is not a JSON object with a usable \"hooks\" table; not touching it. Nothing changed.")
        }
        if d.has("hooks") {
            guard let hooks = d["hooks"]?.members, hooks.allSatisfy({ $0.value.items != nil }) else {
                throw Refused(description: "\(p) is not a JSON object with a usable \"hooks\" table; not touching it. Nothing changed.")
            }
        }
        return text
    }

    // MARK: install

    public struct Result: Sendable {
        public var backup: URL?
        public var events: [String]
        public var message: String
    }

    /// Copies the hook scripts into place, backs settings.json up, adds our missing entries, verifies.
    /// Idempotent: a second run adds nothing, and with nothing to add it writes neither the settings
    /// file nor a backup (like the script).
    /// The answer hook is read from `island-answer` next to `hookSource`.
    @discardableResult
    public func install(hookSource: URL) throws -> Result {
        let original = try check()   // refuse before touching anything (no hook copied, no backup)
        let fm = FileManager.default
        let hookData = try Data(contentsOf: hookSource)
        guard let answerData = try? Data(contentsOf: Self.answerSource(for: hookSource)) else {
            throw Refused(description: "island-answer is missing next to \(hookSource.path). Nothing changed.")
        }
        try fm.createDirectory(at: hookFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        for (data, file) in [(hookData, hookFile), (answerData, answerFile)] {
            try data.write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        var s = try OJSON.parse(original)
        let hadManifest = (try? loadManifest()) != nil
        var man: OJSON = (try? loadManifest()) ?? .object([.init("created_hooks_key", .bool(false)), .init("created_events", .array([]))])
        if !man.has("original_text") { man.set("original_text", .string(original)) }
        if !s.has("hooks") {
            s.set("hooks", .object([]))
            man.set("created_hooks_key", .bool(true))
        }
        var hooks = s["hooks"] ?? .object([])
        var createdEvents = man["created_events"]?.items ?? []
        var added: [String] = []
        for ev in Self.events {
            var groups = hooks[ev]?.items
            if groups == nil {
                groups = []
                if !createdEvents.contains(where: { $0.stringValue == ev }) { createdEvents.append(.string(ev)) }
            }
            if groups!.contains(where: { Self.groupHas($0, Self.marker) }) {
                hooks.set(ev, .array(groups!))
                continue
            }
            var group: [OJSON.Member] = []
            if Self.toolEvents.contains(ev) { group.append(.init("matcher", .string("*"))) }
            group.append(.init("hooks", .array([.object([
                .init("type", .string("command")), .init("command", .string(command)),
                .init("timeout", .number(String(Self.timeoutSeconds))),
            ])])))
            groups!.append(.object(group))
            hooks.set(ev, .array(groups!))
            added.append(ev)
        }
        // The answer hook: its own PermissionRequest group (that list exists by now: the loop above).
        var permission = hooks[Self.answerEvent]?.items ?? []
        if !permission.contains(where: { Self.groupHas($0, Self.answerMarker) }) {
            permission.append(.object([
                .init("matcher", .string(Self.answerMatcher)),
                .init("hooks", .array([.object([
                    .init("type", .string("command")), .init("command", .string(answerCommand)),
                    .init("timeout", .number(String(Self.answerTimeoutSeconds))),
                ])])),
            ]))
            hooks.set(Self.answerEvent, .array(permission))
            added.append("answers (\(Self.answerEvent) \(Self.answerMatcher))")
        }
        man.set("created_events", .array(createdEvents))
        if added.isEmpty {   // already installed: leave settings.json (and its backups) alone
            if !hadManifest { try save(man, to: manifest, styleFrom: "") }
            return Result(backup: nil, events: [], message: "added hooks for: nothing (already installed)")
        }
        s.set("hooks", hooks)
        let dest = try backup()
        try save(s, to: settings, styleFrom: original)
        try verify(dest)
        try save(man, to: manifest, styleFrom: "")
        let msg = "added hooks for: " + (added.isEmpty ? "nothing (already installed)" : added.joined(separator: ", "))
        return Result(backup: dest, events: added, message: msg)
    }

    // MARK: uninstall

    /// Removes exactly our entries (and containers install created), restores the original bytes
    /// when nothing else changed, deletes the hook copy. Backs up first.
    @discardableResult
    public func uninstall() throws -> Result {
        let fm = FileManager.default
        func removeHookCopy() {   // like uninstall-hooks.sh: only once the settings side succeeded
            try? fm.removeItem(at: hookFile)
            try? fm.removeItem(at: answerFile)
            let bin = hookFile.deletingLastPathComponent()
            if (try? fm.contentsOfDirectory(atPath: bin.path))?.isEmpty == true { try? fm.removeItem(at: bin) }
        }
        guard fm.fileExists(atPath: settings.path) else {
            removeHookCopy()
            return Result(backup: nil, events: [], message: "no settings file: nothing to remove")
        }
        let text = try check()
        let dest = try backup()
        var s = try OJSON.parse(text)
        let man = try? loadManifest()
        let createdEvents = Set((man?["created_events"]?.items ?? []).compactMap(\.stringValue))
        var removed: [String] = []
        if var hooks = s["hooks"], let members = hooks.members {
            for m in members {
                guard let groups = m.value.items else { continue }
                var newGroups: [OJSON] = []
                for g in groups {
                    let hs = g["hooks"]?.items ?? []
                    let kept = hs.filter { !Self.isOurs($0) }
                    var g = g
                    if kept.count != hs.count {
                        removed.append(m.key)
                        if kept.isEmpty { continue }   // the group was only ours
                        g.set("hooks", .array(kept))
                    }
                    newGroups.append(g)
                }
                hooks.set(m.key, .array(newGroups))
                let created = man == nil || createdEvents.contains(m.key)
                if newGroups.isEmpty && created && removed.contains(m.key) { hooks.remove(m.key) }
            }
            s.set("hooks", hooks)
            if hooks.members?.isEmpty == true && (man == nil || man?["created_hooks_key"]?.boolValue == true) {
                s.remove("hooks")
            }
        }
        let original = man?["original_text"]?.stringValue
        let same = original.map { o in
            !o.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ((try? OJSON.parse(o))?.same(as: s) ?? false)
        } ?? false
        if same, let original {
            try Self.writeText(original, to: settings)   // byte-identical restore
        } else {
            try save(s, to: settings, styleFrom: text)    // someone edited it meanwhile: keep their changes
        }
        try verify(dest)
        try? fm.removeItem(at: manifest)
        removeHookCopy()
        let names = Array(Set(removed)).sorted()
        let msg = "removed hooks for: " + (names.isEmpty ? "nothing (not installed)" : names.joined(separator: ", "))
        return Result(backup: dest, events: names, message: msg)
    }

    /// After an app update the bundled hooks may be newer than the installed copies: replace them (only
    /// when connected, only when the bytes differ). Settings are not touched. True if it copied any.
    @discardableResult
    public func refreshHookIfStale(hookSource: URL) -> Bool {
        let fm = FileManager.default
        var copied = false
        for (src, file) in [(hookSource, hookFile), (Self.answerSource(for: hookSource), answerFile)] {
            guard fm.fileExists(atPath: file.path),
                  let want = try? Data(contentsOf: src),
                  let have = try? Data(contentsOf: file), want != have,
                  (try? want.write(to: file, options: .atomic)) != nil else { continue }
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            copied = true
        }
        return copied
    }

    // MARK: helpers

    /// Either of our hooks (status or answer): what uninstall removes.
    static func isOurs(_ hook: OJSON) -> Bool {
        guard let c = hook["command"]?.stringValue else { return false }
        return c.contains(marker) || c.contains(answerMarker)
    }

    static func groupHas(_ group: OJSON, _ marker: String) -> Bool {
        (group["hooks"]?.items ?? []).contains { $0["command"]?.stringValue?.contains(marker) ?? false }
    }

    private func loadManifest() throws -> OJSON? {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
        let t = try String(contentsOf: manifest, encoding: .utf8)
        return t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .object([]) : try OJSON.parse(t)
    }

    private func backup() throws -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(settings.path).claude-island-backup-\(f.string(from: Date()))-\(getpid())"
        var dest = URL(fileURLWithPath: base)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {   // never overwrite an earlier backup
            dest = URL(fileURLWithPath: "\(base)-\(n)"); n += 1
        }
        try FileManager.default.copyItem(at: settings, to: dest)
        return dest
    }

    private func verify(_ dest: URL) throws {
        let t = (try? String(contentsOf: settings, encoding: .utf8)) ?? ""
        guard (try? OJSON.parse(t)) != nil else {
            throw Refused(description: "result is not valid JSON - restore with: cp \"\(dest.path)\" \"\(settings.path)\"")
        }
    }

    /// Indent (first indented line after the first) and trailing newline of `text`, like hooks_config.py.
    public static func style(of text: String) -> (indent: Int, newline: Bool) {
        var indent = 2
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            .flatMap({ $0.split(separator: "\r", omittingEmptySubsequences: false) }) {
            let stripped = line.drop(while: { $0 == " " })
            if !stripped.isEmpty && stripped.count < line.count { indent = line.count - stripped.count; break }
        }
        return (indent, text.isEmpty ? true : text.hasSuffix("\n"))
    }

    private func save(_ value: OJSON, to url: URL, styleFrom text: String) throws {
        let st = Self.style(of: text)
        try Self.writeText(value.dumps(indent: st.indent) + (st.newline ? "\n" : ""), to: url)
    }

    /// Atomic write in the same directory, keeping the old file's permissions.
    static func writeText(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".settings-\(UUID().uuidString).tmp")
        try Data(text.utf8).write(to: tmp)
        if let mode = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] {
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp.path)
        }
        guard rename(tmp.path, url.path) == 0 else {
            try? fm.removeItem(at: tmp)
            throw Refused(description: "could not write \(url.path) (errno \(errno))")
        }
    }
}

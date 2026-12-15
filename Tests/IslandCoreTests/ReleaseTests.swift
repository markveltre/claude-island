import XCTest
@testable import IslandCore

/// Public-release pieces: ordered JSON, the in-app hook installer, update policy, onboarding.
final class OrderedJSONTests: XCTestCase {
    func testKeepsKeyOrderAndPythonFormatting() throws {
        let text = #"{"zeta": 1, "alpha": {"b": [1, 2.50, true, null], "a": "café \"q\" \n"}, "empty": {}, "list": []}"#
        let v = try OJSON.parse(text)
        XCTAssertEqual(v.dumps(indent: 2), """
        {
          "zeta": 1,
          "alpha": {
            "b": [
              1,
              2.5,
              true,
              null
            ],
            "a": "café \\"q\\" \\n"
          },
          "empty": {},
          "list": []
        }
        """)
    }

    func testDuplicateKeysLikePython() throws {
        // Python's dict keeps the first position and the last value.
        XCTAssertEqual(try OJSON.parse(#"{"a": 1, "b": 2, "a": 3}"#).dumps(indent: 1), "{\n \"a\": 3,\n \"b\": 2\n}")
    }

    func testSemanticEquality() throws {
        XCTAssertTrue(try OJSON.parse(#"{"a": 1, "b": [1.0]}"#).same(as: OJSON.parse(#"{"b": [1], "a": 1}"#)))
        XCTAssertFalse(try OJSON.parse(#"{"a": 1}"#).same(as: OJSON.parse(#"{"a": "1"}"#)))
    }

    func testRejectsInvalid() {
        for bad in ["", "{", #"{"a": }"#, "[1,]", #"{"a": 1} x"#, "\"\u{01}\"", "01"] {
            XCTAssertThrowsError(try OJSON.parse(bad), bad)
        }
    }

    func testControlCharactersEscapedLikePython() throws {
        XCTAssertEqual(OJSON.quote("a\u{01}\u{7f}é/"), "\"a\\u0001\u{7f}é/\"")
        XCTAssertEqual(OJSON.pythonNumber("1e5"), "100000.0")
        XCTAssertEqual(OJSON.pythonNumber("-0"), "0")
        XCTAssertEqual(OJSON.pythonNumber("12345678901234567890"), "12345678901234567890")
    }
}

final class HookInstallerTests: XCTestCase {
    var dir: URL!
    var settings: URL { dir.appendingPathComponent("settings.json") }
    var support: URL { dir.appendingPathComponent("Application Support/ClaudeIsland") }
    var hookSource: URL { dir.appendingPathComponent("src/island-hook") }
    var answerSource: URL { dir.appendingPathComponent("src/island-answer") }
    var inst: HookInstaller { HookInstaller(settings: settings, support: support) }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("island-inst-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: hookSource)
        try Data("#!/bin/sh\n# answer\nexit 0\n".utf8).write(to: answerSource)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ s: String) throws { try Data(s.utf8).write(to: settings) }
    private func read() throws -> String { try String(contentsOf: settings, encoding: .utf8) }
    private func backups() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains("claude-island-backup") }.count
    }

    // MARK: connected-state detection (onboarding / menu)

    func testStatusDetectsAnExistingScriptInstall() throws {
        // What scripts/install-hooks.sh wrote on the owner's Mac: the same quoted command for all 10 events.
        let cmd = #"\"/Users/someone/Library/Application Support/ClaudeIsland/bin/island-hook\""#
        var hooks: [String] = []
        for ev in HookInstaller.events {
            let matcher = HookInstaller.toolEvents.contains(ev) ? #""matcher": "*", "# : ""
            hooks.append(#""\#(ev)": [{\#(matcher)"hooks": [{"type": "command", "command": "\#(cmd)", "timeout": 2}]}]"#)
        }
        let older = "{\"model\": \"x\", \"hooks\": {\(hooks.joined(separator: ", "))}}"
        // v1.0.2 and earlier: the 10 status hooks only. Needs repair to add the answer hook; still
        // counts as installed (so no first-run tour).
        XCTAssertEqual(HookInstaller.status(settingsText: older, hookFilePresent: true), .partial(wired: 10))
        XCTAssertTrue(HookInstaller.status(settingsText: older, hookFilePresent: true).hasInstall)
        let answer = #"{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "\"/Users/someone/Library/Application Support/ClaudeIsland/bin/island-answer\"", "timeout": 600}]}"#
        let text = older.replacingOccurrences(of: #""PermissionRequest": [{"#, with: #""PermissionRequest": [\#(answer), {"#)
        XCTAssertNotEqual(text, older)
        XCTAssertTrue(HookInstaller.answerWired(in: try OJSON.parse(text)))
        XCTAssertEqual(HookInstaller.status(settingsText: text, hookFilePresent: true), .connected)
        // Hook script deleted: needs repair.
        XCTAssertEqual(HookInstaller.status(settingsText: text, hookFilePresent: false), .partial(wired: 10))
    }

    func testStatusOtherStates() {
        XCTAssertEqual(HookInstaller.status(settingsText: #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#, hookFilePresent: false), .notConnected)
        XCTAssertEqual(HookInstaller.status(settingsText: "{}", hookFilePresent: false), .notConnected)
        let older = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\"/x/bin/island-hook\""}]}]}}"#
        XCTAssertEqual(HookInstaller.status(settingsText: older, hookFilePresent: true), .partial(wired: 1))
        if case .unavailable = HookInstaller.status(settingsText: nil, hookFilePresent: false) {} else { XCTFail("missing file") }
        if case .unavailable = HookInstaller.status(settingsText: "{oops", hookFilePresent: false) {} else { XCTFail("invalid") }
        XCTAssertFalse(HookInstaller.Status.notConnected.hasInstall)
    }

    // MARK: install / uninstall

    func testInstallIsIdempotentAndUninstallIsExact() throws {
        let original = """
        {"model": "x", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}],
         "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "lint.sh"}]}]}}

        """
        try write(original)
        XCTAssertEqual(inst.status(), .notConnected)
        let r = try inst.install(hookSource: hookSource)
        XCTAssertEqual(r.events.count, 11, "10 status events + the answer hook")
        XCTAssertEqual(inst.status(), .connected)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: inst.hookFile.path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: inst.answerFile.path))
        XCTAssertEqual(try Data(contentsOf: inst.answerFile), try Data(contentsOf: answerSource))
        let once = try read()
        XCTAssertTrue(once.contains("say done") && once.contains("lint.sh"))
        XCTAssertTrue(once.contains(inst.command.replacingOccurrences(of: "\"", with: "\\\"")))
        // Key order kept: model first, existing events before added ones.
        XCTAssertLessThan(once.range(of: "\"model\"")!.lowerBound, once.range(of: "\"hooks\"")!.lowerBound)
        XCTAssertLessThan(once.range(of: "\"Stop\"")!.lowerBound, once.range(of: "\"SessionStart\"")!.lowerBound)

        XCTAssertEqual(backups(), 1, "the change is backed up first")
        let mtime = try FileManager.default.attributesOfItem(atPath: settings.path)[.modificationDate] as? Date
        let again = try inst.install(hookSource: hookSource)
        XCTAssertEqual(again.events, [])
        XCTAssertNil(again.backup)
        XCTAssertEqual(try read(), once, "second install changes nothing")
        XCTAssertEqual(backups(), 1, "nothing to change: no new backup")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: settings.path)[.modificationDate] as? Date, mtime, "file not rewritten")

        try inst.uninstall()
        XCTAssertEqual(try read(), original, "byte-identical restore")
        XCTAssertFalse(FileManager.default.fileExists(atPath: inst.hookFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inst.answerFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inst.manifest.path))
        XCTAssertEqual(inst.status(), .notConnected)
    }

    func testFormattingPreserved() throws {
        let original = "{\n    \"model\": \"café\",\n    \"hooks\": {\n        \"Stop\": []\n    }\n}"
        try write(original)
        try inst.install(hookSource: hookSource)
        let t = try read()
        XCTAssertFalse(t.hasSuffix("\n"), "no trailing newline added")
        XCTAssertTrue(t.split(separator: "\n")[1].hasPrefix("    \""), "4-space indent kept")
        try inst.uninstall()
        XCTAssertEqual(try read(), original)
    }

    func testEditsMadeWhileInstalledSurvive() throws {
        try write("{\"a\": 1}\n")
        try inst.install(hookSource: hookSource)
        var v = try OJSON.parse(try read())
        v.set("user_added", .bool(true))
        try write(v.dumps(indent: 2) + "\n")
        try inst.uninstall()
        XCTAssertTrue(try OJSON.parse(try read()).same(as: OJSON.parse(#"{"a": 1, "user_added": true}"#)))
    }

    func testRefusesWithoutTouchingAnything() throws {
        for (name, content) in [("missing", nil), ("invalid", #"{"hooks": "#), ("empty", ""), ("array", "[1,2]"),
                                ("hooksdict", #"{"hooks": {"Stop": {"type": "command"}}}"#)] as [(String, String?)] {
            try? FileManager.default.removeItem(at: settings)
            if let content { try write(content) }
            XCTAssertThrowsError(try inst.install(hookSource: hookSource), name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: inst.hookFile.path), "\(name): hook not copied")
            XCTAssertFalse(FileManager.default.fileExists(atPath: inst.answerFile.path), "\(name): answer hook not copied")
            XCTAssertEqual(backups(), 0, "\(name): no backup")
            if let content { XCTAssertEqual(try read(), content, "\(name): unchanged") }
            else { XCTAssertFalse(FileManager.default.fileExists(atPath: settings.path), "\(name): not created") }
        }
    }

    func testUpgradeAddsOnlyMissingEvents() throws {
        try write(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\"/old/bin/island-hook\"", "timeout": 2}]}]}}"#)
        let r = try inst.install(hookSource: hookSource)
        XCTAssertEqual(r.events.count, 10, "9 missing events + the answer hook")
        XCTAssertFalse(r.events.contains("Stop"))
    }

    func testAnswerHookEntry() throws {
        try write(#"{"hooks": {"PermissionRequest": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "mine.sh"}]}]}}"#)
        try inst.install(hookSource: hookSource)
        let groups = try OJSON.parse(try read())["hooks"]?["PermissionRequest"]?.items ?? []
        // Theirs first, then the status hook ("*"), then the answer hook (AskUserQuestion only, 600 s).
        XCTAssertEqual(groups.map { $0["matcher"]?.stringValue }, ["Bash", "*", "AskUserQuestion"])
        let h = groups[2]["hooks"]?.items?.first
        XCTAssertEqual(h?["type"]?.stringValue, "command")
        XCTAssertEqual(h?["command"]?.stringValue, inst.answerCommand)
        XCTAssertTrue(inst.answerCommand.hasSuffix(#"/bin/island-answer""#))
        if case .number(let n)? = h?["timeout"] { XCTAssertEqual(n, "600") } else { XCTFail("timeout") }
        // An old install that has the status hooks only gets just the answer hook on repair.
        var v = try OJSON.parse(try read())
        var hooks = v["hooks"]!
        hooks.set("PermissionRequest", .array(Array(groups.prefix(2))))
        v.set("hooks", hooks)
        try write(v.dumps(indent: 2))
        XCTAssertEqual(inst.status(), .partial(wired: 10))
        let r = try inst.install(hookSource: hookSource)
        XCTAssertEqual(r.events, ["answers (PermissionRequest AskUserQuestion)"])
        XCTAssertEqual(inst.status(), .connected)
        try inst.uninstall()
        XCTAssertFalse(try read().contains("island-answer"))
        XCTAssertTrue(try read().contains("mine.sh"))
    }

    func testInstallRefusesWithoutTheAnswerHook() throws {
        try write("{}")
        try FileManager.default.removeItem(at: answerSource)
        XCTAssertThrowsError(try inst.install(hookSource: hookSource))
        XCTAssertEqual(try read(), "{}")
        XCTAssertEqual(backups(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inst.hookFile.path))
    }

    func testRefreshHookOnlyWhenStale() throws {
        try write("{}")
        try inst.install(hookSource: hookSource)
        XCTAssertFalse(inst.refreshHookIfStale(hookSource: hookSource))
        try Data("#!/bin/sh\n# v2\nexit 0\n".utf8).write(to: hookSource)
        XCTAssertTrue(inst.refreshHookIfStale(hookSource: hookSource))
        XCTAssertEqual(try Data(contentsOf: inst.hookFile), try Data(contentsOf: hookSource))
        try Data("#!/bin/sh\n# answer v2\nexit 0\n".utf8).write(to: answerSource)
        XCTAssertTrue(inst.refreshHookIfStale(hookSource: hookSource))
        XCTAssertEqual(try Data(contentsOf: inst.answerFile), try Data(contentsOf: answerSource))
    }

    func testStyleDetection() {
        XCTAssertEqual(HookInstaller.style(of: "{\"a\": 1}\n").indent, 2)
        XCTAssertEqual(HookInstaller.style(of: "{\n    \"a\": 1\n}").indent, 4)
        XCTAssertFalse(HookInstaller.style(of: "{}").newline)
        XCTAssertTrue(HookInstaller.style(of: "").newline)
    }
}

final class UpdatePolicyTests: XCTestCase {
    let feed = "https://raw.githubusercontent.com/markveltre/claude-island/main/appcast.xml"
    let key = "jAs/XNvOlrr0goF1l66chvjqRVG8pNySH6PYJKdcTI8="

    func testLocalBuildNeverChecks() {
        // A local build has the Sparkle keys (same Info.plist) but not the public-build flag.
        let d = UpdatePolicy.decide(info: ["SUFeedURL": feed, "SUPublicEDKey": key, "SUEnableAutomaticChecks": true])
        XCTAssertFalse(d.isEnabled)
        XCTAssertFalse(UpdatePolicy.decide(info: [UpdatePolicy.publicBuildKey: false, "SUFeedURL": feed, "SUPublicEDKey": key]).isEnabled)
    }

    func testPublicBuildChecks() {
        XCTAssertEqual(UpdatePolicy.decide(info: [UpdatePolicy.publicBuildKey: true, "SUFeedURL": feed, "SUPublicEDKey": key]), .enabled)
    }

    func testPublicBuildNeedsHttpsFeedAndKey() {
        XCTAssertFalse(UpdatePolicy.decide(info: [UpdatePolicy.publicBuildKey: true, "SUFeedURL": "http://x/appcast.xml", "SUPublicEDKey": key]).isEnabled)
        XCTAssertFalse(UpdatePolicy.decide(info: [UpdatePolicy.publicBuildKey: true, "SUFeedURL": feed]).isEnabled)
        XCTAssertFalse(UpdatePolicy.decide(info: [UpdatePolicy.publicBuildKey: true, "SUFeedURL": feed, "SUPublicEDKey": "short"]).isEnabled)
    }

    func testShippedInfoPlistIsLocalByDefault() throws {
        // Resources/Info.plist (what every build starts from) must not carry the public flag.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let info = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: Any])
        XCTAssertNil(info[UpdatePolicy.publicBuildKey])
        XCTAssertFalse(UpdatePolicy.decide(info: info).isEnabled)
        var pub = info
        pub[UpdatePolicy.publicBuildKey] = true
        XCTAssertEqual(UpdatePolicy.decide(info: pub), .enabled, "feed URL and public key are in place")
        XCTAssertEqual(info["SUFeedURL"] as? String, feed)
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUScheduledCheckInterval"] as? Int, 86400)
    }
}

final class OnboardingTests: XCTestCase {
    func testPageOrder() {
        XCTAssertEqual(OnboardingNav.pages, [.welcome, .howItWorks, .connect, .reading, .opening, .quickKey, .tidy, .wardrobe, .done])
    }

    func testNavigation() {
        var n = OnboardingNav()
        XCTAssertTrue(n.isFirst)
        XCTAssertFalse(n.back())
        for _ in 0..<8 { XCTAssertTrue(n.next()) }
        XCTAssertEqual(n.page, .done)
        XCTAssertTrue(n.isLast)
        XCTAssertFalse(n.next(), "Continue on the last page closes the tour")
        XCTAssertTrue(n.back())
        XCTAssertEqual(n.page, .wardrobe)
        XCTAssertEqual(OnboardingNav(start: .connect).accessibilityPosition, "Page 3 of 9")
    }

    func testFirstRunShowsOnce() {
        XCTAssertEqual(OnboardingGate.onLaunch(flag: nil, hooksInstalled: false, hasUsageData: false), .show)
        XCTAssertEqual(OnboardingGate.onLaunch(flag: true, hooksInstalled: false, hasUsageData: false), .nothing)
    }

    func testExistingInstallIsSeededNotShown() {
        XCTAssertEqual(OnboardingGate.onLaunch(flag: nil, hooksInstalled: true, hasUsageData: false), .seed)
        XCTAssertEqual(OnboardingGate.onLaunch(flag: nil, hooksInstalled: false, hasUsageData: true), .seed)
        XCTAssertEqual(OnboardingGate.onLaunch(flag: true, hooksInstalled: true, hasUsageData: true), .nothing)
    }

    func testUsageDataDetection() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("island-onb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        XCTAssertFalse(OnboardingGate.hasUsageData(support: d))
        try Data("{}".utf8).write(to: d.appendingPathComponent("stats.json"))
        XCTAssertTrue(OnboardingGate.hasUsageData(support: d))
    }
}

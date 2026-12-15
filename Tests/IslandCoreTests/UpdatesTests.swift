import AppKit
import XCTest
@testable import IslandCore

final class WhatsNewTests: XCTestCase {
    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    private func bundled() throws -> [WhatsNewEntry] {
        WhatsNew.parse(try Data(contentsOf: repo.appendingPathComponent("Resources/WhatsNew.json")))
    }
    private func e(_ v: String) -> WhatsNewEntry {
        WhatsNewEntry(version: v, title: "t\(v)", bullets: (0..<3).map { .init(symbol: "star", text: "b\($0)") })
    }

    func testShowOnLaunchOnlyAfterAnUpdate() {
        XCTAssertFalse(WhatsNew.showOnLaunch(lastSeen: nil, current: "1.0.4"), "fresh install: the tour, not this card")
        XCTAssertTrue(WhatsNew.showOnLaunch(lastSeen: "1.0.3", current: "1.0.4"))
        XCTAssertFalse(WhatsNew.showOnLaunch(lastSeen: "1.0.4", current: "1.0.4"))
        XCTAssertFalse(WhatsNew.showOnLaunch(lastSeen: "1.0.5", current: "1.0.4"), "a downgrade shows nothing")
        XCTAssertTrue(WhatsNew.showOnLaunch(lastSeen: "1.0.9", current: "1.0.10"))
    }

    func testEntriesSinceLastSeenNewestFirstCapped() {
        let all = ["1.0.1", "1.0.2", "1.0.3", "1.0.4", "1.0.5"].map(e)
        XCTAssertEqual(WhatsNew.entries(all, since: "1.0.3", current: "1.0.4").map(\.version), ["1.0.4"])
        XCTAssertEqual(WhatsNew.entries(all, since: "1.0.0", current: "1.0.5").map(\.version), ["1.0.5", "1.0.4", "1.0.3"])
        XCTAssertEqual(WhatsNew.entries(all, since: nil, current: "1.0.2").map(\.version), ["1.0.2", "1.0.1"], "menu: up to the running version")
        XCTAssertEqual(WhatsNew.entries(all, since: "1.0.5", current: "1.0.5"), [])
    }

    func testCompare() {
        XCTAssertEqual(WhatsNew.compare("1.0.10", "1.0.9"), .orderedDescending)
        XCTAssertEqual(WhatsNew.compare("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(WhatsNew.compare("1.2.0", "1.10.0"), .orderedAscending)
    }

    /// The bundled notes are valid, cover the version in Info.plist, and every symbol exists.
    func testBundledFileIsComplete() throws {
        let all = try bundled()
        let plist = try XCTUnwrap(NSDictionary(contentsOf: repo.appendingPathComponent("Resources/Info.plist")))
        let version = try XCTUnwrap(plist["CFBundleShortVersionString"] as? String)
        XCTAssertEqual(WhatsNew.problems(all, requiring: version), [])
        for v in ["1.0.1", "1.0.2", "1.0.3"] { XCTAssertTrue(all.contains { $0.version == v }, v) }
        for entry in all {
            for b in entry.bullets {
                XCTAssertNotNil(NSImage(systemSymbolName: b.symbol, accessibilityDescription: nil), "\(entry.version): \(b.symbol)")
                XCTAssertLessThanOrEqual(b.text.count, 140, "\(entry.version): keep bullets short")
            }
        }
    }

    func testLastSeenForOlderInstalls() {
        XCTAssertNil(WhatsNew.lastSeen(stored: nil, existingInstall: false), "fresh install")
        XCTAssertEqual(WhatsNew.lastSeen(stored: nil, existingInstall: true), "1.0.3", "updated from a build before the key")
        XCTAssertEqual(WhatsNew.lastSeen(stored: "1.0.4", existingInstall: true), "1.0.4")
        XCTAssertTrue(WhatsNew.showOnLaunch(lastSeen: WhatsNew.lastSeen(stored: nil, existingInstall: true), current: "1.0.4"))
    }

    func testCardHeightGrowsAndIsCapped() throws {
        let all = try bundled()
        let one = WhatsNew.cardHeight(Array(all.prefix(1)))
        let three = WhatsNew.cardHeight(Array(all.prefix(3)))
        XCTAssertGreaterThan(one, 150)
        XCTAssertGreaterThan(three, one)
        XCTAssertLessThanOrEqual(three, WhatsNew.maxHeight)
    }

    func testProblems() {
        XCTAssertEqual(WhatsNew.problems([e("1.0.1")], requiring: "1.0.2"), ["no entry for 1.0.2"])
        var two = e("1.0.1"); two.bullets.removeLast(2)
        XCTAssertEqual(WhatsNew.problems([two]), ["1.0.1: 1 bullets (want 3-6)"])
        XCTAssertEqual(WhatsNew.problems([e("1.0.1"), e("1.0.1")]), ["duplicate versions"])
    }
}

final class UpdateInstallGateTests: XCTestCase {
    private func gate(collapsed: Bool = true, window: Bool = false, party: Bool = false,
                      busy: TimeInterval? = 600, idle: TimeInterval = 300) -> UpdateInstallGate {
        UpdateInstallGate(collapsed: collapsed, windowOpen: window, celebrating: party, secondsSinceBusy: busy, userIdleSeconds: idle)
    }

    func testUnansweredCardStopsBlockingAfterLongIdle() {
        func card(_ up: TimeInterval, idle: TimeInterval, busy: TimeInterval? = 600) -> String? {
            UpdateInstallGate(collapsed: false, whatsNewOpenSeconds: up, windowOpen: false, celebrating: false,
                              secondsSinceBusy: busy, userIdleSeconds: idle).waitReason
        }
        XCTAssertEqual(card(60, idle: 3600), "what's new card up")
        XCTAssertEqual(card(3600, idle: 1799), "what's new card up")
        XCTAssertNil(card(1800, idle: 1800))
        XCTAssertEqual(card(3600, idle: 3600, busy: 10), "a session was busy 10s ago", "the other rules still apply")
        XCTAssertEqual(gate(collapsed: false, idle: 9999).waitReason, "island open", "an open list never counts")
    }

    func testFirstValueOfTheToggleKeepsAnEarlierOff() {
        XCTAssertTrue(UpdatePrefs.initialAutomatic(sparkleChecks: nil), "never chosen: new default")
        XCTAssertTrue(UpdatePrefs.initialAutomatic(sparkleChecks: true))
        XCTAssertFalse(UpdatePrefs.initialAutomatic(sparkleChecks: false), "turned checks off in 1.0.3: stays off")
    }

    func testInstallsOnlyWhenNobodyWouldNotice() {
        XCTAssertNil(gate().waitReason)
        XCTAssertNil(gate(busy: nil).waitReason, "no session seen since launch")
        XCTAssertEqual(gate(collapsed: false).waitReason, "island open")
        XCTAssertEqual(gate(window: true).waitReason, "a window or panel is open")
        XCTAssertEqual(gate(party: true).waitReason, "celebrating")
        XCTAssertEqual(gate(busy: 0).waitReason, "a session was busy 0s ago")
        XCTAssertEqual(gate(busy: 119).waitReason, "a session was busy 119s ago")
        XCTAssertNil(gate(busy: 120).waitReason)
        XCTAssertEqual(gate(idle: 59).waitReason, "user active 59s ago")
        XCTAssertNil(gate(idle: 60).waitReason)
    }
}

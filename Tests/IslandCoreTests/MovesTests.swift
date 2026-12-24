import XCTest
@testable import IslandCore

final class MovesTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func date(_ month: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: month, day: 15, hour: 12))! }

    private func gate(collapsed: Bool = true, needsYou: Bool = false, working: Bool = false, muted: Bool = false,
                      quiet: Bool = false, reduceMotion: Bool = false) -> SurpriseGate {
        SurpriseGate(collapsed: collapsed, needsYou: needsYou, working: working, muted: muted, quiet: quiet, reduceMotion: reduceMotion)
    }
    private func only(_ acts: Act...) -> MoveSettings { var s = MoveSettings(); s.off = Set(Act.moves).subtracting(acts); return s }

    func testGate() {
        var s = SurpriseScheduler(rng: SeededRNG(seed: 1))
        var set = MoveSettings()
        XCTAssertNotNil(s.roll(gate(), set, now: date(12), calendar: cal))
        XCTAssertNotNil(s.roll(gate(working: true), set, now: date(12), calendar: cal), "on by default while working")
        for g in [gate(collapsed: false), gate(needsYou: true), gate(muted: true), gate(quiet: true), gate(reduceMotion: true)] {
            XCTAssertNil(s.roll(g, set, now: date(12), calendar: cal))
        }
        set.whileWorking = false
        XCTAssertNil(s.roll(gate(working: true), set, now: date(12), calendar: cal))
    }

    func testDelays() {
        var s = SurpriseScheduler(rng: SeededRNG(seed: 2))
        for f in MoveFrequency.allCases {
            for _ in 0..<200 { XCTAssertTrue(f.delay.contains(s.nextDelay(f)), "\(f)") }
        }
    }

    func testOnlyChosenMovesPlayAndASingleOneStaysAlone() {
        var s = SurpriseScheduler(rng: SeededRNG(seed: 3))
        let one = only(.dance)
        for _ in 0..<5_000 { XCTAssertEqual(s.roll(gate(), one, now: date(6), calendar: cal), .dance) }
        XCTAssertNil(s.roll(gate(), only(), now: date(6), calendar: cal), "everything off: he stays still")
        XCTAssertNil(s.roll(gate(), only(.snowball), now: date(6), calendar: cal), "only an out-of-season move")
    }

    func testNoRepeatsBackflipFavouredRainbowRare() {
        var s = SurpriseScheduler(rng: SeededRNG(seed: 42))
        var set = MoveSettings(); set.frequency = .rarely
        var counts: [Act: Int] = [:], last: Act?
        let n = 100_000
        for _ in 0..<n {
            let a = s.roll(gate(), set, now: date(12), calendar: cal)!
            if a != .rainbow { XCTAssertNotEqual(a, last); last = a }
            counts[a, default: 0] += 1
        }
        XCTAssertEqual(Double(counts[.rainbow]!) / Double(n), 1.0 / 200, accuracy: 0.001)
        XCTAssertEqual(Set(counts.keys), Set(Act.moves + Act.ultraRare), "every move turns up")
        for a in Act.moves where a != .backflip { XCTAssertGreaterThan(counts[.backflip]!, 2 * counts[a]!, "\(a)") }
    }

    func testSnowballSeason() {
        for m in 1...12 { XCTAssertEqual(Act.snowball.inSeason(date(m), calendar: cal), [12, 1, 2].contains(m), "month \(m)") }
        XCTAssertTrue(Act.dance.inSeason(date(7), calendar: cal))
    }

    func testSettingsSurviveUnknownMovesAndMissingFields() throws {
        var s = MoveSettings(); s.toggle(.sneeze); s.frequency = .often; s.whileWorking = false
        XCTAssertEqual(try JSONDecoder().decode(MoveSettings.self, from: JSONEncoder().encode(s)), s)
        let odd = try JSONDecoder().decode(MoveSettings.self, from: Data(#"{"off":["sneeze","teleport"],"frequency":"hourly"}"#.utf8))
        XCTAssertEqual(odd.off, [.sneeze]); XCTAssertEqual(odd.frequency, .sometimes); XCTAssertTrue(odd.whileWorking)
        s.toggle(.sneeze); XCTAssertTrue(s.isOn(.sneeze))
    }

    /// Everything a move draws has to land in the small space beside the notch.
    func testNewMovesStayInTheWing() {
        for a in [Act.dance, .jumpAround, .spin, .jumpRope, .lift, .guitar, .skateboard, .snowball] {
            for i in 0..<Int(a.duration * 60) {
                let f = a.frame(at: Double(i) / 60)
                XCTAssertLessThanOrEqual(abs(f.dx), 1.5, "\(a)")
                XCTAssertNotNil(ClawdSprite.eyes[f.pose.eyes]); XCTAssertNotNil(ClawdSprite.arms[f.pose.arms]); XCTAssertNotNil(ClawdSprite.feet[f.pose.feet])
                for p in f.props {
                    XCTAssertTrue((0...17).contains(p.x), "\(a) x \(p.x)"); XCTAssertTrue((-5...7).contains(p.y), "\(a) y \(p.y)")
                }
            }
            XCTAssertNotEqual(a.frame(at: a.posterTime), ActFrame(), "\(a) poster shows the move")
        }
    }
}

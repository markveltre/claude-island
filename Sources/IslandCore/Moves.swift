import Foundation

/// The moves Clawd does on the collapsed island, and the owner's settings for them (Wardrobe window,
/// Moves tab). The frames for the older moves are in Acts.swift; the newer ones are below.
///
/// Room to draw (pose pixels): the wing is barely wider than Clawd, so x stays in about -1…18 and
/// y in -4 (above a hat) … 7 (three rows under the feet). Past x 18 is the camera notch.

// MARK: - Settings

public enum MoveFrequency: String, CaseIterable, Codable, Sendable {
    case rarely, sometimes, often, nonstop

    public var title: String {
        switch self { case .rarely: "Rarely"; case .sometimes: "Sometimes"; case .often: "Often"; case .nonstop: "Nonstop" }
    }
    public var detail: String {
        switch self {
        case .rarely: "Every 20 to 40 minutes"
        case .sometimes: "About every 5 minutes"
        case .often: "About every minute"
        case .nonstop: "One after another"
        }
    }
    /// Seconds between moves.
    public var delay: ClosedRange<TimeInterval> {
        switch self {
        case .rarely: 20 * 60 ... 40 * 60
        case .sometimes: 4 * 60 ... 6 * 60
        case .often: 45 ... 75
        case .nonstop: 0.3 ... 0.3
        }
    }
    /// One in this many picks is the rainbow: about once per 100 hours of moves at every setting,
    /// so moving more often doesn't make it common.
    public var ultraRareOdds: Int {
        switch self { case .rarely: 200; case .sometimes: 1_200; case .often: 6_000; case .nonstop: 150_000 }
    }
}

public struct MoveSettings: Equatable, Sendable {
    /// Moves switched off (not "on", so a move added in an update starts switched on).
    public var off: Set<Act> = []
    public var frequency: MoveFrequency = .sometimes
    public var whileWorking = true
    public init() {}

    public func isOn(_ a: Act) -> Bool { !off.contains(a) }
    public mutating func toggle(_ a: Act) { if off.remove(a) == nil { off.insert(a) } }

    /// What Clawd may do now: switched on and in season.
    public func available(_ now: Date, calendar: Calendar = .current) -> [Act] {
        Act.moves.filter { isOn($0) && $0.inSeason(now, calendar: calendar) }
    }
}

/// Lenient: unknown moves (a newer version's) and missing fields never reset the rest.
extension MoveSettings: Codable {
    enum Key: String, CodingKey { case off, frequency, whileWorking }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        off = Set(((try? c.decode([String].self, forKey: .off)) ?? []).compactMap(Act.init(rawValue:)))
        frequency = (try? c.decode(MoveFrequency.self, forKey: .frequency)) ?? .sometimes
        whileWorking = (try? c.decode(Bool.self, forKey: .whileWorking)) ?? true
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Key.self)
        try c.encode(off.map(\.rawValue).sorted(), forKey: .off)
        try c.encode(frequency, forKey: .frequency)
        try c.encode(whileWorking, forKey: .whileWorking)
    }
}

// MARK: - The moves

extension Act {
    /// Every move the owner can switch on or off, in the order of the Moves tab.
    public static let moves: [Act] = [
        .dance, .backflip, .jumpAround, .spin, .moonwalk, .juggle, .jumpRope, .lift, .guitar,
        .skateboard, .peek, .yawnStretch, .sneeze, .snowball,
    ]
    /// A move or the rainbow: decoration, so alerts and an opening list stop it.
    public var isMove: Bool { Act.moves.contains(self) || Act.ultraRare.contains(self) }

    /// The snowball toss is for December to February.
    public func inSeason(_ now: Date, calendar: Calendar = .current) -> Bool {
        self != .snowball || [12, 1, 2].contains(calendar.component(.month, from: now))
    }

    /// A telling moment, for still pictures of the move.
    public var posterTime: TimeInterval {
        switch self {
        case .dance: 0.3
        case .backflip: 0.4
        case .jumpAround: 0.25
        case .spin: 0.18
        case .moonwalk: 0.5
        case .juggle: 0.45
        case .jumpRope: 0.05
        case .lift: 0.7
        case .guitar: 0.5
        case .skateboard: 1.2
        case .peek: 1.1
        case .yawnStretch: 0.8
        case .sneeze: 0.55
        case .snowball: 0.75
        default: 0.3
        }
    }

    /// Frames of the moves added with the Moves tab (`frame(at:)` handles the ends).
    func moveFrame(at t: TimeInterval) -> ActFrame {
        switch self {
        case .dance:
            // side to side on the beat, one arm then the other, two notes floating up
            let beat = Int(t / 0.2) % 4
            let side = [-1.0, 0, 1, 0][beat]
            let rise = Int(t / 0.3) % 4
            return ActFrame(pose: P("open", beat < 2 ? "up" : "one-up", side < 0 ? "left" : side > 0 ? "right" : "both"),
                            dx: side, dy: side == 0 ? -0.5 : 0, rotation: side * 6,
                            props: Art.note(x: 0, y: -1 - rise, .cyan) + Art.note(x: 15, y: -1 - (rise + 2) % 4, .pink))
        case .jumpAround:
            // three hops: left, right, home
            let stops = [0.0, -1.5, 1.5, 0]
            let hop = min(Int(t / 0.5), 2)
            let p = min((t - Double(hop) * 0.5) / 0.4, 1)     // 0.4 s in the air, 0.1 s landed
            let landed = p >= 1
            return ActFrame(pose: P("open", landed ? "down" : "up"), dx: stops[hop] + (stops[hop + 1] - stops[hop]) * p,
                            dy: landed ? 0.4 : -2 * sin(p * .pi))
        case .spin:
            // turns on the spot (front, side, back, side), then stands dizzy with stars
            if t < 1.44 {
                let face = ["open", "right", "back", "left"][Int(t / 0.12) % 4]
                return ActFrame(pose: P(face, "up"), dy: -0.5)
            }
            let k = Int(t / 0.15)
            return ActFrame(pose: P("closed"), dx: k % 2 == 0 ? -0.5 : 0.5,
                            props: [ArtPixel(x: 3 + k % 4 * 4, y: -2, paint: .gold), ArtPixel(x: 13 - k % 4 * 3, y: -3, paint: .white)])
        case .jumpRope:
            // the rope goes over the head, down the front and under the feet as he hops
            switch Int(t / 0.13) % 4 {
            case 0: return ActFrame(pose: P("open"), props: Art.rope(row: -3))
            case 1: return ActFrame(pose: P("open"), dy: -0.5, props: Art.rope(row: 3))
            case 2: return ActFrame(pose: P("open"), dy: -1.5, props: Art.rope(row: 6))
            default: return ActFrame(pose: P("open"), dy: -0.5, props: Art.rope(row: nil))
            }
        case .lift:
            // two slow presses overhead, eyes shut with the effort
            let r = t.truncatingRemainder(dividingBy: 1.2)
            if r < 0.3 { return ActFrame(props: Art.barbell(y: 3)) }
            if r < 0.45 { return ActFrame(pose: P("closed"), dy: 0.3, props: Art.barbell(y: 0)) }
            if r < 0.95 {
                return ActFrame(pose: P("closed", "up"), dx: Int(r / 0.06) % 2 == 0 ? 0.15 : -0.15, props: Art.barbell(y: -2))
            }
            return ActFrame(pose: P("open"), props: Art.barbell(y: 0))   // past the brow, never over the eyes
        case .guitar:
            // strums with one hand, rocking, a note now and then
            let k = Int(t / 0.15)
            let rise = Int(t / 0.25) % 4
            return ActFrame(pose: P(k % 8 < 5 ? "open" : "closed", k % 2 == 0 ? "one-up" : "down"),
                            dy: k % 4 < 2 ? 0 : -0.4, rotation: k % 4 < 2 ? -4 : 4,
                            props: Art.guitar + Art.note(x: 1, y: -1 - rise, .gold))
        case .skateboard:
            // rolls along (the ground slides by) with an ollie in the middle
            let air = t > 0.9 && t < 1.5 ? sin((t - 0.9) / 0.6 * .pi) : 0
            let dash = 5 - Int(t / 0.07) % 6
            // Props move with him, so the ground is left out while he is in the air.
            let ground = air > 0 ? [] : stride(from: dash, to: 18, by: 6).map { ArtPixel(x: $0, y: 7, paint: .grey) }
            return ActFrame(pose: P("right", air > 0 ? "up" : "one-up"), dy: -2.2 * air, rotation: air > 0 ? -14 * air : 0,
                            props: Art.board(wheel: Int(t / 0.1) % 2 == 0 ? .white : .grey) + ground)
        case .snowball:
            // tosses a snowball straight up; it comes down on his head
            if t < 0.4 { return ActFrame(pose: P("open", "one-up"), props: Art.ball(x: 15, y: -1)) }
            if t < 1.1 {
                let p = (t - 0.4) / 0.7
                return ActFrame(pose: P(p < 0.5 ? "right" : "open", "one-up"),
                                props: Art.ball(x: Int((15 - 7 * p).rounded()), y: Int((-1 - 3.2 * sin(p * .pi)).rounded())))
            }
            if t < 1.25 { return ActFrame(pose: P("closed"), dy: 0.5, props: Art.splat) }
            if t < 1.8 { return ActFrame(pose: P("closed"), props: Art.snowCap) }
            return ActFrame(pose: P("closed"), dx: Int(t / 0.08) % 2 == 0 ? -0.7 : 0.7, props: Art.shaken(Int((t - 1.8) / 0.12)))
        default: return ActFrame()
        }
    }
}

/// Pixel props for the moves.
private enum Art {
    static func row(_ xs: ClosedRange<Int>, _ y: Int, _ p: Paint) -> [ArtPixel] { xs.map { ArtPixel(x: $0, y: y, paint: p) } }

    static func note(x: Int, y: Int, _ p: Paint) -> [ArtPixel] {
        [ArtPixel(x: x, y: y, paint: p), ArtPixel(x: x + 1, y: y, paint: p), ArtPixel(x: x + 1, y: y - 1, paint: p)]
    }
    /// The rope between the hands (row 2) and `row`; nil = behind him, only its ends show.
    static func rope(row y: Int?) -> [ArtPixel] {
        guard let y else { return [ArtPixel(x: 0, y: 1, paint: .white), ArtPixel(x: 17, y: 1, paint: .white)] }
        let side = y < 2 ? (y + 1)...1 : 3...max(3, y - 1)
        return row(1...16, y, .white) + side.flatMap { [ArtPixel(x: 0, y: $0, paint: .white), ArtPixel(x: 17, y: $0, paint: .white)] }
    }
    static func barbell(y: Int) -> [ArtPixel] {
        row(2...15, y, .grey) + (y - 1 ... y + 1).flatMap { row(0...1, $0, .red) + row(16...17, $0, .red) }
    }
    static let guitar = row(7...11, 3, .red) + row(8...11, 2, .red) + [ArtPixel(x: 9, y: 3, paint: .white)]
        + row(12...13, 2, .brown) + row(14...15, 1, .brown) + row(16...17, 0, .gold)
    static func board(wheel: Paint) -> [ArtPixel] {
        row(2...15, 5, .blue) + [ArtPixel(x: 1, y: 4, paint: .blue), ArtPixel(x: 16, y: 4, paint: .blue)]
            + row(4...5, 6, wheel) + row(12...13, 6, wheel)
    }
    // Snow is pale blue, so it shows against the white of a Santa hat.
    static func ball(x: Int, y: Int) -> [ArtPixel] { row(x...(x + 1), y, .water) }
    static let snowCap = row(5...12, -1, .water) + row(7...10, -2, .water)
    static let splat = row(4...13, -1, .water) + [(2, -2), (5, -3), (9, -3), (12, -3), (15, -2)].map { ArtPixel(x: $0.0, y: $0.1, paint: .water) }
    /// Bits of snow falling off both sides as he shakes.
    static func shaken(_ step: Int) -> [ArtPixel] {
        [(1, 0), (3, -2), (14, -2), (17, 0)].map { ArtPixel(x: $0.0, y: min($0.1 + step, 5), paint: .water) }
    }
}

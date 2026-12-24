import Foundation

/// Claude Code's mascot ("Clawd"), as drawn in the Claude Code CLI welcome banner.
///
/// Source of truth: the CLI's own pose tables (Claude Code 2.1.322 binary, component that renders
/// the banner; colour `clawd_body: rgb(215,119,87)`, eye background `clawd_background: rgb(0,0,0)`).
/// The glyph strings below are copied verbatim from those tables. The banner it produces is:
///
///      ▐▛███▛█
///     ▝▜██████▀
///      ▝▝   ▝▝
///
/// Every terminal cell is decoded into 2x2 quadrant pixels (▛ = top-left, top-right, bottom-left
/// filled, …), so the sprite is 18 x 6 "pixels". Terminal cells are ~twice as tall as wide, so each
/// pixel is drawn twice as tall as it is wide (`pixelAspect`), which keeps the banner's proportions.
///
/// Mascot art is Anthropic's branding; copied here for personal/local use (see DECISIONS.md).
public enum ClawdSprite {
    public static let pixelAspect: Double = 2      // pixel height / width
    public static let cellsWide = 9
    public static let width = 18                   // pixels
    public static let poseHeight = 6               // 3 cell rows x 2
    public static let canvasHeight = 7             // one spare row so hop/bob can shift without clipping

    // MARK: CLI tables (verbatim)

    public struct Arms: Sendable { let r1L, r1R, r2L, r2R: String }
    public static let arms: [String: Arms] = [
        "down":   Arms(r1L: " \u{2590}", r1R: "", r2L: "\u{259D}\u{259C}", r2R: "\u{2588}\u{2580}"),
        "up":     Arms(r1L: "\u{2597}\u{259F}", r1R: "\u{2584}", r2L: " \u{259C}", r2R: "\u{2588}\u{2598}"),
        "one-up": Arms(r1L: " \u{2590}", r1R: "\u{2584}", r2L: "\u{259D}\u{259C}", r2R: "\u{2588}\u{2598}"),
    ]
    /// Eye spans (columns 2…7 of row 0). `lid` spans are drawn as a closed eyelid.
    public static let eyes: [String: [(glyphs: String, lid: Bool)]] = [
        "open":   [("\u{259B}\u{2588}\u{2588}\u{2588}\u{259B}\u{2588}", false)],
        "left":   [("\u{259F}\u{2588}\u{2588}\u{2588}\u{259F}\u{2588}", false)],
        "right":  [("\u{2588}\u{259F}\u{2588}\u{2588}\u{2588}\u{259F}", false)],
        "closed": [("\u{2582}", true), ("\u{2588}\u{2588}\u{2588}", false), ("\u{2582}", true), ("\u{2588}", false)],
        // Not in the CLI: seen from behind (the spin), so no eyes.
        "back":   [("\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}", false)],
    ]
    public static let feet: [String: String] = [
        "both":  " \u{259D}\u{259D}   \u{259D}\u{259D} ",
        "left":  " \u{259D}\u{259D}      ",
        "right": "      \u{259D}\u{259D} ",
    ]
    /// Row 1, columns 2…6 (always solid).
    static let middle = "\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}"

    // MARK: Decoding

    /// Pixel kinds: "." empty, "O" body, "E" eye (black), "L" closed eyelid (body with a dark lower line).
    public struct Pose: Hashable, Sendable {
        public var eyes = "open", arms = "down", feet = "both"
        public init(eyes: String = "open", arms: String = "down", feet: String = "both") {
            self.eyes = eyes; self.arms = arms; self.feet = feet
        }
    }

    /// Quadrants of a block glyph: (top-left, top-right, bottom-left, bottom-right).
    static func quads(_ c: Character) -> (Bool, Bool, Bool, Bool) {
        switch c {
        case "\u{2588}": (true, true, true, true)     // █
        case "\u{2590}": (false, true, false, true)   // ▐
        case "\u{258C}": (true, false, true, false)   // ▌
        case "\u{259B}": (true, true, true, false)    // ▛
        case "\u{259C}": (true, true, false, true)    // ▜
        case "\u{2599}": (true, false, true, true)    // ▙
        case "\u{259F}": (false, true, true, true)    // ▟
        case "\u{259D}": (false, true, false, false)  // ▝
        case "\u{2598}": (true, false, false, false)  // ▘
        case "\u{2597}": (false, false, false, true)  // ▗
        case "\u{2596}": (false, false, true, false)  // ▖
        case "\u{2580}": (true, true, false, false)   // ▀
        case "\u{2584}": (false, false, true, true)   // ▄
        default: (false, false, false, false)
        }
    }

    /// Builds the 3 cell rows exactly as the CLI composes them, then decodes to an 18 x 6 grid.
    public static func grid(_ p: Pose) -> [String] {
        var px = Array(repeating: Array(repeating: Character("."), count: width), count: poseHeight)
        func put(_ glyphs: String, col: Int, row: Int, eyeSpan: Bool = false, lid: Bool = false) {
            for (i, ch) in glyphs.enumerated() {
                let c = col + i
                guard c < cellsWide else { continue }
                let x = c * 2, y = row * 2
                if lid {   // body-coloured cell with a dark lower sliver
                    px[y][x] = "O"; px[y][x + 1] = "O"; px[y + 1][x] = "L"; px[y + 1][x + 1] = "L"
                    continue
                }
                let q = quads(ch)
                let fill: [(Bool, Int, Int)] = [(q.0, x, y), (q.1, x + 1, y), (q.2, x, y + 1), (q.3, x + 1, y + 1)]
                for (on, xx, yy) in fill {
                    if on { px[yy][xx] = "O" } else if eyeSpan && ch != " " { px[yy][xx] = "E" }
                }
            }
        }
        let a = arms[p.arms] ?? arms["down"]!
        put(a.r1L, col: 0, row: 0)
        var col = 2
        for span in eyes[p.eyes] ?? eyes["open"]! {
            put(span.glyphs, col: col, row: 0, eyeSpan: true, lid: span.lid)
            col += span.glyphs.count
        }
        put(a.r1R, col: 8, row: 0)
        put(a.r2L, col: 0, row: 1)
        put(middle, col: 2, row: 1, eyeSpan: true)
        put(a.r2R, col: 7, row: 1)
        put(feet[p.feet] ?? feet["both"]!, col: 0, row: 2)
        return px.map { String($0) }
    }

    /// The banner pose, decoded (kept literally here so it is easy to eyeball / tweak; a unit test
    /// checks it equals `grid(Pose())`).
    public static let base: [String] = [
        "...OOOOOOOOOOOOO..",
        "...OOEOOOOOOOEOO..",
        ".OOOOOOOOOOOOOOOOO",
        "...OOOOOOOOOOOOO..",
        "...O.O.......O.O..",
        "..................",
    ]

    // MARK: Animation frames (all built from the CLI poses; silhouette unchanged, only shifted)

    public enum Mood: Sendable, CaseIterable { case working, waving, hop, sleepy }

    public struct Frame: Sendable {
        public let pose: Pose; public let dy: Int
        public init(pose: Pose, dy: Int) { self.pose = pose; self.dy = dy }
    }

    public static func frames(_ m: Mood) -> [Frame] {
        switch m {
        case .working:   // typing: right arm taps, eyes flick between the work and you
            return [Frame(pose: Pose(eyes: "left"), dy: 0),
                    Frame(pose: Pose(eyes: "left", arms: "one-up"), dy: 0),
                    Frame(pose: Pose(eyes: "left"), dy: 0),
                    Frame(pose: Pose(eyes: "left", arms: "one-up"), dy: 0),
                    Frame(pose: Pose(eyes: "open"), dy: 0),
                    Frame(pose: Pose(eyes: "open", arms: "one-up"), dy: 0)]
        case .waving:    // both arms up, then one arm waving
            return [Frame(pose: Pose(arms: "up"), dy: 0), Frame(pose: Pose(arms: "one-up"), dy: 0)]
        case .hop:       // arms up, jump a row
            return [Frame(pose: Pose(arms: "up"), dy: 0), Frame(pose: Pose(arms: "up"), dy: -1),
                    Frame(pose: Pose(arms: "up"), dy: -1), Frame(pose: Pose(arms: "up"), dy: 0),
                    Frame(pose: Pose(), dy: 0), Frame(pose: Pose(), dy: 0)]
        case .sleepy:    // eyes closed, still
            return [Frame(pose: Pose(eyes: "closed"), dy: 0)]
        }
    }

    /// Pixels to draw for a frame on the 18 x `canvasHeight` canvas (base sits one row down).
    public static func pixels(_ f: Frame) -> [(x: Int, y: Int, kind: Character)] {
        var out: [(Int, Int, Character)] = []
        for (y, row) in grid(f.pose).enumerated() {
            for (x, ch) in row.enumerated() where ch != "." {
                let yy = y + 1 + f.dy
                if yy >= 0 && yy < canvasHeight { out.append((x, yy, ch)) }
            }
        }
        return out
    }
}

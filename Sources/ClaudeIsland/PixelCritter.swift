import AppKit
import SwiftUI
import IslandCore

/// Session state -> mascot animation.
extension ClawdSprite.Mood {
    init(_ s: SessionState) {
        switch s {
        case .working: self = .working
        case .needsYou: self = .waving
        case .done: self = .hop
        case .idle: self = .sleepy
        }
    }

    var fps: Double {
        switch self {
        case .working: 5
        case .waving: 3
        case .hop: 7
        case .sleepy: 1
        }
    }
}

typealias Mood = ClawdSprite.Mood

enum ClawdColors {
    static let body = Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255)   // CLI clawd_body
    static let eye = Color.black                                                // CLI clawd_background

    static func paint(_ p: Paint) -> Color {
        switch p {
        case .red: Color(red: 0.88, green: 0.22, blue: 0.24)
        case .white: Color(white: 0.96)
        case .gold: Color(red: 1.0, green: 0.80, blue: 0.22)
        case .black: Color(white: 0.07)
        case .grey: Color(white: 0.42)
        case .blue: Color(red: 0.27, green: 0.52, blue: 0.96)
        case .purple: Color(red: 0.58, green: 0.38, blue: 0.90)
        case .brown: Color(red: 0.58, green: 0.36, blue: 0.20)
        case .green: Color(red: 0.32, green: 0.78, blue: 0.38)
        case .orange: Color(red: 0.98, green: 0.56, blue: 0.14)
        case .pink: Color(red: 1.0, green: 0.46, blue: 0.70)
        case .cyan: Color(red: 0.32, green: 0.80, blue: 0.96)
        case .tan: Color(red: 0.86, green: 0.72, blue: 0.52)
        case .water: Color(red: 0.56, green: 0.82, blue: 1.0)
        }
    }
}

/// Everything that decides one drawn frame of Clawd (pose, worn items, loose pixels, tint).
struct ClawdLook: Equatable {
    var pose = ClawdSprite.Pose()
    var worn: [Accessory] = []
    var props: [ArtPixel] = []
    var hue: Double?
}

/// Unit-pixel paths (1 unit = 1 sprite pixel; y = canvas row, the pose sits one row down). Built
/// once per pose / accessory, then only scaled when drawn. Main actor only (views build them).
@MainActor
enum ClawdCanvas {
    struct Shapes { let body: Path; let eyes: Path }

    private static var poses: [ClawdSprite.Pose: Shapes] = [:]
    private static var items: [Accessory: [(Paint, Path)]] = [:]

    static func shapes(_ pose: ClawdSprite.Pose) -> Shapes {
        if let s = poses[pose] { return s }
        var body = Path(), eyes = Path()
        for p in ClawdSprite.pixels(ClawdSprite.Frame(pose: pose, dy: 0)) {
            let r = CGRect(x: p.x, y: p.y, width: 1, height: 1)
            switch p.kind {
            case "E": eyes.addRect(r)
            case "L":
                body.addRect(r)
                eyes.addRect(CGRect(x: r.minX, y: r.maxY - 0.5, width: 1, height: 0.5))
            default: body.addRect(r)
            }
        }
        let s = Shapes(body: body, eyes: eyes)
        poses[pose] = s
        return s
    }

    static func paths(_ a: Accessory) -> [(Paint, Path)] {
        if let p = items[a] { return p }
        var by: [Paint: Path] = [:]
        for px in a.pixels { by[px.paint, default: Path()].addRect(CGRect(x: px.x, y: px.y + 1, width: 1, height: 1)) }
        let out = by.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
        items[a] = out
        return out
    }

    /// Extra drawing room around the 18 x 7 sprite box (hats above, held items / props beside).
    static let padTop = CGFloat(Accessory.headroom + 1), padSide: CGFloat = 4

    /// `look` as flat colour layers, bottom to top, in points inside a box that is the sprite box
    /// grown by the pads (see ClawdFigure).
    static func layers(_ look: ClawdLook, unit: CGSize) -> [(Color, Path)] {
        let t = CGAffineTransform(translationX: padSide * unit.width, y: padTop * unit.height)
            .scaledBy(x: unit.width, y: unit.height)
        let shapes = shapes(look.pose)
        let body = look.hue.map { Color(hue: $0, saturation: 0.62, brightness: 0.92) } ?? ClawdColors.body
        var out: [(Color, Path)] = [(body, shapes.body.applying(t)), (ClawdColors.eye, shapes.eyes.applying(t))]
        for a in look.worn {
            for (paint, path) in paths(a) { out.append((ClawdColors.paint(paint), path.applying(t))) }
        }
        for p in look.props {
            out.append((ClawdColors.paint(p.paint), Path(CGRect(x: p.x, y: p.y + 1, width: 1, height: 1)).applying(t)))
        }
        return out
    }
}

/// One still frame of Clawd at full size. Layout size is the sprite box only; hats and props draw
/// outside it (no clipping here; the island shape's mask trims anything above the screen edge).
/// Plain filled paths, not a Canvas: a Canvas is rasterised into GPU surfaces on every change, which
/// cost ~50 MB and most of the CPU while a sprite animated.
struct ClawdFigure: View {
    var look: ClawdLook
    var size: CGFloat

    var body: some View {
        let unit = CGSize(width: size / CGFloat(ClawdSprite.width), height: size / CGFloat(ClawdSprite.width) * CGFloat(ClawdSprite.pixelAspect))
        let layers = ClawdCanvas.layers(look, unit: unit)
        let w = (CGFloat(ClawdSprite.width) + 2 * ClawdCanvas.padSide) * unit.width
        let h = (CGFloat(ClawdSprite.canvasHeight) + ClawdCanvas.padTop) * unit.height
        Color.clear
            .frame(width: size, height: PixelCritter.height(forWidth: size))
            .overlay(alignment: .bottom) {
                ZStack(alignment: .topLeading) {
                    ForEach(layers.indices, id: \.self) { i in layers[i].1.fill(layers[i].0) }
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .allowsHitTesting(false)
            }
    }
}

/// Renders Clawd (see ClawdSprite). When `animating` is false the TimelineView is paused, so
/// nothing redraws (no CPU while idle); the still frame is the mood's first frame.
struct PixelCritter: View {
    var mood: Mood
    var animating: Bool
    /// Width in points; height follows the banner's proportions.
    var size: CGFloat = 20
    var worn: [Accessory] = []
    /// Eye pose override ("left" / "open" / "right"): Clawd looks at the pointer.
    var eyes: String?

    static func height(forWidth w: CGFloat) -> CGFloat {
        w * CGFloat(ClawdSprite.canvasHeight) * CGFloat(ClawdSprite.pixelAspect) / CGFloat(ClawdSprite.width)
    }

    var body: some View {
        let frames = ClawdSprite.frames(mood)
        Group {
            if animating && frames.count > 1 {
                // Looping: pre-rendered frames played by Core Animation (see SpriteLoop), so the app
                // does no work at all between state changes.
                let key = SpriteLoop.Key(mood: mood, worn: worn, eyes: eyes, size: size)
                let g = SpriteLoop.geometry(key)
                Color.clear
                    .frame(width: size, height: Self.height(forWidth: size))
                    .overlay(alignment: .bottom) {
                        SpriteLoop(key: key)
                            .frame(width: g.width, height: g.height)
                            .offset(y: g.down)
                            .allowsHitTesting(false)
                    }
            } else {
                still(frames[0])   // no timeline at all, nothing redraws
            }
        }
        .frame(width: size, height: Self.height(forWidth: size))
        .accessibilityLabel(Text("Claude"))
    }

    private func still(_ f: ClawdSprite.Frame) -> some View {
        var pose = f.pose
        if let eyes { pose.eyes = eyes }
        return ClawdFigure(look: ClawdLook(pose: pose, worn: worn), size: size)
            .offset(y: CGFloat(f.dy) * size / CGFloat(ClawdSprite.width) * CGFloat(ClawdSprite.pixelAspect))
    }
}

/// A looping mood animation that costs the app nothing while it plays. Each frame is drawn once
/// into a small bitmap; a discrete Core Animation keyframe loop on the layer's contents then swaps
/// them in the window server. A SwiftUI TimelineView here re-laid-out the whole island panel on
/// every sprite frame (~6-8% CPU for as long as any session was working).
struct SpriteLoop: NSViewRepresentable {
    struct Key: Equatable {
        var mood: Mood
        var worn: [Accessory]
        var eyes: String?
        var size: CGFloat
    }

    /// The bitmap's box in points: the figure box (see ClawdFigure) plus room for the frames'
    /// vertical bob (`up` above, `down` below).
    struct Geometry {
        var unit: CGSize
        var width: CGFloat, height: CGFloat
        var up: CGFloat, down: CGFloat
    }

    var key: Key

    static func geometry(_ k: Key) -> Geometry {
        let unit = CGSize(width: k.size / CGFloat(ClawdSprite.width),
                          height: k.size / CGFloat(ClawdSprite.width) * CGFloat(ClawdSprite.pixelAspect))
        let dys = ClawdSprite.frames(k.mood).map(\.dy)
        let up = CGFloat(max(0, -(dys.min() ?? 0))) * unit.height
        let down = CGFloat(max(0, dys.max() ?? 0)) * unit.height
        let w = (CGFloat(ClawdSprite.width) + 2 * ClawdCanvas.padSide) * unit.width
        let h = (CGFloat(ClawdSprite.canvasHeight) + ClawdCanvas.padTop) * unit.height
        return Geometry(unit: unit, width: w, height: h + up + down, up: up, down: down)
    }

    /// One bitmap per frame of the mood, at `scale` pixels per point.
    @MainActor static func render(_ k: Key, scale: CGFloat) -> [CGImage] {
        let g = geometry(k)
        let pw = max(Int((g.width * scale).rounded(.up)), 1), ph = max(Int((g.height * scale).rounded(.up)), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        return ClawdSprite.frames(k.mood).compactMap { f in
            guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            // Points, y down (as SwiftUI draws), the frame's bob baked in. Drawn at exactly `scale`
            // and centred in the whole-pixel bitmap, which the layer shows unscaled (crisp edges).
            ctx.translateBy(x: (CGFloat(pw) - g.width * scale) / 2, y: CGFloat(ph) - (CGFloat(ph) - g.height * scale) / 2)
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: 0, y: g.up + CGFloat(f.dy) * g.unit.height)
            var pose = f.pose
            if let e = k.eyes { pose.eyes = e }
            for (color, path) in ClawdCanvas.layers(ClawdLook(pose: pose, worn: k.worn), unit: g.unit) {
                ctx.addPath(path.cgPath)
                ctx.setFillColor(NSColor(color).cgColor)
                ctx.fillPath()
            }
            return ctx.makeImage()
        }
    }

    func makeNSView(context: Context) -> SpriteLoopView { SpriteLoopView() }
    func updateNSView(_ v: SpriteLoopView, context: Context) { v.key = key }
}

final class SpriteLoopView: NSView {
    var key: SpriteLoop.Key? { didSet { if key != oldValue { rebuild() } } }
    private var builtScale: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never   // the layer's contents are ours
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // Animations are dropped when a layer leaves its window, and the scale can differ per screen.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); rebuild() }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window?.backingScaleFactor != builtScale { rebuild() }
    }

    private func rebuild() {
        guard let key, let layer, let window else { return }
        builtScale = window.backingScaleFactor
        let images = SpriteLoop.render(key, scale: builtScale)
        layer.removeAnimation(forKey: "loop")
        layer.contentsGravity = .center
        layer.contentsScale = builtScale
        layer.contents = images.first
        guard images.count > 1 else { return }
        let a = CAKeyframeAnimation(keyPath: "contents")
        a.values = images
        a.calculationMode = .discrete
        a.duration = Double(images.count) / key.mood.fps
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        // Phase from the wall clock: sprites stay in step with each other and a rebuild (new
        // outfit, eyes following the pointer) carries on where the loop was.
        a.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            - fmod(Date().timeIntervalSinceReferenceDate, a.duration)
        layer.add(a, forKey: "loop")
    }
}

/// Pulses its content's opacity between `high` and `low` with a Core Animation loop on the layer
/// (runs in the window server): no timer and no SwiftUI updates while it pulses.
struct LayerPulse<Content: View>: NSViewRepresentable {
    var low: Double
    var high: Double = 1
    /// Seconds from `high` to `low` (a full blink is twice this).
    var half: Double
    var phase: Double = 0
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> PulseHostingView<Content> {
        let v = PulseHostingView(rootView: content)
        v.sizingOptions = []
        v.wantsLayer = true
        v.pulse = (low, high, half, phase)
        return v
    }
    func updateNSView(_ v: PulseHostingView<Content>, context: Context) { v.rootView = content }
}

final class PulseHostingView<Content: View>: NSHostingView<Content> {
    var pulse: (low: Double, high: Double, half: Double, phase: Double) = (0.35, 1, 0.6, 0)

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let layer else { return }
        layer.removeAnimation(forKey: "pulse")
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = pulse.high
        a.toValue = pulse.low
        a.duration = pulse.half
        a.autoreverses = true
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.repeatCount = .infinity
        // Phase from the wall clock, so dots that start at different moments keep their stagger.
        a.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            - fmod(Date().timeIntervalSinceReferenceDate + pulse.phase, 2 * pulse.half)
        a.isRemovedOnCompletion = false
        layer.add(a, forKey: "pulse")
    }
}

/// A one-shot act (celebration, surprise, reaction). Driven by its own TimelineView that exists only
/// while the act plays (AppModel removes it after `act.duration`). With Reduce Motion it shows the
/// act's items still (a party hat, a trophy) and fades, with no movement or confetti.
struct ActCritter: View {
    let act: Act
    let since: Date
    let size: CGFloat
    var worn: [Accessory] = []
    var reduceMotion = false

    var body: some View {
        let px = size / CGFloat(ClawdSprite.width)
        if reduceMotion {
            ClawdFigure(look: ClawdLook(worn: merge(act.frame(at: 0.3).extras)), size: size)
                .transition(.opacity)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                let f = act.frame(at: ctx.date.timeIntervalSince(since))
                ClawdFigure(look: ClawdLook(pose: f.pose, worn: merge(f.extras), props: f.props, hue: f.hue), size: size)
                    .rotationEffect(.degrees(f.rotation))
                    .offset(x: CGFloat(f.dx) * px, y: CGFloat(f.dy) * px * CGFloat(ClawdSprite.pixelAspect))
            }
            .accessibilityLabel(Text(act.title))
        }
    }

    /// Act items replace the worn item of the same slot (a party hat replaces the Santa hat).
    private func merge(_ extras: [Accessory]) -> [Accessory] {
        let slots = Set(extras.compactMap(\.slot))
        return worn.filter { $0.slot.map { !slots.contains($0) } ?? true } + extras
    }
}

/// Party confetti over the island strip: square pixels in party colours fall once and are gone.
struct ConfettiView: View {
    let since: Date
    let count: Int
    let px: CGFloat
    let length: TimeInterval

    private static let paints: [Paint] = [.pink, .cyan, .gold, .green, .orange, .white, .purple]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSince(since)
            Canvas { g, sz in
                for i in 0..<count {
                    // deterministic per piece: start x, delay, drift, fall speed
                    let h = Double((i &* 2_654_435_761) & 0xFFFF) / 65535
                    let h2 = Double((i &* 40_503 &+ 977) & 0xFFFF) / 65535
                    let delay = h2 * length * 0.45
                    let tt = t - delay
                    guard tt > 0 else { continue }
                    let x = h * sz.width + sin(tt * 5 + h * 9) * Double(px) * 1.5
                    let y = -Double(px) * 2 + tt * tt * 26 + tt * (14 + 22 * h2)
                    guard y < Double(sz.height) else { continue }
                    let r = CGRect(x: x, y: y, width: Double(px), height: Double(px))
                    g.fill(Path(r), with: .color(ClawdColors.paint(Self.paints[i % Self.paints.count])))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

import AppKit
import SwiftUI
import IslandCore

/// An act drawn ahead of time: one small bitmap per distinct look, and for every 1/30 s which bitmap
/// shows and where it sits. Core Animation plays it in the window server, so the app does no work
/// while Clawd moves (same idea as SpriteLoop; a 30 fps TimelineView re-laid-out the whole island).
@MainActor
struct ActFilm {
    struct Key: Hashable {
        var act: Act
        var worn: [Accessory]
        var size: CGFloat
        var scale: CGFloat
    }

    static let fps = 30.0
    /// Rows drawn below the sprite box (a skateboard, the ground).
    static let padBottom: CGFloat = 3

    let images: [CGImage]            // per 1/30 s; equal looks share one bitmap
    let transforms: [CATransform3D]  // per 1/30 s, about the sprite's centre, y up
    let looks: Int                   // distinct bitmaps

    /// The bitmap's size, and the sprite box's centre in it (points, y down).
    static func box(_ size: CGFloat) -> (size: CGSize, centre: CGPoint, unit: CGSize) {
        let u = CGSize(width: size / CGFloat(ClawdSprite.width), height: size / CGFloat(ClawdSprite.width) * CGFloat(ClawdSprite.pixelAspect))
        let w = (CGFloat(ClawdSprite.width) + 2 * ClawdCanvas.padSide) * u.width
        let h = (CGFloat(ClawdSprite.canvasHeight) + ClawdCanvas.padTop + padBottom) * u.height
        return (CGSize(width: w, height: h), CGPoint(x: w / 2, y: (ClawdCanvas.padTop + CGFloat(ClawdSprite.canvasHeight) / 2) * u.height), u)
    }

    private static var cache: [Key: ActFilm] = [:]
    static func make(_ k: Key) -> ActFilm {
        if let f = cache[k] { return f }
        if cache.count >= 16 { cache.removeAll() }   // bounded: an outfit change starts over
        let f = ActFilm(k)
        cache[k] = f
        return f
    }

    private init(_ k: Key) {
        let (size, _, unit) = Self.box(k.size)
        var drawn: [(look: ClawdLook, image: CGImage)] = []
        var images: [CGImage] = [], transforms: [CATransform3D] = []
        for i in 0..<max(Int((k.act.duration * Self.fps).rounded(.up)), 1) {
            let f = k.act.frame(at: Double(i) / Self.fps)
            let look = ClawdLook(pose: f.pose, worn: f.worn(over: k.worn), props: f.props, hue: f.hue)
            if let d = drawn.first(where: { $0.look == look }) {
                images.append(d.image)
            } else if let img = Self.draw(look, size: size, unit: unit, scale: k.scale) {
                drawn.append((look, img)); images.append(img)
            } else { continue }
            let move = CATransform3DMakeTranslation(CGFloat(f.dx) * unit.width, -CGFloat(f.dy) * unit.height, 0)
            transforms.append(CATransform3DRotate(move, -CGFloat(f.rotation) * .pi / 180, 0, 0, 1))
        }
        self.images = images; self.transforms = transforms; looks = drawn.count
    }

    private static func draw(_ look: ClawdLook, size: CGSize, unit: CGSize, scale: CGFloat) -> CGImage? {
        let pw = max(Int((size.width * scale).rounded(.up)), 1), ph = max(Int((size.height * scale).rounded(.up)), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: CGFloat(pw) / size.width, y: -CGFloat(ph) / size.height)
        for (color, path) in ClawdCanvas.layers(look, unit: unit) {
            ctx.addPath(path.cgPath)
            ctx.setFillColor(NSColor(color).cgColor)
            ctx.fillPath()
        }
        return ctx.makeImage()
    }
}

extension ActFrame {
    /// Act items replace the worn item of the same slot (a party hat replaces the Santa hat).
    func worn(over worn: [Accessory]) -> [Accessory] {
        let slots = Set(extras.compactMap(\.slot))
        return worn.filter { $0.slot.map { !slots.contains($0) } ?? true } + extras
    }
}

/// Plays an act's film from `since` (once, or over and over).
struct ActPlayer: NSViewRepresentable {
    struct Key: Equatable {
        var act: Act
        var since: Date
        var worn: [Accessory]
        var size: CGFloat
        var repeats = false
    }
    var key: Key

    func makeNSView(context: Context) -> ActPlayerView { ActPlayerView() }
    func updateNSView(_ v: ActPlayerView, context: Context) { v.key = key }
}

final class ActPlayerView: NSView {
    var key: ActPlayer.Key? { didSet { if key != oldValue { rebuild() } } }
    private let sprite = CALayer()   // our own layer: AppKit manages the view's layer geometry
    private var builtScale: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(sprite)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); rebuild() }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window?.backingScaleFactor != builtScale { rebuild() }
    }

    /// Puts the sprite layer in place for `k` (also used by the offscreen renders).
    @discardableResult
    func place(_ k: ActPlayer.Key, scale: CGFloat) -> ActFilm {
        let film = ActFilm.make(.init(act: k.act, worn: k.worn, size: k.size, scale: scale))
        let box = ActFilm.box(k.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.anchorPoint = CGPoint(x: box.centre.x / box.size.width, y: 1 - box.centre.y / box.size.height)
        sprite.bounds = CGRect(origin: .zero, size: box.size)
        sprite.position = CGPoint(x: box.centre.x, y: box.size.height - box.centre.y)
        sprite.contentsScale = scale
        show(film, at: 0)
        CATransaction.commit()
        return film
    }

    func show(_ film: ActFilm, at i: Int) {
        guard film.images.indices.contains(i) else { return }
        sprite.contents = film.images[i]
        sprite.transform = film.transforms[i]
    }

    private func rebuild() {
        sprite.removeAnimation(forKey: "act")
        guard let key, let window else { return }
        builtScale = window.backingScaleFactor
        let film = place(key, scale: builtScale)
        guard film.images.count > 1 else { return }
        func track(_ path: String, _ values: [Any]) -> CAKeyframeAnimation {
            let a = CAKeyframeAnimation(keyPath: path)
            a.values = values
            a.calculationMode = .discrete
            return a
        }
        let g = CAAnimationGroup()
        g.animations = [track("contents", film.images), track("transform", film.transforms.map { NSValue(caTransform3D: $0) })]
        g.duration = Double(film.images.count) / ActFilm.fps
        for a in g.animations ?? [] { a.duration = g.duration }
        g.repeatCount = key.repeats ? .infinity : 1
        g.fillMode = .both                     // holds the last frame until the app takes the act away
        g.isRemovedOnCompletion = false
        // A view rebuilt halfway (new outfit, other screen) carries on where the act was.
        g.beginTime = sprite.convertTime(CACurrentMediaTime(), from: nil) - max(Date().timeIntervalSince(key.since), 0)
        sprite.add(g, forKey: "act")
    }
}

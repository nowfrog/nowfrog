import QuartzCore
import UIKit
import NowfrogCore

/// One place under its scratch-off coating, exactly over its outline on screen (the globe's projected outline, or the
/// flat map's): a bitmap of the grey metallic coating, transparent outside the outline, erased where the coin passes.
/// Under it either nothing (the globe below already shows the place revealed) or `fill` (the flat map: the place's
/// green or flag). Coverage is counted with `AtlasScratchMask`; past `revealThreshold` the rest clears with a flourish.
@MainActor
final class AtlasScratchCard {
    var onRevealed: (() -> Void)?
    private(set) var revealed = false

    private weak var host: UIView?
    private let container = CALayer()
    private let revealLayer = CALayer()
    private let coatLayer = CALayer()
    private let coating: CGContext
    private var mask: AtlasScratchMask
    /// The outline in bitmap pixels, and its box in host points when made.
    private let shape: CGPath
    private let made: CGRect
    private let fx: AtlasScratchFX
    private let reduceMotion: Bool
    private var last: CGPoint?
    private var rng = SystemRandomNumberGenerator()

    /// `rings` in `host` points. nil when the place is too small or degenerate to draw.
    init?(rings: [[CGPoint]], host: UIView, fx: AtlasScratchFX, dark: Bool, reduceMotion: Bool, fill: CGImage? = nil) {
        let pts = rings.flatMap { $0 }
        guard pts.count >= 3, let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(),
              let y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max(), x1 - x0 >= 1, y1 - y0 >= 1 else { return nil }
        let box = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -2, dy: -2)
        // sharp on the screen, at most 1024 px on a side
        let scale = min(host.traitCollection.displayScale, 1024 / max(box.width, box.height))
        let w = max(8, Int((box.width * scale).rounded(.up))), h = max(8, Int((box.height * scale).rounded(.up)))
        let shape = CGMutablePath()
        let pxRings = rings.map { ring in
            ring.map { AtlasProjection.Pixel(x: Double(($0.x - box.minX) * scale), y: Double(($0.y - box.minY) * scale)) }
        }
        for ring in pxRings where ring.count >= 3 {
            shape.addLines(between: ring.map { CGPoint(x: $0.x, y: $0.y) })
            shape.closeSubpath()
        }
        guard let coating = Self.coatingContext(width: w, height: h, shape: shape, dark: dark) else { return nil }
        self.host = host
        self.coating = coating
        self.shape = shape
        self.fx = fx
        self.reduceMotion = reduceMotion
        made = box
        mask = AtlasScratchMask(rings: pxRings, resolution: 72)
        coating.setBlendMode(.clear)
        coating.setLineCap(.round)
        coating.setLineJoin(.round)
        if let fill { revealLayer.contents = fill }
        coatLayer.contents = coating.makeImage()
        container.addSublayer(revealLayer)
        container.addSublayer(coatLayer)
        host.layer.addSublayer(container)
        frame = box
        // the card drops on the place
        if !reduceMotion {
            let pop = CABasicAnimation(keyPath: "opacity")
            pop.fromValue = 0
            pop.toValue = 1
            pop.duration = 0.25
            container.add(pop, forKey: "in")
        }
    }

    /// The card's place in host points (the flat map moves it with the map).
    var frame: CGRect = .zero {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            container.frame = frame
            revealLayer.frame = container.bounds
            coatLayer.frame = container.bounds
            CATransaction.commit()
        }
    }

    /// The card where it was made, after the host moved `made` to `rect`.
    func place(_ rect: CGRect) { frame = rect }

    /// The box the outline had in host points when the card was made.
    var madeFrame: CGRect { made }

    var coverage: Double { mask.coverage }

    // MARK: scratching

    func begin(at p: CGPoint) {
        last = p
        scratch(to: p)
    }

    /// The coin moved to `p` (host points): the coating comes off along the way.
    func scratch(to p: CGPoint) {
        guard !revealed else { return }
        let from = last ?? p
        last = p
        fx.move(to: p, scratching: true)
        let a = pixel(from), b = pixel(p)
        let pointsPerPixel = Double(frame.width) / Double(max(coating.width, 1))
        let radius = 18 / max(pointsPerPixel, 1e-6)
        coating.setLineWidth(CGFloat(radius * 2))
        coating.beginPath()
        coating.move(to: CGPoint(x: a.x, y: a.y))
        coating.addLine(to: CGPoint(x: b.x, y: b.y))
        coating.strokePath()
        // a ragged edge, like a real coin
        for _ in 0..<2 {
            let ang = Double.random(in: 0..<(2 * .pi), using: &rng)
            let r = radius * Double.random(in: 0.8...1.15, using: &rng)
            let d = radius * Double.random(in: 0.15...0.35, using: &rng)
            coating.fillEllipse(in: CGRect(x: b.x + cos(ang) * r - d / 2, y: b.y + sin(ang) * r - d / 2, width: d, height: d))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coatLayer.contents = coating.makeImage()
        CATransaction.commit()
        mask.scratch(from: a, to: b, radius: radius)
        if mask.isRevealed { reveal() }
    }

    func end() {
        last = nil
        fx.lift()
    }

    private func pixel(_ p: CGPoint) -> AtlasProjection.Pixel {
        let sx = Double(coating.width) / Double(max(frame.width, 1)), sy = Double(coating.height) / Double(max(frame.height, 1))
        return AtlasProjection.Pixel(x: Double(p.x - frame.minX) * sx, y: Double(p.y - frame.minY) * sy)
    }

    /// The rest of the coating clears with a flourish (shimmer, confetti, a success tap).
    func reveal() {
        guard !revealed else { return }
        revealed = true
        fx.lift()
        if let onScreen = outlineOnHost() {
            fx.flourish(shape: onScreen, in: host?.layer ?? container, reduceMotion: reduceMotion)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0.3 : 0.45)
        coatLayer.opacity = 0
        CATransaction.commit()
        onRevealed?()
    }

    /// The outline in host points.
    func outlineOnHost() -> CGPath? {
        var t = CGAffineTransform(translationX: frame.minX, y: frame.minY)
            .scaledBy(x: frame.width / CGFloat(coating.width), y: frame.height / CGFloat(coating.height))
        return shape.copy(using: &t)
    }

    func remove(animated: Bool = true) {
        guard animated else {
            container.removeFromSuperlayer()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setCompletionBlock { [container] in container.removeFromSuperlayer() }
        container.opacity = 0
        CATransaction.commit()
    }

    /// The coating of one place: transparent outside its outline (pixels, y down), its edge slightly raised.
    static func coatingContext(width: Int, height: Int, shape: CGPath, dark: Bool) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        AtlasCoating.paint(ctx, clip: shape, bounds: CGRect(x: 0, y: 0, width: width, height: height), dark: dark,
                           grainSize: CGFloat(max(64, min(width, height) / 3)))
        // the edge drawn over the outline (covers the place's border below), slightly raised
        ctx.addPath(shape)
        ctx.setStrokeColor(CGColor(gray: dark ? 0.72 : 0.97, alpha: 0.7))
        ctx.setLineWidth(3)
        ctx.strokePath()
        return ctx
    }

    /// The place's fill (green or its flag) clipped to its outline, for a card over a map that shows it unexplored.
    static func fillImage(_ fill: AtlasPaint.Fill, rings: [[CGPoint]], flagRect: CGRect?, flags: [String: CGImage],
                          scale: CGFloat) -> CGImage? {
        let pts = rings.flatMap { $0 }
        guard let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(), let y0 = pts.map(\.y).min(),
              let y1 = pts.map(\.y).max() else { return nil }
        let box = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -2, dy: -2)
        let k = min(scale, 1024 / max(box.width, box.height, 1))
        let w = max(8, Int((box.width * k).rounded(.up))), h = max(8, Int((box.height * k).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: k, y: k)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        let path = CGMutablePath()
        for ring in rings where ring.count >= 3 {
            path.addLines(between: ring)
            path.closeSubpath()
        }
        ctx.addPath(path)
        ctx.clip(using: .evenOdd)
        switch fill {
        case .color(let c):
            ctx.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1))
            ctx.fill(box)
        case .flag(let iso2, _):
            if let img = flags[iso2], let r = flagRect {
                ctx.translateBy(x: r.minX, y: r.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
            } else {
                let c = AtlasPalette.visitedCountry(dark: false)
                ctx.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1))
                ctx.fill(box)
            }
        }
        return ctx.makeImage()
    }
}

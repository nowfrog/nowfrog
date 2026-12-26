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
    /// "Scratch me" with a coin, over the coating until the first stroke.
    private let hint = CALayer()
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
        let screen = host.traitCollection.displayScale > 0 ? host.traitCollection.displayScale : 2
        let scale = min(screen, 1024 / max(box.width, box.height))
        let w = max(8, Int((box.width * scale).rounded(.up))), h = max(8, Int((box.height * scale).rounded(.up)))
        let shape = CGMutablePath()
        let pxRings = rings.map { ring in
            ring.map { AtlasProjection.Pixel(x: Double(($0.x - box.minX) * scale), y: Double(($0.y - box.minY) * scale)) }
        }
        for ring in pxRings where ring.count >= 3 {
            shape.addLines(between: ring.map { CGPoint(x: $0.x, y: $0.y) })
            shape.closeSubpath()
        }
        guard let coating = Self.coatingContext(width: w, height: h, shape: shape, dark: dark, scale: scale) else { return nil }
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
        if let image = Self.hintImage(dark: dark, scale: screen) {
            hint.contents = image
            hint.contentsScale = screen
            hint.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / hint.contentsScale,
                                 height: CGFloat(image.height) / hint.contentsScale)
            container.addSublayer(hint)
        }
        host.layer.addSublayer(container)
        // (a property set in its own class's initializer does not run its didSet: lay the layers out by hand, else
        // the card stays a zero-size layer until something moves it, the coating invisible)
        frame = box
        layout()
        if !reduceMotion {
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.94
            pulse.toValue = 1.05
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            hint.add(pulse, forKey: "pulse")
        }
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
        didSet { layout() }
    }

    private func layout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = frame
        revealLayer.frame = container.bounds
        coatLayer.frame = container.bounds
        // on the place, or just above it when it is smaller than the hint
        let b = container.bounds
        let fits = b.width > hint.bounds.width * 1.1 && b.height > hint.bounds.height * 1.6
        hint.position = fits ? CGPoint(x: b.midX, y: b.midY) : CGPoint(x: b.midX, y: -hint.bounds.height * 0.7)
        CATransaction.commit()
    }

    /// The card where it was made, after the host moved `made` to `rect`.
    func place(_ rect: CGRect) { frame = rect }

    /// The box the outline had in host points when the card was made.
    var madeFrame: CGRect { made }

    var coverage: Double { mask.coverage }

    // MARK: scratching

    func begin(at p: CGPoint) {
        last = p
        hideHint()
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

    private func hideHint() {
        guard hint.opacity > 0 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        hint.opacity = 0
        CATransaction.commit()
    }

    /// The capsule over a coating waiting for the coin: the €2 coin and "Scratch me".
    static func hintImage(dark: Bool, scale: CGFloat) -> CGImage? {
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let rounded = font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 15) } ?? font
        let text = NSAttributedString(string: "Scratch me", attributes: [
            .font: rounded, .foregroundColor: UIColor(white: dark ? 0.98 : 0.12, alpha: 1),
        ])
        let ts = text.size()
        let coin = AtlasScratchFX.coinImage(diameter: 24)
        let size = CGSize(width: ts.width + 24 + 8 + 26, height: 34)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let capsule = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1),
                                       cornerRadius: size.height / 2)
            (dark ? UIColor(white: 0.1, alpha: 0.72) : UIColor(white: 1, alpha: 0.82)).setFill()
            capsule.fill()
            UIColor(white: dark ? 1 : 0, alpha: 0.12).setStroke()
            capsule.lineWidth = 1
            capsule.stroke()
            coin.draw(in: CGRect(x: 6, y: 5, width: 24, height: 24))
            text.draw(at: CGPoint(x: 6 + 24 + 8, y: (size.height - ts.height) / 2))
        }.cgImage
    }

    private func pixel(_ p: CGPoint) -> AtlasProjection.Pixel {
        let sx = Double(coating.width) / Double(max(frame.width, 1)), sy = Double(coating.height) / Double(max(frame.height, 1))
        return AtlasProjection.Pixel(x: Double(p.x - frame.minX) * sx, y: Double(p.y - frame.minY) * sy)
    }

    /// The rest of the coating clears with a flourish (shimmer, confetti, a success tap).
    func reveal() {
        guard !revealed else { return }
        revealed = true
        hideHint()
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

    /// The coating of one place: transparent outside its outline (pixels, y down), its edge raised.
    static func coatingContext(width: Int, height: Int, shape: CGPath, dark: Bool, scale: CGFloat = 2) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        // the grain about 90 points across on screen, whatever the place's size
        AtlasCoating.paint(ctx, clip: shape, bounds: CGRect(x: 0, y: 0, width: width, height: height), dark: dark,
                           grainSize: max(48, 90 * scale))
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip(using: .evenOdd)
        AtlasCoating.drawEdge(ctx, path: shape, dark: dark, width: max(2, 2.2 * scale))
        ctx.restoreGState()
        return ctx
    }

    /// The place's green clipped to its outline (`alpha` < 1 over Apple Maps, so the map shows through), for a card
    /// over a map that shows it unexplored. `rings` in points.
    static func fillImage(_ color: AtlasPalette.RGB, alpha: CGFloat, rings: [[CGPoint]], scale: CGFloat) -> CGImage? {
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
        ctx.setFillColor(CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: alpha))
        ctx.fillPath(using: .evenOdd)
        return ctx.makeImage()
    }
}

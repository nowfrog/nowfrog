import AVFoundation
import CoreGraphics
import QuartzCore
import UIKit
import os
import NowfrogCore

/// A CGImage handed between threads (immutable once made).
struct AtlasImage: @unchecked Sendable {
    let cg: CGImage
}

/// The scratch-card ("gratta e vinci") look of unexplored land: a metallic silver-grey foil, finely brushed and lightly
/// speckled, clearly lighter and shinier than the map around it (v2's coating was the land's own grey, so there was
/// nothing to see: "non c'è la patina"). Drawn by the scratch cards and the world map's coating alike.
///
/// v4: the foil is nearly even. v3 laid bold diagonal bands (near-white, then dark) and a bright diagonal sheen across
/// it: on the phone a light band read as coating already scratched away, "a diagonal band unrelated to the finger";
/// and a card's bands never lined up with the map's around it.
enum AtlasCoating {
    /// 128 × 128 grey brushed-metal grain (mid grey = no change when drawn with the overlay blend), the same every launch.
    static let grain: AtlasImage? = makeGrain()
    /// 96 × 96 sparse bright speckles (metal flakes in the foil), for the screen blend.
    static let speckles: AtlasImage? = makeSpeckles()

    /// The foil's tones, light to dark.
    static func tones(dark: Bool) -> (hi: AtlasPalette.RGB, mid: AtlasPalette.RGB, lo: AtlasPalette.RGB) {
        dark ? (AtlasPalette.RGB(hex: 0xC9CED6), AtlasPalette.RGB(hex: 0x959BA4), AtlasPalette.RGB(hex: 0x666C75))
            : (AtlasPalette.RGB(hex: 0xF1F2F4), AtlasPalette.RGB(hex: 0xB4B9C1), AtlasPalette.RGB(hex: 0x878D96))
    }

    /// The foil's middle tone (flakes, dust).
    static func base(dark: Bool) -> AtlasPalette.RGB { tones(dark: dark).mid }

    /// Fills `clip` (even-odd) with the coating over `bounds`: a banded foil gradient across `sheen` (default `bounds`;
    /// the same rectangle for every piece of one place, so tiles and cards match), the brushed grain and speckles tiled
    /// every `grainSize` units, then a soft highlight band.
    static func paint(_ ctx: CGContext, clip: CGPath, bounds: CGRect, dark: Bool, grainSize: CGFloat,
                      sheen: CGRect? = nil, alpha: CGFloat = 1) {
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip(using: .evenOdd)
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let t = tones(dark: dark)
        let across = sheen ?? bounds
        let c = { (x: AtlasPalette.RGB) in CGColor(srgbRed: x.r, green: x.g, blue: x.b, alpha: 1) }
        // a gentle swell of light, never a band that could pass for bare map
        let hi = t.mid.mixed(with: t.hi, 0.28), lo = t.mid.mixed(with: t.lo, 0.22)
        let colors = [c(t.mid), c(hi), c(t.mid), c(lo), c(t.mid)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors,
                              locations: [0, 0.25, 0.5, 0.75, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: across.minX, y: across.minY),
                                   end: CGPoint(x: across.maxX, y: across.maxY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            ctx.setFillColor(c(t.mid))
            ctx.fill(bounds)
        }
        if grainSize > 0 {
            let tile = CGRect(x: across.minX, y: across.minY, width: grainSize, height: grainSize)
            if let grain {
                ctx.saveGState()
                ctx.setBlendMode(.overlay)
                ctx.setAlpha(dark ? 0.6 : 0.75)
                ctx.draw(grain.cg, in: tile, byTiling: true)
                ctx.restoreGState()
            }
            if let speckles {
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                ctx.setAlpha(dark ? 0.35 : 0.5)
                ctx.draw(speckles.cg, in: CGRect(x: tile.minX, y: tile.minY, width: grainSize * 0.75,
                                                 height: grainSize * 0.75), byTiling: true)
                ctx.restoreGState()
            }
        }
        drawSheen(ctx, bounds: across, dark: dark)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// A faint, wide glow of light, like a lamp on foil (no sharp band).
    static func drawSheen(_ ctx: CGContext, bounds: CGRect, dark: Bool) {
        let a: CGFloat = dark ? 0.05 : 0.09
        let colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: a), CGColor(gray: 1, alpha: 0),
                      CGColor(gray: 1, alpha: a * 0.45), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors,
                                 locations: [0, 0.35, 0.6, 0.8, 1]) else { return }
        ctx.saveGState()
        ctx.setBlendMode(.screen)
        ctx.drawLinearGradient(g, start: CGPoint(x: bounds.minX, y: bounds.maxY), end: CGPoint(x: bounds.maxX, y: bounds.minY),
                               options: [])
        ctx.restoreGState()
    }

    /// A raised edge along `path`: a light line and a darker one just inside, so the foil reads as lying on the map.
    static func drawEdge(_ ctx: CGContext, path: CGPath, dark: Bool, width: CGFloat) {
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0.15, alpha: dark ? 0.55 : 0.35))
        ctx.setLineWidth(width * 1.6)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: dark ? 0.55 : 0.85))
        ctx.setLineWidth(width * 0.7)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func random(_ seed: UInt64) -> () -> Double {
        var rng = seed
        return {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53)
        }
    }

    private static func grayImage(_ px: [UInt8], _ n: Int) -> AtlasImage? {
        guard let space = CGColorSpace(name: CGColorSpace.linearGray) ?? Optional(CGColorSpaceCreateDeviceGray()),
              let provider = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                                decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return AtlasImage(cg: img)
    }

    private static func makeGrain() -> AtlasImage? {
        let n = 128
        let next = random(0x5EED_A71A5)
        var raw = [Double](repeating: 0, count: n * n)
        for i in raw.indices { raw[i] = next() }
        // brushed: averaged along x (wrapping, so the tile repeats seamlessly), plus a little fine grain
        var px = [UInt8](repeating: 128, count: n * n)
        let r = 7
        for y in 0..<n {
            for x in 0..<n {
                var s = 0.0
                for k in -r...r { s += raw[y * n + (x + k + n) % n] }
                let streak = s / Double(2 * r + 1) - 0.5
                let fine = raw[((y * 7) % n) * n + (x * 3 + y) % n] - 0.5
                let v = 0.5 + streak * 2.4 + fine * 0.22
                px[y * n + x] = UInt8(max(0, min(255, v * 255)))
            }
        }
        return grayImage(px, n)
    }

    private static func makeSpeckles() -> AtlasImage? {
        let n = 96
        let next = random(0xF0_11_5EED)
        var px = [UInt8](repeating: 0, count: n * n)
        for _ in 0..<70 {
            let x = Int(next() * Double(n)), y = Int(next() * Double(n))
            let v = UInt8(120 + next() * 135)
            px[y * n + x] = v
            // some flakes catch the light over two pixels
            if next() < 0.35 { px[y * n + (x + 1) % n] = v / 2 }
        }
        return grayImage(px, n)
    }
}

// MARK: - Coin, particles, sound, haptics

/// Everything that happens while a coin scratches besides the flakes (they belong to the card, clipped to its place):
/// the coin itself, following the finger, a light scratching sound and haptic ticks; then the flourish when a place is
/// revealed. Shared by Scratch mode and the reveal.
@MainActor
final class AtlasScratchFX {
    let coin = UIImageView()
    private weak var host: UIView?
    private let sound = AtlasScratchSound()
    private let impact = UIImpactFeedbackGenerator(style: .light)
    private let success = UINotificationFeedbackGenerator()
    private var travelled: CGFloat = 0
    private var lastPoint: CGPoint?
    private var lastTime: CFTimeInterval = 0
    private var idle: Task<Void, Never>?
    private var tilt: CGFloat = 0
    private var roll: CGFloat = 0
    var dark = false

    static let coinSize: CGFloat = 58

    init() {
        coin.image = Self.coinImage(diameter: Self.coinSize)
        coin.bounds = CGRect(x: 0, y: 0, width: Self.coinSize, height: Self.coinSize)
        coin.isUserInteractionEnabled = false
        coin.alpha = 0
        coin.layer.shadowColor = UIColor.black.cgColor
        coin.layer.shadowOpacity = 0.28
        coin.layer.shadowRadius = 5
        coin.layer.shadowOffset = CGSize(width: 0, height: 3)
    }

    func attach(to view: UIView) {
        host = view
        view.addSubview(coin)
        impact.prepare()
    }

    func detach() {
        idle?.cancel()
        sound.stop()
        coin.removeFromSuperview()
        clearTransient()
    }

    /// The coin's speed of the last move, 0…1 (the card's flakes follow it).
    private(set) var speed: CGFloat = 0

    /// The coin at `p` (host coordinates); `scratching` when it is pressed on the coating (sound, ticks).
    func move(to p: CGPoint, scratching: Bool) {
        let now = CACurrentMediaTime()
        let d = lastPoint.map { hypot(p.x - $0.x, p.y - $0.y) } ?? 0
        let dt = max(1.0 / 120, now - lastTime)
        let speed = min(1, d / CGFloat(dt) / 900) // points per second → 0...1
        self.speed = speed
        let vx = lastPoint.map { (p.x - $0.x) / CGFloat(dt) } ?? 0
        lastPoint = p
        lastTime = now
        // the coin leans into the motion (a little, eased) and rolls a touch with the distance travelled
        let lean = max(-0.42, min(0.42, vx / 1400))
        tilt += (lean - tilt) * 0.3
        roll += (vx >= 0 ? 1 : -1) * d * 0.0025
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // the coin's edge under the finger, its face just above it, so the scratch stays visible
        coin.center = CGPoint(x: p.x + 6, y: p.y - 24)
        coin.transform = CGAffineTransform(rotationAngle: tilt + roll + CGFloat(sin(now * 2.6) * 0.04))
        CATransaction.commit()
        if coin.alpha < 1 { UIView.animate(withDuration: 0.12) { self.coin.alpha = 1 } }
        guard scratching else { sound.set(intensity: 0); return }
        sound.set(intensity: Float(0.25 + speed * 0.75))
        travelled += d
        if travelled > 26 {
            impact.impactOccurred(intensity: 0.3 + speed * 0.6)
            travelled = 0
        }
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            self?.speed = 0
            self?.sound.set(intensity: 0)
        }
    }

    /// The coin lifted (finger up, stroke done).
    func lift() {
        lastPoint = nil
        speed = 0
        sound.set(intensity: 0)
        UIView.animate(withDuration: 0.2) { self.coin.alpha = 0 }
    }

    /// The rest of the coating clears: a shimmer sweeps the place and light confetti pops (a crossfade only with
    /// Reduce Motion). `shape` is the place's outline in `layer` coordinates.
    func flourish(shape: CGPath, in layer: CALayer, reduceMotion: Bool) {
        success.notificationOccurred(.success)
        guard !reduceMotion else { return }
        let bounds = shape.boundingBoxOfPath
        let shimmer = CAGradientLayer()
        shimmer.frame = bounds.insetBy(dx: -bounds.width * 0.1, dy: -bounds.height * 0.1)
        shimmer.startPoint = CGPoint(x: 0, y: 0.2)
        shimmer.endPoint = CGPoint(x: 1, y: 0.8)
        shimmer.colors = [UIColor.white.withAlphaComponent(0).cgColor, UIColor.white.withAlphaComponent(0.75).cgColor,
                          UIColor.white.withAlphaComponent(0).cgColor]
        shimmer.locations = [-0.6, -0.3, 0]
        let mask = CAShapeLayer()
        var t = CGAffineTransform(translationX: -shimmer.frame.minX, y: -shimmer.frame.minY)
        mask.path = shape.copy(using: &t)
        mask.fillRule = .evenOdd
        shimmer.mask = mask
        layer.addSublayer(shimmer)
        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.6, -0.3, 0]
        sweep.toValue = [1, 1.3, 1.6]
        sweep.duration = 0.7
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sweep.isRemovedOnCompletion = false
        sweep.fillMode = .forwards
        shimmer.add(sweep, forKey: "sweep")

        let confetti = CAEmitterLayer()
        confetti.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        confetti.emitterShape = .rectangle
        confetti.emitterSize = CGSize(width: min(bounds.width, 220), height: min(bounds.height, 160))
        confetti.renderMode = .unordered
        confetti.emitterCells = Self.confettiCells()
        layer.addSublayer(confetti)
        confetti.beginTime = CACurrentMediaTime()
        transient += [shimmer, confetti]
        // the layers themselves are held here, not this object: they go even if the scratch ended meanwhile (v3 left
        // them on the map when the reveal finished first, its confetti squares drawn over the map)
        let layers = [shimmer, confetti]
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            confetti.birthRate = 0
            try? await Task.sleep(for: .milliseconds(1700))
            layers.forEach { $0.removeFromSuperlayer() }
        }
    }

    /// Shimmer and confetti layers of the last flourishes.
    private var transient: [CALayer] = []

    private func clearTransient() {
        transient.forEach { $0.removeFromSuperlayer() }
        transient = []
    }

    // MARK: drawing

    /// A generic, stylised €2 coin seen from above, drawn here (no image of a real coin): bimetal, a gold-coloured
    /// outer ring with a reeded edge around a silver centre; on the centre a large "2", and to its right six lines
    /// with a star at each end (the twelve stars of the common side); a soft highlight from the top left.
    static func coinImage(diameter d: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { r in
            let ctx = r.cgContext
            let c = CGPoint(x: d / 2, y: d / 2)
            let R = d / 2 - 1
            let inner = R * 0.72
            let space = CGColorSpace(name: CGColorSpace.sRGB)
            func disc(_ radius: CGFloat, _ colors: [UIColor], _ locations: [CGFloat]) {
                guard let g = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray, locations: locations)
                else { return }
                ctx.saveGState()
                ctx.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
                ctx.clip()
                ctx.drawLinearGradient(g, start: CGPoint(x: c.x - radius, y: c.y - radius),
                                       end: CGPoint(x: c.x + radius, y: c.y + radius), options: [])
                ctx.restoreGState()
            }
            // outer ring: gold-coloured
            disc(R, [UIColor(red: 0.99, green: 0.90, blue: 0.58, alpha: 1), UIColor(red: 0.86, green: 0.69, blue: 0.29, alpha: 1),
                     UIColor(red: 0.95, green: 0.82, blue: 0.45, alpha: 1), UIColor(red: 0.58, green: 0.43, blue: 0.13, alpha: 1)],
                 [0, 0.45, 0.6, 1])
            // reeded edge
            ctx.setStrokeColor(UIColor(red: 0.48, green: 0.35, blue: 0.1, alpha: 0.6).cgColor)
            ctx.setLineWidth(max(0.6, d / 90))
            for i in 0..<72 {
                let a = Double(i) / 72 * 2 * .pi
                ctx.move(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R))
                ctx.addLine(to: CGPoint(x: c.x + cos(a) * (R - d * 0.045), y: c.y + sin(a) * (R - d * 0.045)))
            }
            ctx.strokePath()
            // a raised rim inside the edge
            ctx.setStrokeColor(UIColor(red: 1, green: 0.95, blue: 0.75, alpha: 0.8).cgColor)
            ctx.setLineWidth(max(0.7, d / 70))
            ctx.strokeEllipse(in: CGRect(x: c.x - R * 0.9, y: c.y - R * 0.9, width: R * 1.8, height: R * 1.8))
            // silver centre
            disc(inner, [UIColor(white: 0.97, alpha: 1), UIColor(red: 0.76, green: 0.78, blue: 0.81, alpha: 1),
                         UIColor(white: 0.92, alpha: 1), UIColor(red: 0.52, green: 0.55, blue: 0.6, alpha: 1)],
                 [0, 0.45, 0.62, 1])
            ctx.setStrokeColor(UIColor(red: 0.42, green: 0.36, blue: 0.22, alpha: 0.75).cgColor)
            ctx.setLineWidth(max(0.8, d / 60))
            ctx.strokeEllipse(in: CGRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2))
            // six lines with a star at each end, to the right of the "2"
            let lineColor = UIColor(red: 0.38, green: 0.4, blue: 0.45, alpha: 0.75)
            for k in 0..<6 {
                let y = c.y - inner * 0.62 + CGFloat(k) * inner * 0.25
                let x0 = c.x + inner * 0.05, x1 = c.x + inner * 0.72
                ctx.setStrokeColor(lineColor.cgColor)
                ctx.setLineWidth(max(0.5, d / 140))
                ctx.move(to: CGPoint(x: x0 + d * 0.035, y: y))
                ctx.addLine(to: CGPoint(x: x1 - d * 0.035, y: y))
                ctx.strokePath()
                for x in [x0, x1] { star(ctx, center: CGPoint(x: x, y: y), radius: d * 0.032, color: lineColor) }
            }
            // the "2", embossed: a light edge up-left, the face, a darker edge down-right
            let font = UIFont.systemFont(ofSize: d * 0.5, weight: .heavy)
            let rounded = font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: d * 0.5) } ?? font
            let two = NSAttributedString(string: "2", attributes: [.font: rounded])
            let size = two.size()
            let origin = CGPoint(x: c.x - inner * 0.62 - size.width * 0.18, y: c.y - size.height / 2)
            for (dx, color) in [(-0.8, UIColor(white: 1, alpha: 0.8)), (0.9, UIColor(white: 0.25, alpha: 0.55)),
                                (0, UIColor(red: 0.62, green: 0.65, blue: 0.7, alpha: 1))] {
                NSAttributedString(string: "2", attributes: [.font: rounded, .foregroundColor: color])
                    .draw(at: CGPoint(x: origin.x + dx, y: origin.y + dx))
            }
            // "EURO", small, under the lines
            let euro = NSAttributedString(string: "EURO", attributes: [
                .font: UIFont.systemFont(ofSize: max(4, d * 0.075), weight: .bold),
                .foregroundColor: UIColor(white: 0.3, alpha: 0.7), .kern: d * 0.01,
            ])
            let es = euro.size()
            euro.draw(at: CGPoint(x: c.x + inner * 0.38 - es.width / 2, y: c.y + inner * 0.86 - es.height))
            // highlight
            ctx.setFillColor(UIColor(white: 1, alpha: 0.28).cgColor)
            ctx.fillEllipse(in: CGRect(x: d * 0.2, y: d * 0.12, width: d * 0.34, height: d * 0.15))
        }
    }

    /// A five-pointed star.
    private static func star(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: UIColor) {
        let p = CGMutablePath()
        for i in 0..<10 {
            let a = -Double.pi / 2 + Double(i) * .pi / 5
            let r = i % 2 == 0 ? radius : radius * 0.42
            let pt = CGPoint(x: center.x + CGFloat(cos(a)) * r, y: center.y + CGFloat(sin(a)) * r)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        ctx.setFillColor(color.cgColor)
        ctx.addPath(p)
        ctx.fillPath()
    }

    private static func flake(_ size: CGSize, color: UIColor) -> CGImage? {
        UIGraphicsImageRenderer(size: size).image { r in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 0, y: size.height * 0.4))
            p.addLine(to: CGPoint(x: size.width * 0.6, y: 0))
            p.addLine(to: CGPoint(x: size.width, y: size.height * 0.55))
            p.addLine(to: CGPoint(x: size.width * 0.35, y: size.height))
            p.close()
            color.setFill()
            p.fill()
            r.cgContext.setFillColor(UIColor(white: 1, alpha: 0.35).cgColor)
            r.cgContext.fill(CGRect(x: size.width * 0.3, y: size.height * 0.3, width: size.width * 0.3, height: 1))
        }.cgImage
    }

    private static func dot(_ d: CGFloat) -> CGImage? {
        UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { _ in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: d, height: d)).fill()
        }.cgImage
    }

    static func dustCells(dark: Bool) -> [CAEmitterCell] {
        let g = AtlasCoating.base(dark: dark)
        let grey = UIColor(red: g.r, green: g.g, blue: g.b, alpha: 1)
        let flakes = CAEmitterCell()
        flakes.contents = flake(CGSize(width: 7, height: 6), color: grey)
        flakes.birthRate = 70
        flakes.lifetime = 0.6
        flakes.lifetimeRange = 0
        flakes.velocity = 60
        flakes.velocityRange = 40
        flakes.emissionLongitude = .pi / 2
        flakes.emissionRange = .pi * 0.9
        flakes.yAcceleration = 160
        flakes.spin = 0
        flakes.spinRange = 9
        flakes.scale = 0.75
        flakes.scaleRange = 0.4
        flakes.alphaSpeed = -1 / 0.6  // gone, not just dimmer, when it dies
        let dust = CAEmitterCell()
        dust.contents = dot(4)
        dust.color = grey.withAlphaComponent(0.4).cgColor
        dust.birthRate = 45
        dust.lifetime = 0.8
        dust.lifetimeRange = 0
        dust.velocity = 26
        dust.velocityRange = 20
        dust.emissionRange = .pi * 2
        dust.yAcceleration = 50
        dust.scale = 0.5
        dust.scaleRange = 0.35
        dust.scaleSpeed = 0.5
        dust.alphaSpeed = -1 / 0.8
        return [flakes, dust]
    }

    static func confettiCells() -> [CAEmitterCell] {
        let colors: [UIColor] = [UIColor(red: 0.66, green: 0.86, blue: 0.63, alpha: 1), UIColor(red: 0.12, green: 0.48, blue: 0.2, alpha: 1),
                                 UIColor(red: 0.95, green: 0.8, blue: 0.4, alpha: 1), .white]
        return colors.map { c in
            let cell = CAEmitterCell()
            cell.contents = UIGraphicsImageRenderer(size: CGSize(width: 6, height: 3)).image { _ in
                c.setFill()
                UIRectFill(CGRect(x: 0, y: 0, width: 6, height: 3))
            }.cgImage
            cell.birthRate = 45
            cell.lifetime = 1.4
            cell.lifetimeRange = 0
            cell.velocity = 210
            cell.velocityRange = 90
            cell.emissionLongitude = -.pi / 2
            cell.emissionRange = .pi * 0.8
            cell.yAcceleration = 320
            cell.spin = 3
            cell.spinRange = 8
            cell.scale = 0.9
            cell.scaleRange = 0.4
            cell.alphaSpeed = -1 / 1.4
            return cell
        }
    }
}

/// A light scratching sound: band-passed noise with crackle, as loud as the coin is fast. Played only when the phone
/// honours the silent switch for it (the app's audio session is ambient / solo ambient and no other app asks for
/// silence); it never changes the session (the music player owns it).
final class AtlasScratchSound: @unchecked Sendable {
    private struct State {
        var target: Float = 0
        var level: Float = 0
        var seed: UInt32 = 0x1234_5678
        var low: Float = 0
        var high: Float = 0
        var prev: Float = 0
    }

    private let engine = AVAudioEngine()
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var node: AVAudioSourceNode?
    private var running = false

    func set(intensity: Float) {
        state.withLock { $0.target = max(0, min(1, intensity)) }
        if intensity > 0 { start() }
    }

    private static var allowed: Bool {
        let s = AVAudioSession.sharedInstance()
        return (s.category == .ambient || s.category == .soloAmbient) && !s.secondaryAudioShouldBeSilencedHint
    }

    private func start() {
        guard !running, Self.allowed else { return }
        if node == nil {
            let n = Self.makeNode(state)
            engine.attach(n)
            engine.connect(n, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            engine.mainMixerNode.outputVolume = 0.35
            node = n
        }
        do {
            try engine.start()
            running = true
        } catch {
            running = false
        }
    }

    func stop() {
        guard running else { return }
        engine.stop()
        running = false
    }

    /// The render block runs on the audio thread: made outside any actor.
    private nonisolated static func makeNode(_ state: OSAllocatedUnfairLock<State>) -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            var s = state.withLock { $0 }
            let n = Int(frameCount)
            for buffer in abl {
                guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                var st = s
                for i in 0..<n {
                    st.level += (st.target - st.level) * 0.0015
                    st.seed = st.seed &* 1_664_525 &+ 1_013_904_223
                    let white = Float(Int32(bitPattern: st.seed)) / Float(Int32.max)
                    // band-pass: one-pole high-pass (~900 Hz) then low-pass (~5 kHz): a dry, papery hiss
                    st.high = 0.88 * (st.high + white - st.prev)
                    st.prev = white
                    st.low += (st.high - st.low) * 0.5
                    let crackle: Float = (st.seed & 0x3FF) < UInt32(6 * st.level * st.level) ? white * 2.2 : 0
                    out[i] = (st.low * 0.55 + crackle) * st.level * st.level
                }
                s = st
            }
            let done = s
            state.withLock {
                $0 = State(target: $0.target, level: done.level, seed: done.seed, low: done.low, high: done.high,
                           prev: done.prev)
            }
            return noErr
        }
    }
}

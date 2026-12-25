import SwiftUI
import UIKit

/// The sky the globe floats in, drawn on the phone (no image assets): a navy-to-black gradient, a faint Milky Way band
/// and seeded stars of varied size and brightness (the same sky every launch), a few of them twinkling slowly. The
/// stars drift a little as the globe turns (parallax: `follow(lon:lat:)`, far stars less than near ones). Reduce
/// Motion: no twinkle.
final class AtlasStarfieldView: UIView {
    private let gradient = CAGradientLayer()
    private let glow = CAGradientLayer()
    /// Two depths of stars, each a horizontally tileable image repeated twice side by side.
    private let far = CAReplicatorLayer()
    private let near = CAReplicatorLayer()
    private let farTile = CALayer()
    private let nearTile = CALayer()
    private let twinkles = CALayer()
    private var madeFor: CGSize = .zero
    private var lon = 0.0
    private var lastLon = 0.0
    private var lat = 0.0
    var reduceMotion = false {
        didSet { if reduceMotion != oldValue { makeTwinkles() } }
    }

    /// Extra height above and below for the vertical drift.
    private static let margin: CGFloat = 60

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .black
        gradient.type = .radial
        gradient.colors = [UIColor(red: 0.07, green: 0.11, blue: 0.24, alpha: 1).cgColor,
                           UIColor(red: 0.03, green: 0.05, blue: 0.12, alpha: 1).cgColor,
                           UIColor(red: 0.005, green: 0.008, blue: 0.02, alpha: 1).cgColor]
        gradient.locations = [0, 0.55, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.42)
        gradient.endPoint = CGPoint(x: 1.25, y: 1.15)
        layer.addSublayer(gradient)
        for (rep, tile) in [(far, farTile), (near, nearTile)] {
            rep.instanceCount = 2
            rep.addSublayer(tile)
            layer.addSublayer(rep)
        }
        // a soft light behind the globe: the atmosphere's rim reads against it
        glow.type = .radial
        glow.colors = [UIColor(red: 0.35, green: 0.55, blue: 1, alpha: 0.16).cgColor, UIColor.clear.cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glow)
        layer.addSublayer(twinkles)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        twinkles.frame = bounds
        let side = min(bounds.width, bounds.height) * 1.25
        glow.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        CATransaction.commit()
        let size = bounds.size
        guard size.width > 10, size.height > 10, size != madeFor else { return }
        madeFor = size
        let tile = CGSize(width: size.width * 1.25, height: size.height + 2 * Self.margin)
        farTile.contents = Self.stars(size: tile, seed: 0xA71A5, count: Int(tile.width * tile.height / 900),
                                      bright: 0.55, milkyWay: true)
        nearTile.contents = Self.stars(size: tile, seed: 0x57A25, count: Int(tile.width * tile.height / 5200),
                                       bright: 1, milkyWay: false)
        for (rep, t) in [(far, farTile), (near, nearTile)] {
            t.frame = CGRect(origin: .zero, size: tile)
            rep.frame = CGRect(x: 0, y: -Self.margin, width: tile.width * 2, height: tile.height)
            rep.instanceTransform = CATransform3DMakeTranslation(tile.width, 0, 0)
        }
        makeTwinkles()
        follow(lon: lastLon, lat: lat)
    }

    /// The globe turned to (lon, lat): the sky drifts the other way, a little (near stars twice as much as far ones).
    func follow(lon: Double, lat: Double) {
        // unwrapped: no jump when the globe turns past the antimeridian
        var d = lon - lastLon
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        lastLon = lon
        self.lon += d
        self.lat = lat
        let lon = self.lon
        let tileWidth = Double(farTile.bounds.width)
        guard tileWidth > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (rep, k) in [(far, 0.35), (near, 0.7)] {
            var x = (-lon * k).truncatingRemainder(dividingBy: tileWidth)
            if x > 0 { x -= tileWidth }
            let y = max(-Double(Self.margin), min(Double(Self.margin), lat * k))
            rep.position = CGPoint(x: x + Double(rep.bounds.width) / 2, y: Double(bounds.midY) + y)
        }
        CATransaction.commit()
    }

    /// A few brighter stars that breathe slowly (none with Reduce Motion).
    private func makeTwinkles() {
        twinkles.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard !reduceMotion, bounds.width > 10 else { return }
        var rng = AtlasSeededRandom(seed: 0x7A1)
        for _ in 0..<36 {
            let d = CGFloat(1.2 + rng.unit() * 1.8)
            let star = CALayer()
            star.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            star.cornerRadius = d / 2
            star.position = CGPoint(x: rng.unit() * Double(bounds.width), y: rng.unit() * Double(bounds.height))
            let warm = rng.unit()
            star.backgroundColor = UIColor(red: 0.9 + warm * 0.1, green: 0.92, blue: 1 - warm * 0.12, alpha: 1).cgColor
            star.shadowColor = UIColor.white.cgColor
            star.shadowRadius = d
            star.shadowOpacity = 0.6
            star.shadowOffset = .zero
            let low = Float(0.2 + rng.unit() * 0.2)
            star.opacity = low
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = low
            a.toValue = Float(0.75 + rng.unit() * 0.25)
            a.duration = 2.5 + rng.unit() * 4
            a.beginTime = CACurrentMediaTime() + rng.unit() * 4
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            star.add(a, forKey: "twinkle")
            twinkles.addSublayer(star)
        }
    }

    /// The sky as one still image (previews and tests): the gradient, both layers of stars, no twinkle.
    static func still(size: CGSize) -> UIImage {
        let far = stars(size: size, seed: 0xA71A5, count: Int(size.width * size.height / 900), bright: 0.55, milkyWay: true)
        let near = stars(size: size, seed: 0x57A25, count: Int(size.width * size.height / 5200), bright: 1, milkyWay: false)
        return UIGraphicsImageRenderer(size: size).image { r in
            let ctx = r.cgContext
            let colors = [UIColor(red: 0.07, green: 0.11, blue: 0.24, alpha: 1).cgColor,
                          UIColor(red: 0.03, green: 0.05, blue: 0.12, alpha: 1).cgColor,
                          UIColor(red: 0.005, green: 0.008, blue: 0.02, alpha: 1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.55, 1]) {
                let c = CGPoint(x: size.width / 2, y: size.height * 0.42)
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c,
                                       endRadius: hypot(size.width, size.height) * 0.6, options: [.drawsAfterEndLocation])
            }
            // CGImage rows are top-down; UIKit's context is too, but CGContext.draw flips: draw through UIImage
            for img in [far, near].compactMap({ $0 }) { UIImage(cgImage: img, scale: 2, orientation: .up).draw(in: CGRect(origin: .zero, size: size)) }
        }
    }

    /// Stars on a transparent tile that repeats seamlessly sideways (a star near an edge is drawn on both).
    private static func stars(size: CGSize, seed: UInt64, count: Int, bright: Double, milkyWay: Bool) -> CGImage? {
        let scale: CGFloat = 2
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        var rng = AtlasSeededRandom(seed: seed)
        let W = Double(size.width), H = Double(size.height)
        // the Milky Way: a faint diagonal haze, denser with tiny stars
        let band = { (x: Double) -> Double in H * 0.62 - (x / W) * H * 0.28 + sin(x / W * 2 * .pi) * H * 0.04 }
        if milkyWay {
            for _ in 0..<160 {
                let x = rng.unit() * W
                let y = band(x) + (rng.unit() - 0.5) * H * 0.12
                let r = 18 + rng.unit() * 46
                let a = 0.012 + rng.unit() * 0.02
                for dx in [-W, 0, W] {
                    let c = CGPoint(x: x + dx, y: y)
                    guard let g = CGGradient(colorsSpace: space, colors: [
                        CGColor(srgbRed: 0.75, green: 0.8, blue: 1, alpha: a), CGColor(srgbRed: 0.75, green: 0.8, blue: 1, alpha: 0),
                    ] as CFArray, locations: [0, 1]) else { continue }
                    ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
                }
            }
            for _ in 0..<(count / 2) {
                let x = rng.unit() * W
                let y = band(x) + (rng.unit() + rng.unit() - 1) * H * 0.09
                dot(ctx, x: x, y: y, r: 0.25 + rng.unit() * 0.35, alpha: (0.25 + rng.unit() * 0.4) * bright, warm: rng.unit(), W: W)
            }
        }
        for _ in 0..<count {
            let x = rng.unit() * W, y = rng.unit() * H
            // most stars tiny and dim, a few large and bright
            let p = rng.unit()
            let r = p > 0.985 ? 1.1 + rng.unit() * 0.6 : (p > 0.9 ? 0.6 + rng.unit() * 0.4 : 0.25 + rng.unit() * 0.35)
            let alpha = (p > 0.9 ? 0.6 + rng.unit() * 0.4 : 0.2 + rng.unit() * 0.45) * bright
            dot(ctx, x: x, y: y, r: r, alpha: alpha, warm: rng.unit(), W: W)
        }
        return ctx.makeImage()
    }

    private static func dot(_ ctx: CGContext, x: Double, y: Double, r: Double, alpha: Double, warm: Double, W: Double) {
        // blue-white to warm white
        let color = CGColor(srgbRed: 0.86 + warm * 0.14, green: 0.9 + warm * 0.05, blue: 1 - warm * 0.18, alpha: alpha)
        ctx.setFillColor(color)
        for dx in [-W, 0, W] where x + dx > -3 && x + dx < W + 3 {
            ctx.fillEllipse(in: CGRect(x: x + dx - r, y: y - r, width: 2 * r, height: 2 * r))
        }
    }
}

/// The sky behind the globe, in SwiftUI.
struct AtlasStarfield: UIViewRepresentable {
    let controller: AtlasGlobeController
    let reduceMotion: Bool

    func makeUIView(context: Context) -> AtlasStarfieldView {
        let v = AtlasStarfieldView(frame: .zero)
        v.reduceMotion = reduceMotion
        controller.starfield = v
        return v
    }

    func updateUIView(_ v: AtlasStarfieldView, context: Context) {
        v.reduceMotion = reduceMotion
        controller.starfield = v
    }
}

/// SplitMix64 (the same sky on every launch).
struct AtlasSeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

import CoreText
import QuartzCore
import UIKit
import NowfrogCore

/// A name that can go on a map: a region's, a unit's (comune, Kreis, county) or a neighbouring country's, at a point
/// inside its place.
struct AtlasMapLabel: Sendable {
    let id: String
    let text: String
    let point: AtlasPoint
    let kind: AtlasLabelCandidate.Kind
    /// The shape's main box: a name shows once its place is wider than the name.
    let box: AtlasBox
}

/// The names over the nowfrog map, as their own layers (not baked into the map's bitmap): drawn once each in the
/// system font (SF Rounded, semibold) with a soft halo, placed where they do not collide (`AtlasLabelPlacer`), moved
/// with the map on every frame and faded in and out as the zoom makes their place big enough, so nothing pops.
/// Regions first; zoomed in, the units' names (comuni, Kreise) take over.
final class AtlasLabelOverlay: UIView {
    private var labels: [AtlasMapLabel] = []
    private var layers: [String: CALayer] = [:]
    private var leaving: Set<String> = []
    private var sizes: [String: CGSize] = [:]
    private var dark = false
    /// At most this many names at once.
    private static let limit = 160

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(_ labels: [AtlasMapLabel], dark: Bool) {
        if dark != self.dark {
            layers.values.forEach { $0.removeFromSuperlayer() }
            layers = [:]
            leaving = []
            sizes = [:]
        }
        self.dark = dark
        self.labels = labels
    }

    /// Places the names for the map as it is now. `project` gives a point's place in this view's points; `animated`
    /// fades names in and out (off while the fingers move the map, so only the opacity animates, never the position).
    func update(project: (AtlasPoint) -> CGPoint, animated: Bool = true) {
        let w = Double(bounds.width), h = Double(bounds.height)
        guard w > 1, h > 1 else { return }
        var candidates: [AtlasLabelCandidate] = []
        var byID: [String: AtlasMapLabel] = [:]
        for l in labels {
            let a = project(AtlasPoint(lon: l.box.west, lat: l.box.north))
            let b = project(AtlasPoint(lon: l.box.east, lat: l.box.south))
            let pw = Double(abs(b.x - a.x)), ph = Double(abs(b.y - a.y))
            // off screen, or far too small for any name
            guard max(a.x, b.x) > -40, min(a.x, b.x) < CGFloat(w) + 40, max(a.y, b.y) > -40, min(a.y, b.y) < CGFloat(h) + 40,
                  pw > Double(l.text.count) * Self.fontSize(l.kind) * 0.4 else { continue }
            let size = textSize(l)
            let c = project(l.point)
            candidates.append(AtlasLabelCandidate(id: l.id, kind: l.kind, x: Double(c.x), y: Double(c.y),
                                                  width: Double(size.width), height: Double(size.height),
                                                  placeWidth: pw, placeHeight: ph))
            byID[l.id] = l
        }
        let placed = AtlasLabelPlacer.place(candidates, viewWidth: w, viewHeight: h).prefix(Self.limit)
        var shown = Set<String>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for p in placed {
            guard let l = byID[p.id] else { continue }
            shown.insert(p.id)
            leaving.remove(p.id)
            let layer = layers[p.id] ?? makeLayer(l)
            layer.position = CGPoint(x: p.x, y: p.y)
            fade(layer, to: Float(p.alpha), animated: animated)
        }
        for (id, layer) in layers where !shown.contains(id) && !leaving.contains(id) {
            leaving.insert(id)
            fade(layer, to: 0, animated: animated) { [weak self] in
                guard let self, self.leaving.contains(id) else { return }
                self.leaving.remove(id)
                self.layers[id]?.removeFromSuperlayer()
                self.layers[id] = nil
            }
        }
        CATransaction.commit()
    }

    private func fade(_ layer: CALayer, to alpha: Float, animated: Bool, done: (() -> Void)? = nil) {
        guard abs(layer.opacity - alpha) > 0.01 else {
            done?()
            return
        }
        if animated {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = layer.presentation()?.opacity ?? layer.opacity
            a.toValue = alpha
            a.duration = 0.28
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(a, forKey: "fade")
        }
        layer.opacity = alpha
        if let done {
            if animated {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(320))
                    done()
                }
            } else {
                done()
            }
        }
    }

    private func makeLayer(_ l: AtlasMapLabel) -> CALayer {
        let layer = CALayer()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        let image = Self.render(l.text, kind: l.kind, dark: dark, scale: scale)
        layer.contents = image.cg
        layer.contentsScale = scale
        layer.bounds = CGRect(origin: .zero, size: image.size)
        layer.opacity = 0
        self.layer.addSublayer(layer)
        layers[l.id] = layer
        return layer
    }

    private func textSize(_ l: AtlasMapLabel) -> CGSize {
        let key = "\(l.kind.rawValue)|\(l.text)"
        if let s = sizes[key] { return s }
        let s = Self.measure(l.text, kind: l.kind)
        sizes[key] = s
        return s
    }

    // MARK: drawing

    static func fontSize(_ kind: AtlasLabelCandidate.Kind) -> Double {
        switch kind {
        case .country: 15
        case .region: 13
        case .unit: 11
        case .neighbour: 12
        }
    }

    static func font(_ kind: AtlasLabelCandidate.Kind) -> UIFont {
        let size = CGFloat(fontSize(kind))
        let weight: UIFont.Weight = kind == .neighbour ? .medium : .semibold
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    private static let halo: CGFloat = 3

    static func measure(_ text: String, kind: AtlasLabelCandidate.Kind) -> CGSize {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font(kind)]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return CGSize(width: ceil(CGFloat(w) + halo * 2), height: ceil(ascent + descent + halo * 2))
    }

    /// The name with a soft halo (the name drawn faintly all around it, then on top), in Light or Dark Mode colours.
    static func render(_ text: String, kind: AtlasLabelCandidate.Kind, dark: Bool, scale: CGFloat) -> (cg: CGImage?, size: CGSize) {
        let f = font(kind)
        let size = measure(text, kind: kind)
        let ink: UIColor = switch kind {
        case .neighbour: dark ? UIColor(white: 0.78, alpha: 1) : UIColor(white: 0.42, alpha: 1)
        case .unit: dark ? UIColor(white: 0.94, alpha: 1) : UIColor(red: 0.16, green: 0.18, blue: 0.2, alpha: 1)
        default: dark ? UIColor(white: 1, alpha: 1) : UIColor(red: 0.1, green: 0.11, blue: 0.13, alpha: 1)
        }
        let haloColor = dark ? UIColor(white: 0.08, alpha: 0.35) : UIColor(white: 1, alpha: 0.45)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { r in
            let ctx = r.cgContext
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let probe = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: f]))
            _ = CTLineGetTypographicBounds(probe, &ascent, &descent, nil)
            // CoreText draws y up
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            let origin = CGPoint(x: halo, y: halo + descent)
            // the halo: the name in the halo colour all around, a little out, then the name itself
            let around = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: f, NSAttributedString.Key(kCTForegroundColorAttributeName as String): haloColor.cgColor,
            ]))
            for k in 0..<12 {
                let t = Double(k) / 12 * 2 * .pi
                ctx.textPosition = CGPoint(x: origin.x + CGFloat(cos(t)) * halo * 0.75, y: origin.y + CGFloat(sin(t)) * halo * 0.75)
                CTLineDraw(around, ctx)
            }
            let fill = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: f, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.cgColor,
            ]))
            ctx.textPosition = origin
            CTLineDraw(fill, ctx)
        }
        return (image.cgImage, size)
    }
}

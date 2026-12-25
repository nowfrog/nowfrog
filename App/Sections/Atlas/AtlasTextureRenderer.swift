import CoreGraphics
import Foundation
import NowfrogCore

/// Draws the globe's equirectangular texture (x = 0 at 180° W, y = 0 at the North Pole) with CoreGraphics, off the
/// main thread. One pipeline for both styles; only step 3 differs:
/// 1. sea: the deep tone, then the land once with a wide soft shadow in the shallow tone (a cheap coastal gradient);
/// 2. land: every country (grey; greener with the share explored in the Green style);
/// 3. visited units: green by days of photos, or the country's flag clipped to its visited units;
/// 4. borders: every country, thin.
enum AtlasTextureRenderer {
    static let width = 4096
    static let height = 2048

    static func render(paint: AtlasPaint, outlines: AtlasOutlines, flags: [String: AtlasImage],
                       width: Int = AtlasTextureRenderer.width, height: Int = AtlasTextureRenderer.height) -> AtlasImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = Double(width), h = Double(height)
        let scale = w / 4096
        // y down, like the projection
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        // 1. sea
        ctx.setFillColor(cg(paint.ocean))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let land = CGMutablePath()
        for o in outlines.world { add(o, to: land, w, h) }
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: CGFloat(48 * scale), color: cg(paint.shallow))
        ctx.setFillColor(cg(paint.shallow))
        ctx.addPath(land)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 2. land
        for o in outlines.world {
            let p = CGMutablePath()
            add(o, to: p, w, h)
            ctx.setFillColor(cg(paint.countryFill(o.id)))
            ctx.addPath(p)
            ctx.fillPath(using: .evenOdd)
        }

        // 3. visited units
        var flagClips: [String: (path: CGMutablePath, box: AtlasBox)] = [:]
        for o in outlines.units {
            guard let fill = paint.unitFill(o.id) else { continue }
            switch fill {
            case .color(let c):
                let p = CGMutablePath()
                add(o, to: p, w, h)
                ctx.setFillColor(cg(c))
                ctx.addPath(p)
                ctx.fillPath(using: .evenOdd)
            case .flag(let iso2, let box):
                let entry = flagClips[iso2] ?? (CGMutablePath(), box)
                add(o, to: entry.path, w, h)
                flagClips[iso2] = entry
                // a unit outside the country's flag box (a far island) gets the flag over its own box
                if !box.contains(AtlasPoint(lon: (o.box.west + o.box.east) / 2, lat: (o.box.south + o.box.north) / 2)) {
                    drawFlag(flags[iso2], clip: unitPath(o, w, h), box: o.box, ctx, w, h)
                }
            }
        }
        for (iso2, clip) in flagClips {
            drawFlag(flags[iso2], clip: clip.path, box: clip.box, ctx, w, h)
        }

        // 4. borders
        ctx.setStrokeColor(cg(paint.border))
        ctx.setLineWidth(CGFloat(1.1 * scale))
        ctx.setLineJoin(.round)
        ctx.addPath(land)
        ctx.strokePath()

        return ctx.makeImage().map(AtlasImage.init)
    }

    private static func unitPath(_ o: AtlasOutline, _ w: Double, _ h: Double) -> CGMutablePath {
        let p = CGMutablePath()
        add(o, to: p, w, h)
        return p
    }

    /// The flag stretched over `box`, clipped to `clip`; without the image (not downloaded) a neutral green.
    private static func drawFlag(_ image: AtlasImage?, clip: CGPath, box: AtlasBox, _ ctx: CGContext, _ w: Double, _ h: Double) {
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip(using: .evenOdd)
        for r in AtlasProjection.pixelBoxes(box, width: w, height: h) {
            let rect = CGRect(x: r.x, y: r.y, width: max(r.w, 1), height: max(r.h, 1))
            if let image {
                ctx.saveGState()
                // the context is flipped (y down): flip the image back so the flag is upright
                ctx.translateBy(x: rect.minX, y: rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(image.cg, in: CGRect(origin: .zero, size: rect.size))
                ctx.restoreGState()
            } else {
                ctx.setFillColor(cg(AtlasPalette.green(level: 0.6, dark: false)))
                ctx.fill(rect)
            }
        }
        ctx.restoreGState()
    }

    static func add(_ o: AtlasOutline, to path: CGMutablePath, _ w: Double, _ h: Double) {
        for ring in o.rings {
            for px in AtlasProjection.pixelRings(ring, width: w, height: h) {
                guard let first = px.first else { continue }
                path.move(to: CGPoint(x: first.x, y: first.y))
                for p in px.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: p.y)) }
                path.closeSubpath()
            }
        }
    }

    static func cg(_ c: AtlasPalette.RGB, alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }
}

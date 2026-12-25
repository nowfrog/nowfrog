import CoreGraphics
import Foundation
import NowfrogCore

/// Draws the globe's equirectangular texture (x = 0 at 180° W, y = 0 at the North Pole) with CoreGraphics, off the
/// main thread. One pipeline for both styles; only step 3 differs:
/// 1. sea: the deep tone, then the land once with a wide soft shadow in the shallow tone (a cheap coastal gradient);
/// 2. land: every country as the scratch-off coating (metallic grey, brushed grain; a visited country tinted greener
///    with the share explored in the Green style), regions and countries marked by hand as a whole;
/// 3. visited units: green by days of photos (or marked by hand: as one day), or the country's flag clipped to them;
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
        // y down, like the projection
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        draw(ctx, paint: paint, outlines: outlines, flags: flags, w: w, h: h, cull: nil)
        return ctx.makeImage().map(AtlasImage.init)
    }

    /// Part of the world (`box`, lon/lat) drawn like the globe texture but sharper: `width` × `height` pixels plus a
    /// transparent `margin`. With `reveal`, the target outline shows the `after` paint (the place just scratched off)
    /// and the rest the given paint (as it was before).
    static func renderPatch(paint: AtlasPaint, outlines: AtlasOutlines, flags: [String: AtlasImage], box: AtlasBox,
                            width: Int, height: Int, margin: Int,
                            reveal: (after: AtlasPaint, target: AtlasOutline)? = nil) -> AtlasImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width + 2 * margin, height: height + 2 * margin, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.translateBy(x: 0, y: CGFloat(height + 2 * margin))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: CGFloat(margin), y: CGFloat(margin))
        ctx.clip(to: CGRect(x: 0, y: 0, width: width, height: height))
        // the whole world at this patch's resolution, shifted so the box lands on the bitmap
        let W = Double(width) * 360 / max(box.width, 1e-6), H = Double(height) * 180 / max(box.height, 1e-6)
        ctx.translateBy(x: CGFloat(-(box.west + 180) / 360 * W), y: CGFloat(-(90 - box.north) / 180 * H))
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        draw(ctx, paint: paint, outlines: outlines, flags: flags, w: W, h: H, cull: box)
        if let reveal {
            ctx.saveGState()
            let clip = CGMutablePath()
            add(reveal.target, to: clip, W, H)
            ctx.addPath(clip)
            ctx.clip(using: .evenOdd)
            draw(ctx, paint: reveal.after, outlines: outlines, flags: flags, w: W, h: H, cull: box)
            ctx.restoreGState()
        }
        return ctx.makeImage().map(AtlasImage.init)
    }

    /// The four steps, in a context already set to texture pixels (`w` × `h` for the whole world). `cull`: only the
    /// shapes meeting this box are drawn.
    private static func draw(_ ctx: CGContext, paint: AtlasPaint, outlines: AtlasOutlines, flags: [String: AtlasImage],
                             w: Double, h: Double, cull: AtlasBox?) {
        let scale = w / 4096
        let world = cull.map { c in outlines.world.filter { $0.box.intersects(c) || $0.box.width > 180 } } ?? outlines.world
        let unitsList = cull.map { c in outlines.units.filter { $0.box.intersects(c) } } ?? outlines.units
        let regionsList = cull.map { c in outlines.regions.filter { $0.box.intersects(c) } } ?? outlines.regions
        let outlines = AtlasOutlines(world: world, regions: regionsList, units: unitsList)

        // 1. sea
        ctx.setFillColor(cg(paint.ocean))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let land = CGMutablePath()
        for o in outlines.world { add(o, to: land, w, h) }
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: CGFloat(min(48 * scale, 64)), color: cg(paint.shallow))
        ctx.setFillColor(cg(paint.shallow))
        ctx.addPath(land)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 2. land: the coating, tinted where explored
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        let coated = CGMutablePath()
        for o in outlines.world {
            let p = CGMutablePath()
            add(o, to: p, w, h)
            if let flag = paint.countryFlag(o.id), case let .flag(iso2, box) = flag {
                drawFlag(flags[iso2], clip: p, box: box, ctx, w, h)
                continue
            }
            coated.addPath(p)
            ctx.setFillColor(cg(paint.countryFill(o.id)))
            ctx.addPath(p)
            ctx.fillPath(using: .evenOdd)
        }
        // brushed grain over the coating (the globe's sheen map makes it shine as it turns)
        AtlasCoating.paint(ctx, clip: coated, bounds: all, dark: paint.dark, grainSize: CGFloat(min(96 * scale, 96)),
                           alpha: 0, sheen: false)
        for o in outlines.regions {
            guard let fill = paint.regionFill(o.id, country: String(o.id.prefix(3))) else { continue }
            let p = unitPath(o, w, h)
            switch fill {
            case .color(let c):
                ctx.setFillColor(cg(c))
                ctx.addPath(p)
                ctx.fillPath(using: .evenOdd)
            case .flag(let iso2, let box):
                drawFlag(flags[iso2], clip: p, box: box, ctx, w, h)
            }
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
        ctx.setLineWidth(CGFloat(min(1.1 * scale, 2.5)))
        ctx.setLineJoin(.round)
        ctx.addPath(land)
        ctx.strokePath()
    }

    /// Where the globe shines (1024 × 512, white = metallic): the coating of unexplored land; explored places, marked
    /// regions and the sea stay matte.
    static func sheenMap(paint: AtlasPaint, outlines: AtlasOutlines, width: Int = 1024, height: Int = 512) -> AtlasImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return nil
        }
        let w = Double(width), h = Double(height)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let visited = Set(paint.stats.countries.map(\.id))
        for o in outlines.world {
            let p = unitPath(o, w, h)
            // an explored country keeps some foil between its visited places
            ctx.setFillColor(CGColor(gray: visited.contains(o.id) ? 0.35 : 0.7, alpha: 1))
            ctx.addPath(p)
            ctx.fillPath(using: .evenOdd)
        }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for o in outlines.units where paint.unitFill(o.id) != nil {
            ctx.addPath(unitPath(o, w, h))
            ctx.fillPath(using: .evenOdd)
        }
        for o in outlines.regions where paint.regionsMarked.contains(o.id) {
            ctx.addPath(unitPath(o, w, h))
            ctx.fillPath(using: .evenOdd)
        }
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

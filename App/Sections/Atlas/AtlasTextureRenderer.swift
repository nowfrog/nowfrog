import CoreGraphics
import CoreText
import Foundation
import UIKit
import NowfrogCore

/// A CGImage handed between threads (immutable once made).
struct AtlasImage: @unchecked Sendable {
    let cg: CGImage
}

/// What a detail texture (the close-up under a place being revealed) draws besides the world: every unit of the loaded
/// country packs (their land, so the coast is the units' own, and faint borders) and region borders. No names: v2
/// baked capitals into the sphere ("SWITZERLAND", squeezed); the maps carry the names now.
struct AtlasDetailExtras: Sendable {
    var units: [AtlasOutline] = []
    var regions: [AtlasOutline] = []
}

/// Draws the globe's equirectangular texture (x = 0 at 180° W, y = 0 at the North Pole) with CoreGraphics, off the
/// main thread. One pipeline for the world texture and the detail level:
/// 1. sea: a pleasant blue, a little lighter along the coasts;
/// 2. land: every country neutral grey, a visited one in the accent green (or its flag, marked by hand, Flags style);
/// 3. regions marked by hand and visited units: green, deeper with the days of photos (or the flag clipped to them);
/// 4. borders: thin and light (units and regions only at the detail level).
enum AtlasTextureRenderer {
    static let width = 4096
    static let height = 2048

    static func render(paint: AtlasPaint, outlines: AtlasOutlines, flags: [String: AtlasImage],
                       width: Int = AtlasTextureRenderer.width, height: Int = AtlasTextureRenderer.height) -> AtlasImage? {
        guard let ctx = context(width, height) else { return nil }
        let w = Double(width), h = Double(height)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        // 1 px borders on the 4096 world, thinner on smaller textures (the replay's)
        let px = w / 4096
        draw(ctx, paint: paint, outlines: outlines, flags: flags, w: w, h: h, cull: nil,
             lines: Lines(country: 1.15 * px, region: 0, unit: 0, faint: 0, coast: 26 * px), extras: nil, pxPerPt: 1)
        return ctx.makeImage().map(AtlasImage.init)
    }

    /// The detail level: `box` (lon/lat) drawn at `width` × `height`, with `pxPerPt` texture pixels per screen point so
    /// lines and names have their on-screen size.
    static func renderDetail(paint: AtlasPaint, outlines: AtlasOutlines, extras: AtlasDetailExtras,
                             flags: [String: AtlasImage], box: AtlasBox, width: Int, height: Int, pxPerPt: Double)
        -> AtlasImage? {
        guard let ctx = context(width, height) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        // the whole world at this resolution, shifted so the box lands on the bitmap
        let W = Double(width) * 360 / max(box.width, 1e-6), H = Double(height) * 180 / max(box.height, 1e-6)
        ctx.translateBy(x: CGFloat(-(box.west + 180) / 360 * W), y: CGFloat(-(90 - box.north) / 180 * H))
        let k = pxPerPt
        draw(ctx, paint: paint, outlines: outlines, flags: flags, w: W, h: H, cull: box,
             lines: Lines(country: 1.4 * k, region: 0.9 * k, unit: 0.6 * k, faint: 0.45 * k, coast: 10 * k),
             extras: extras, pxPerPt: k)
        return ctx.makeImage().map(AtlasImage.init)
    }

    struct Lines {
        var country: Double
        var region: Double
        var unit: Double
        var faint: Double
        var coast: Double
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        ctx?.setShouldAntialias(true)
        ctx?.interpolationQuality = .high
        return ctx
    }

    /// The steps, in a context already set to texture pixels (`w` × `h` for the whole world). `cull`: only the shapes
    /// meeting this box are drawn.
    private static func draw(_ ctx: CGContext, paint: AtlasPaint, outlines: AtlasOutlines, flags: [String: AtlasImage],
                             w: Double, h: Double, cull: AtlasBox?, lines: Lines, extras: AtlasDetailExtras?,
                             pxPerPt: Double) {
        let meets = { (b: AtlasBox) -> Bool in cull.map { b.intersects($0) || b.width > 180 } ?? true }
        let world = outlines.world.filter { meets($0.box) }
        let units = outlines.units.filter { meets($0.box) }
        let regions = outlines.regions.filter { meets($0.box) }
        let all = CGRect(x: 0, y: 0, width: w, height: h)

        // 1. sea, lighter along the coasts (the land drawn once with a wide soft shadow)
        ctx.setFillColor(cg(paint.ocean))
        ctx.fill(cull.map { rect($0, w, h).insetBy(dx: -4, dy: -4) } ?? all)
        let land = CGMutablePath()
        for o in world { add(o, to: land, w, h) }
        if lines.coast > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: CGFloat(lines.coast), color: cg(paint.shallow))
            ctx.setFillColor(cg(paint.shallow))
            ctx.addPath(land)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }

        // 2. land
        for o in world {
            let p = path(o, w, h)
            if let flag = paint.countryFlag(o.id), case let .flag(iso2, box) = flag {
                drawFlag(flags[iso2], clip: p, box: box, ctx, w, h)
                continue
            }
            ctx.setFillColor(cg(paint.countryFill(o.id)))
            ctx.addPath(p)
            ctx.fillPath(using: .evenOdd)
        }

        // close in, the land of a country whose pack is loaded is its units' own (the world outline is ~2 km coarse)
        if let extras, !extras.units.isEmpty {
            for o in extras.units where meets(o.box) {
                let c = String(o.id.prefix(3))
                guard paint.countryFlag(c) == nil else { continue }
                ctx.setFillColor(cg(paint.countryFill(c)))
                ctx.addPath(path(o, w, h))
                ctx.fillPath(using: .evenOdd)
            }
        }

        // 3. regions marked as a whole, visited units
        for o in regions {
            guard let fill = paint.regionFill(o.id, country: String(o.id.prefix(3))) else { continue }
            fillShape(fill, path(o, w, h), ctx, flags, w, h)
        }
        var flagClips: [String: (path: CGMutablePath, box: AtlasBox)] = [:]
        let visited = CGMutablePath()
        for o in units {
            guard let fill = paint.unitFill(o.id) else { continue }
            add(o, to: visited, w, h)
            switch fill {
            case .color(let c):
                ctx.setFillColor(cg(c))
                ctx.addPath(path(o, w, h))
                ctx.fillPath(using: .evenOdd)
            case .flag(let iso2, let box):
                let entry = flagClips[iso2] ?? (CGMutablePath(), box)
                add(o, to: entry.path, w, h)
                flagClips[iso2] = entry
                // a unit outside the country's flag box (a far island) gets the flag over its own box
                if !box.contains(AtlasPoint(lon: (o.box.west + o.box.east) / 2, lat: (o.box.south + o.box.north) / 2)) {
                    drawFlag(flags[iso2], clip: path(o, w, h), box: o.box, ctx, w, h)
                }
            }
        }
        for (iso2, clip) in flagClips {
            drawFlag(flags[iso2], clip: clip.path, box: clip.box, ctx, w, h)
        }

        // 4. borders: every unit of the loaded packs (faint), visited units, regions, countries
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        let dark = paint.dark
        let lineColor = AtlasPalette.border(dark: dark)
        if let extras, lines.faint > 0 {
            let faint = CGMutablePath()
            // only once a unit is a few points across
            let minSize = 6 * pxPerPt
            for o in extras.units where meets(o.box) && Double(rect(o.box, w, h).width) >= minSize {
                add(o, to: faint, w, h)
            }
            stroke(faint, ctx, color: cg(lineColor, alpha: dark ? 0.45 : 0.55), width: lines.faint)
        }
        stroke(visited, ctx, color: cg(lineColor, alpha: dark ? 0.5 : 0.65), width: lines.unit)
        if let extras, lines.region > 0 {
            let r = CGMutablePath()
            var seen = Set<String>()
            for o in regions + extras.regions where meets(o.box) && seen.insert(o.id).inserted { add(o, to: r, w, h) }
            stroke(r, ctx, color: cg(AtlasPalette.regionBorder(dark: dark), alpha: 0.9), width: lines.region)
        }
        stroke(land, ctx, color: cg(paint.border, alpha: dark ? 0.9 : 0.95), width: lines.country)
    }

    private static func stroke(_ p: CGPath, _ ctx: CGContext, color: CGColor, width: Double) {
        guard width > 0, !p.isEmpty else { return }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(CGFloat(width))
        ctx.addPath(p)
        ctx.strokePath()
    }

    private static func fillShape(_ fill: AtlasPaint.Fill, _ p: CGPath, _ ctx: CGContext, _ flags: [String: AtlasImage],
                                  _ w: Double, _ h: Double) {
        switch fill {
        case .color(let c):
            ctx.setFillColor(cg(c))
            ctx.addPath(p)
            ctx.fillPath(using: .evenOdd)
        case .flag(let iso2, let box):
            drawFlag(flags[iso2], clip: p, box: box, ctx, w, h)
        }
    }

    // MARK: paths

    static func path(_ o: AtlasOutline, _ w: Double, _ h: Double) -> CGMutablePath {
        let p = CGMutablePath()
        add(o, to: p, w, h)
        return p
    }

    private static func rect(_ b: AtlasBox, _ w: Double, _ h: Double) -> CGRect {
        let a = AtlasProjection.pixel(AtlasPoint(lon: b.west, lat: b.north), width: w, height: h)
        return CGRect(x: a.x, y: a.y, width: b.width / 360 * w, height: b.height / 180 * h)
    }

    /// The flag stretched over `box`, clipped to `clip`; without the image (not downloaded) the accent green.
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
                ctx.setFillColor(cg(AtlasPalette.visitedCountry(dark: false)))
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

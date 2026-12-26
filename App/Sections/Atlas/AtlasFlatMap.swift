import SwiftUI
import UIKit
import NowfrogCore

/// What the nowfrog flat map draws, all from the shapes (no map tiles, nothing leaves the phone): the neighbours in
/// grey, the country's land, regions marked by hand and the visited units in green, the coating over unexplored land
/// in Scratch mode, the borders; the names are a layer of their own (`AtlasLabelOverlay`).
///
/// v2 drew the country's land from the world outline (simplified at 0.02°, ~2 km) under units simplified at 0.0008°:
/// along an intricate coast (New York) the coarse coastline fell short of the units and the sea showed over land, with
/// the units' borders running into it. Now the land comes from the coarsest layer still exact at the zoom
/// (`AtlasFlatDetail.land`: world far out, then the regions, then each unit), so land and sea always meet where the
/// units do, and every shape is filled on its own (even-odd within it), so no overlap between neighbours cancels out.
struct AtlasFlatContent: Sendable {
    struct Filled: Sendable {
        let outline: AtlasOutline
        let color: AtlasPalette.RGB
    }

    struct Options: Sendable, Equatable {
        /// Scratch mode: the unexplored land under the coating.
        var scratch = false
        /// A place being scratched by hand: its own card covers it, the map shows it uncoated.
        var excluded: String?
    }

    let countryID: String
    /// What is drawn changes only with this (the paint, the pack, the names).
    let key: String
    /// What is fitted into the view.
    let box: AtlasBox
    let country: AtlasOutline?
    let neighbours: [AtlasOutline]
    /// The country marked by hand as a whole: its land light green.
    let countryMarked: Bool
    let regions: [AtlasOutline]
    let markedRegions: [Filled]
    let units: [Filled]
    /// Every unit of the country pack (empty without a pack).
    let allUnits: [AtlasOutline]
    let labels: [AtlasMapLabel]
    let dark: Bool

    var visitedIDs: Set<String> { Set(units.map(\.outline.id)) }

    /// The map for `p`, `scale` pixels per point, with `margin` points drawn beyond each edge (so a drag or a zoom out
    /// never shows an empty edge before the next drawing).
    func render(_ p: AtlasFlatProjection, scale: CGFloat, margin: CGFloat, options: Options = Options()) -> AtlasImage? {
        let W = CGFloat(p.width) + 2 * margin, H = CGFloat(p.height) + 2 * margin
        let w = Int((W * scale).rounded(.up)), h = Int((H * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = Self.context(w, h, gray: false) else { return nil }
        Self.prepare(ctx, h: h, scale: scale, margin: margin)
        let area = CGRect(x: -margin, y: -margin, width: W, height: H)
        let k = p.pointsPerDegree
        let vb = p.visibleBox
        let dLon = Double(margin) / max(p.squeeze * k, 1e-9), dLat = Double(margin) / max(k, 1e-9)
        let visible = AtlasBox(west: vb.west - dLon, south: vb.south - dLat, east: vb.east + dLon, north: vb.north + dLat)
        let meets = { (b: AtlasBox) -> Bool in
            b.intersects(visible) || b.width >= 359
                || b.intersects(AtlasBox(west: visible.west - 360, south: visible.south, east: visible.east - 360, north: visible.north))
                || b.intersects(AtlasBox(west: visible.west + 360, south: visible.south, east: visible.east + 360, north: visible.north))
        }
        func path(_ o: AtlasOutline) -> CGMutablePath {
            let path = CGMutablePath()
            for ring in o.rings where ring.count >= 3 {
                path.addLines(between: ring.map { pt -> CGPoint in let v = p.view(pt); return CGPoint(x: v.x, y: v.y) })
                path.closeSubpath()
            }
            return path
        }
        func size(_ b: AtlasBox) -> Double { max(b.width * p.squeeze, b.height) * k }
        let cg = { (c: AtlasPalette.RGB, a: Double) in AtlasTextureRenderer.cg(c, alpha: a) }
        let pxPerDegree = k * Double(scale)
        let landLayer = AtlasFlatDetail.land(pixelsPerDegree: pxPerDegree, hasRegions: !regions.isEmpty,
                                             hasUnits: !allUnits.isEmpty)
        let land = AtlasPalette.land(dark: dark)
        let border = AtlasPalette.border(dark: dark)

        // 1. sea
        ctx.setFillColor(cg(AtlasPalette.oceanDeep(dark: dark), 1))
        ctx.fill(area)

        // 2. neighbours, quiet; close in, their coarse coast is grown a little so no sea shows along the border
        ctx.setLineJoin(.round)
        let neighbourLand = land.mixed(with: AtlasPalette.oceanDeep(dark: dark), dark ? 0.12 : 0.08)
        let worldBorders = AtlasFlatDetail.borderAlpha(tolerance: AtlasFlatDetail.worldTolerance, pixelsPerDegree: pxPerDegree)
        let grow = min(24, AtlasFlatDetail.worldTolerance * k * 2)
        let neighbourPaths = neighbours.filter { meets($0.box) }.map(path)
        for q in neighbourPaths {
            ctx.setFillColor(cg(neighbourLand, 1))
            ctx.addPath(q)
            ctx.fillPath(using: .evenOdd)
            if landLayer != .world, grow > 0.5 {
                ctx.setStrokeColor(cg(neighbourLand, 1))
                ctx.setLineWidth(grow)
                ctx.addPath(q)
                ctx.strokePath()
            }
        }
        if worldBorders > 0 {
            let all = CGMutablePath()
            neighbourPaths.forEach { all.addPath($0) }
            stroke(all, ctx, cg(border, 0.8 * worldBorders), 0.8)
        }

        // 3. the country's land, from the layer exact at this zoom
        let landShapes: [AtlasOutline] = switch landLayer {
        case .world: country.map { [$0] } ?? []
        case .regions: regions
        case .units: allUnits
        }
        let visibleLand = landShapes.filter { meets($0.box) }
        let landColor = countryMarked ? AtlasPalette.mapGreen(level: 0.25, dark: dark) : land
        for o in visibleLand { fill(path(o), ctx, cg(landColor, 1)) }

        // 4. regions marked by hand, visited units
        for r in markedRegions where meets(r.outline.box) { fill(path(r.outline), ctx, cg(r.color, 1)) }
        for u in units where meets(u.outline.box) && size(u.outline.box) >= 0.3 { fill(path(u.outline), ctx, cg(u.color, 1)) }

        // 5. Scratch mode: the coating over the unexplored land (the land, less the visited places, as a mask)
        if options.scratch, !countryMarked, let mask = Self.context(w, h, gray: true) {
            Self.prepare(mask, h: h, scale: scale, margin: margin)
            mask.setFillColor(CGColor(gray: 1, alpha: 1))
            for o in visibleLand { fill(path(o), mask, CGColor(gray: 1, alpha: 1)) }
            let black = CGColor(gray: 0, alpha: 1)
            for r in markedRegions where meets(r.outline.box) { fill(path(r.outline), mask, black) }
            for u in units where meets(u.outline.box) { fill(path(u.outline), mask, black) }
            if let id = options.excluded, let o = allUnits.first(where: { $0.id == id }) ?? country.flatMap({ $0.id == id ? $0 : nil }) {
                fill(path(o), mask, black)
            }
            if let image = mask.makeImage() {
                ctx.saveGState()
                // the mask is in device pixels: clip there, then draw in points again
                let ctm = ctx.ctm
                ctx.concatenate(ctm.inverted())
                ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: h), mask: image)
                ctx.concatenate(ctm)
                let sheen = country.map { o -> CGRect in
                    let a = p.view(AtlasPoint(lon: o.mainBox.west, lat: o.mainBox.north))
                    let b = p.view(AtlasPoint(lon: o.mainBox.east, lat: o.mainBox.south))
                    return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
                } ?? area
                AtlasCoating.paint(ctx, clip: CGPath(rect: area, transform: nil), bounds: area, dark: dark, grainSize: 90,
                                   sheen: sheen)
                ctx.restoreGState()
            }
        }

        // 6. borders: every unit once it is a few points across, the visited ones, regions while exact, the country
        let faint = CGMutablePath()
        for o in allUnits where meets(o.box) && size(o.box) >= 6 { faint.addPath(path(o)) }
        stroke(faint, ctx, cg(border, dark ? 0.4 : 0.6), 0.5)
        let visitedPath = CGMutablePath()
        for u in units where meets(u.outline.box) && size(u.outline.box) >= 3 { visitedPath.addPath(path(u.outline)) }
        stroke(visitedPath, ctx, cg(border, dark ? 0.55 : 0.75), 0.6)
        let regionAlpha = AtlasFlatDetail.borderAlpha(tolerance: AtlasFlatDetail.regionTolerance, pixelsPerDegree: pxPerDegree)
        if regionAlpha > 0 {
            let regionPath = CGMutablePath()
            for o in regions where meets(o.box) { regionPath.addPath(path(o)) }
            stroke(regionPath, ctx, cg(AtlasPalette.regionBorder(dark: dark), 0.95 * regionAlpha), 1.1)
        }
        // the country's coarse outline only while it is the land: closer in, the coast is the edge of the finer land
        // itself (a coarse line across it is the jagged border of v2)
        if let country, landLayer == .world {
            stroke(path(country), ctx, cg(border, 1), 1.4)
        }
        return ctx.makeImage().map(AtlasImage.init)
    }

    private static func context(_ w: Int, _ h: Int, gray: Bool) -> CGContext? {
        let space = gray ? CGColorSpaceCreateDeviceGray() : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        ctx?.setShouldAntialias(true)
        ctx?.interpolationQuality = .high
        if gray {
            ctx?.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx?.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        return ctx
    }

    /// Points, y down, (0, 0) at the view's top left (the margin before it).
    private static func prepare(_ ctx: CGContext, h: Int, scale: CGFloat, margin: CGFloat) {
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: margin, y: margin)
    }

    private func fill(_ path: CGPath, _ ctx: CGContext, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath(using: .evenOdd)
    }

    private func stroke(_ path: CGPath, _ ctx: CGContext, _ color: CGColor, _ width: CGFloat) {
        guard !path.isEmpty else { return }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.addPath(path)
        ctx.strokePath()
    }
}

extension AtlasFlatContent {
    /// The content of one country's map from the outlines (the world's, plus the country pack's) and the atlas file:
    /// the green of each visited unit (always green on the maps, light and dark; the Flags style is the globe's), the
    /// marked regions, the neighbours, and the names of the regions, units and neighbours.
    static func build(countryID: String, outlines: AtlasOutlines, pack: AtlasOutlines?, file: AtlasFile,
                      year: Int?, dark: Bool, paint: AtlasPaint, regionNames: [String: String],
                      unitNames: [String: String], key: String) -> AtlasFlatContent {
        let prefix = countryID + "."
        let all = pack.map { outlines.adding($0) } ?? outlines
        let country = outlines.world.first { $0.id == countryID }
        let regions = all.regions.filter { $0.id.hasPrefix(prefix) }
        let units = all.units.filter { $0.id.hasPrefix(prefix) }
        let byID = Dictionary(file.units.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let filled = units.compactMap { o -> Filled? in
            guard paint.stats.visitedUnits.contains(o.id), let u = byID[o.id] else { return nil }
            let level = AtlasShade.level(days: u.days(in: year).count, photos: u.photos.count, manual: u.manual)
            return Filled(outline: o, color: AtlasPalette.mapGreen(level: level, dark: dark))
        }
        let marked = regions.filter { paint.regionsMarked.contains($0.id) }.map {
            Filled(outline: $0, color: AtlasPalette.mapGreen(level: 0.25, dark: dark).mixed(with: AtlasPalette.land(dark: dark), 0.35))
        }
        // the mainland, or every visited place when they reach further (an island)
        var box = country?.mainBox ?? regions.first?.box ?? AtlasBox(west: -10, south: -10, east: 10, north: 10)
        for f in filled {
            let b = f.outline.box
            box = AtlasBox(west: min(box.west, b.west), south: min(box.south, b.south), east: max(box.east, b.east),
                           north: max(box.north, b.north))
        }
        if box.width > 120 { box = country?.mainBox ?? box }
        let near = AtlasBox(west: box.west - box.width, south: box.south - box.height, east: box.east + box.width,
                            north: box.north + box.height)
        let neighbours = outlines.world.filter { $0.id != countryID && $0.box.intersects(near) && $0.box.width < 300 }
        let packUnits = pack?.units.filter { $0.id.hasPrefix(prefix) } ?? []
        var labels: [AtlasMapLabel] = []
        for o in regions {
            guard let n = regionNames[o.id] else { continue }
            labels.append(AtlasMapLabel(id: o.id, text: n, point: o.labelPoint, kind: .region, box: o.mainBox))
        }
        var seen = Set<String>()
        for o in packUnits + units where seen.insert(o.id).inserted {
            guard let n = unitNames[o.id] else { continue }
            labels.append(AtlasMapLabel(id: o.id, text: n, point: o.labelPoint, kind: .unit, box: o.mainBox))
        }
        for o in neighbours {
            guard let n = o.name else { continue }
            labels.append(AtlasMapLabel(id: o.id, text: n, point: o.labelPoint, kind: .neighbour, box: o.mainBox))
        }
        return AtlasFlatContent(countryID: countryID, key: key, box: box, country: country, neighbours: neighbours,
                                countryMarked: year == nil && file.markedCountries.contains(countryID), regions: regions,
                                markedRegions: marked, units: filled, allUnits: packUnits, labels: labels, dark: dark)
    }
}

/// A flat country map drawn from the shapes: a bitmap a little larger than the view, moved and scaled by the fingers
/// and drawn again sharp while they move (a few times a second) and when they stop; the names above it fade in and
/// out with the zoom. In the sheet it only takes taps; full screen it pans and zooms down to a few metres, and in
/// Scratch mode the unexplored land is under the coating: one finger scratches (a coating card over the place's
/// outline), two move the map.
final class AtlasFlatMapView: UIView, UIGestureRecognizerDelegate {
    var onTap: ((AtlasPoint) -> Void)?
    /// Scratch mode: what a finger at a point would scratch (nil: nothing to scratch there).
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?
    var reduceMotion = false
    /// Where to look first (the globe's view when it handed over), instead of the whole country.
    var focus: AtlasBox? {
        didSet { if focus != oldValue { pendingFocus = focus } }
    }

    private(set) var projection = AtlasFlatProjection(box: AtlasBox(west: -1, south: -1, east: 1, north: 1), width: 1, height: 1)
    private var content: AtlasFlatContent?
    private let image = CALayer()
    private var rendered: (p: AtlasFlatProjection, margin: CGFloat)?
    private var renderTask: Task<Void, Never>?
    private var rendering = false
    private var lastRender: CFTimeInterval = 0
    private var fadeNext = false
    private var pendingFocus: AtlasBox?
    private let names = AtlasLabelOverlay(frame: .zero)
    private let overlay = AtlasOverlayView(frame: .zero)
    private let fx = AtlasScratchFX()
    private var card: AtlasScratchCard?
    private var cardTarget: AtlasScratchTarget?
    private var cardProjection: AtlasFlatProjection?
    private let pan = UIPanGestureRecognizer()
    private let move = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()

    var interactive = true {
        didSet { updateGestures() }
    }

    var scratchMode = false {
        didSet {
            guard scratchMode != oldValue else { return }
            updateGestures()
            if !scratchMode { endCard() }
            fadeNext = true
            render()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        image.anchorPoint = .zero
        image.contentsGravity = .resize
        layer.addSublayer(image)
        for v in [names, overlay] as [UIView] {
            v.frame = bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }
        pan.addTarget(self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        move.addTarget(self, action: #selector(moved(_:)))
        move.minimumNumberOfTouches = 2
        pinch.addTarget(self, action: #selector(pinched(_:)))
        tap.addTarget(self, action: #selector(tapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
        tap.require(toFail: doubleTap)
        for g in [pan, move, pinch, tap, doubleTap] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
        fx.attach(to: overlay)
        updateGestures()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ content: AtlasFlatContent) {
        guard content.key != self.content?.key else { return }
        let refit = self.content?.countryID != content.countryID
        self.content = content
        fx.dark = content.dark
        backgroundColor = Self.uiColor(AtlasPalette.oceanDeep(dark: content.dark))
        names.set(content.labels, dark: content.dark)
        if refit || projection.width <= 1 {
            projection = AtlasFlatProjection(box: content.box, width: Double(bounds.width), height: Double(bounds.height))
            applyFocus()
        }
        render()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1,
              Double(bounds.width) != projection.width || Double(bounds.height) != projection.height else { return }
        projection.width = Double(bounds.width)
        projection.height = Double(bounds.height)
        projection = projection.clamped()
        applyFocus()
        updateTransform()
        render()
    }

    private func applyFocus() {
        guard let f = pendingFocus, content != nil, projection.width > 1, projection.height > 1 else { return }
        projection = projection.focused(on: f)
        pendingFocus = nil
    }

    private func updateGestures() {
        pan.isEnabled = interactive
        move.isEnabled = interactive && scratchMode
        pinch.isEnabled = interactive
        doubleTap.isEnabled = interactive && !scratchMode
        tap.isEnabled = !scratchMode
    }

    // MARK: drawing

    private var screenScale: CGFloat { traitCollection.displayScale > 0 ? traitCollection.displayScale : 2 }

    /// Drawn beyond each edge: a quarter of the view, so a drag or a pinch out shows map, not an edge.
    private var margin: CGFloat { min(200, max(bounds.width, bounds.height) * 0.25) }

    private var options: AtlasFlatContent.Options {
        AtlasFlatContent.Options(scratch: scratchMode, excluded: card?.revealed == false ? cardTarget?.id : nil)
    }

    private func render() {
        guard let content, projection.width > 1 else { return }
        let p = projection, scale = screenScale, m = margin, options = self.options
        renderTask?.cancel()
        rendering = true
        lastRender = CACurrentMediaTime()
        renderTask = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) {
                content.render(p, scale: scale, margin: m, options: options)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rendering = false
            guard let made else { return }
            self.install(made, p, m)
        }
    }

    /// Whether the drawn map covers the whole view (tests: v2's map stopped short of the right edge).
    var mapCoversView: Bool {
        guard image.contents != nil else { return false }
        return layer.convert(image.bounds, from: image).insetBy(dx: -0.5, dy: -0.5).contains(bounds)
    }

    /// Draws now, on this thread (previews and tests).
    func renderNow() {
        guard let content, projection.width > 1 else { return }
        renderTask?.cancel()
        if let made = content.render(projection, scale: screenScale, margin: margin, options: options) {
            install(made, projection, margin)
        }
    }

    private func install(_ made: AtlasImage, _ p: AtlasFlatProjection, _ m: CGFloat) {
        if fadeNext, !reduceMotion {
            let t = CATransition()
            t.type = .fade
            t.duration = 0.35
            image.add(t, forKey: "fade")
        }
        fadeNext = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        image.contents = made.cg
        rendered = (p, m)
        CATransaction.commit()
        updateTransform()
    }

    /// The last drawn bitmap moved to the current projection: a point drawn at u (view points then) is now at
    /// v0 + u · k, k the zoom since then, v0 where the drawing's top left corner went.
    private func updateTransform(animatedNames: Bool = true) {
        if let r = rendered {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let m = r.margin
            image.bounds = CGRect(x: 0, y: 0, width: CGFloat(r.p.width) + 2 * m, height: CGFloat(r.p.height) + 2 * m)
            image.position = .zero
            let k = CGFloat(projection.pointsPerDegree / max(r.p.pointsPerDegree, 1e-12))
            let v0 = projection.view(r.p.point(0, 0))
            image.setAffineTransform(CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: CGFloat(v0.x) - m * k, ty: CGFloat(v0.y) - m * k))
            CATransaction.commit()
        }
        let p = projection
        names.update(project: { pt in let v = p.view(pt); return CGPoint(x: v.x, y: v.y) }, animated: animatedNames)
        placeCard()
    }

    private func changed(final: Bool) {
        updateTransform()
        // sharp again while the fingers move (a few times a second), and once more when they stop
        if final || (!rendering && CACurrentMediaTime() - lastRender > 0.3) { render() }
    }

    static func uiColor(_ c: AtlasPalette.RGB) -> UIColor { UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1) }

    // MARK: gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === pinch && (other === pan || other === move)) || (other === pinch && (g === pan || g === move))
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        if scratchMode {
            scratch(g)
            return
        }
        drag(g)
    }

    @objc private func moved(_ g: UIPanGestureRecognizer) { drag(g) }

    private func drag(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        projection.offsetX += Double(t.x)
        projection.offsetY += Double(t.y)
        projection = projection.clamped()
        changed(final: g.state == .ended || g.state == .cancelled)
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        let c = g.location(in: self)
        switch g.state {
        case .began, .changed:
            projection = projection.zoomed(by: Double(g.scale), at: Double(c.x), Double(c.y))
            g.scale = 1
            changed(final: false)
        default:
            changed(final: true)
        }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let c = g.location(in: self)
        onTap?(projection.point(Double(c.x), Double(c.y)))
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let c = g.location(in: self)
        projection = projection.zoomed(by: 2.2, at: Double(c.x), Double(c.y))
        changed(final: true)
    }

    // MARK: scratch

    private func scratch(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            let point = projection.point(Double(start.x), Double(start.y))
            if let card, !card.revealed, cardTarget?.outline.contains(point) == true {
                card.begin(at: start)
            } else if let target = scratchTarget?(point) {
                endCard()
                startCard(target)
                card?.begin(at: start)
            }
            card?.scratch(to: p)
        case .changed:
            card?.scratch(to: p)
        default:
            card?.end()
        }
    }

    private func startCard(_ t: AtlasScratchTarget) {
        guard let content else { return }
        let rings = t.outline.rings.filter { $0.count >= 3 }.map { ring in
            ring.map { pt -> CGPoint in let v = projection.view(pt); return CGPoint(x: v.x, y: v.y) }
        }
        let fillImage = AtlasScratchCard.fillImage(t.color, alpha: 1, rings: rings, scale: screenScale)
        guard let c = AtlasScratchCard(rings: rings, host: overlay, fx: fx, dark: content.dark, reduceMotion: reduceMotion,
                                       fill: fillImage) else { return }
        c.onRevealed = { [weak self] in
            guard let self, let target = self.cardTarget else { return }
            self.onScratched?(target)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1800))
                self?.endCard()
            }
        }
        card = c
        cardTarget = t
        cardProjection = projection
        render()
    }

    /// A card over `target` as if a finger had touched it (previews).
    func previewCard(_ target: AtlasScratchTarget, scratchedTo points: [CGPoint] = []) {
        endCard()
        startCard(target)
        if let first = points.first {
            card?.begin(at: first)
            for p in points.dropFirst() { card?.scratch(to: p) }
        }
    }

    private func endCard() {
        card?.remove()
        card = nil
        cardTarget = nil
        cardProjection = nil
    }

    /// Keeps the card on its place while the map moves.
    private func placeCard() {
        guard let card, let made = cardProjection else { return }
        let f = card.madeFrame
        let a = made.point(Double(f.minX), Double(f.minY)), b = made.point(Double(f.maxX), Double(f.maxY))
        let va = projection.view(a), vb = projection.view(b)
        card.place(CGRect(x: va.x, y: va.y, width: max(1, vb.x - va.x), height: max(1, vb.y - va.y)))
    }
}

/// The nowfrog flat map in SwiftUI.
struct AtlasFlatMap: UIViewRepresentable {
    let content: AtlasFlatContent?
    var interactive = true
    var scratchMode = false
    var reduceMotion = false
    var focus: AtlasBox?
    var onTap: ((AtlasPoint) -> Void)?
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?

    func makeUIView(context: Context) -> AtlasFlatMapView {
        let v = AtlasFlatMapView(frame: .zero)
        v.focus = focus
        update(v)
        return v
    }

    func updateUIView(_ v: AtlasFlatMapView, context: Context) { update(v) }

    private func update(_ v: AtlasFlatMapView) {
        v.onTap = onTap
        v.scratchTarget = scratchTarget
        v.onScratched = onScratched
        v.reduceMotion = reduceMotion
        v.interactive = interactive
        v.scratchMode = scratchMode
        if let content { v.show(content) }
    }
}

/// A place being scratched off on a map: its outline and the green that appears under the coating.
struct AtlasScratchTarget {
    let id: String
    let level: AtlasMark.Level
    let outline: AtlasOutline
    let color: AtlasPalette.RGB
}

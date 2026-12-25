import CoreText
import SwiftUI
import UIKit
import NowfrogCore

/// What a flat country map draws, all from the shapes (no map tiles, nothing leaves the phone): the neighbours in
/// grey, the country (grey or the accent), regions marked by hand, the visited units in their green (or flag), faint
/// borders of every unit of the pack once they are big enough, region and country borders, region names.
struct AtlasFlatContent: Sendable {
    struct Filled: Sendable {
        let outline: AtlasOutline
        let fill: AtlasPaint.Fill
    }

    let countryID: String
    /// What is drawn changes only with this (the paint, the pack, the flags).
    let key: String
    /// What is fitted into the view.
    let box: AtlasBox
    let country: AtlasOutline?
    let neighbours: [AtlasOutline]
    let countryFill: AtlasPaint.Fill
    let regions: [AtlasOutline]
    let markedRegions: [Filled]
    let units: [Filled]
    let allUnits: [AtlasOutline]
    let labels: [AtlasMapLabel]
    let flags: [String: AtlasImage]
    let dark: Bool

    @MainActor static func make(countryID: String, model: AtlasModel, paint: AtlasPaint) -> AtlasFlatContent? {
        guard let outlines = model.outlines else { return nil }
        let prefix = countryID + "."
        let pack = model.outlinesOfPack(countryID)
        let all = pack.map { outlines.adding($0) } ?? outlines
        let country = outlines.world.first { $0.id == countryID }
        let regions = all.regions.filter { $0.id.hasPrefix(prefix) }
        let units = all.units.filter { $0.id.hasPrefix(prefix) }
        let filled = units.compactMap { o in paint.unitFill(o.id).map { Filled(outline: o, fill: $0) } }
        let marked = regions.compactMap { o in paint.regionFill(o.id, country: countryID).map { Filled(outline: o, fill: $0) } }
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
        let names = model.regionNames()
        let labels = regions.compactMap { o in
            names[o.id].map { AtlasMapLabel(text: $0, point: o.labelPoint, kind: .region, box: o.mainBox) }
        }
        let fill = paint.countryFlag(countryID) ?? .color(paint.countryFill(countryID))
        let key = "\(countryID)|\(paint.cacheKey)|\(pack?.units.count ?? -1)|\(model.flags.count)|\(names.count)"
        return AtlasFlatContent(countryID: countryID, key: key, box: box, country: country, neighbours: neighbours,
                                countryFill: fill, regions: regions, markedRegions: marked, units: filled,
                                allUnits: pack?.units.filter { $0.id.hasPrefix(prefix) } ?? [], labels: labels,
                                flags: model.flags.compactMapValues { $0.cgImage.map(AtlasImage.init) }, dark: paint.dark)
    }

    /// The map for `projection`, `scale` pixels per point.
    func render(_ p: AtlasFlatProjection, scale: CGFloat, sea: AtlasPalette.RGB) -> AtlasImage? {
        let w = Int(CGFloat(p.width) * scale), h = Int(CGFloat(p.height) * scale)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        let view = CGRect(x: 0, y: 0, width: p.width, height: p.height)
        let visible = AtlasBox(west: p.point(0, 0).lon, south: p.point(0, p.height).lat, east: p.point(p.width, 0).lon,
                               north: p.point(0, 0).lat)
        let meets = { (b: AtlasBox) in visible.west > visible.east || b.intersects(visible) }
        func path(_ o: AtlasOutline) -> CGMutablePath {
            let path = CGMutablePath()
            for ring in o.rings where ring.count >= 3 {
                let pts = ring.map { pt -> CGPoint in let v = p.view(pt); return CGPoint(x: v.x, y: v.y) }
                path.addLines(between: pts)
                path.closeSubpath()
            }
            return path
        }
        func size(_ b: AtlasBox) -> CGFloat {
            let a = p.view(AtlasPoint(lon: b.west, lat: b.north)), c = p.view(AtlasPoint(lon: b.east, lat: b.south))
            return CGFloat(max(abs(c.x - a.x), abs(c.y - a.y)))
        }
        let cg = AtlasTextureRenderer.cg
        ctx.setFillColor(cg(sea, 1))
        ctx.fill(view)
        // neighbours, quiet
        let land = AtlasPalette.land(dark: dark)
        let border = AtlasPalette.border(dark: dark)
        ctx.setLineJoin(.round)
        for o in neighbours where meets(o.box) {
            let q = path(o)
            ctx.setFillColor(cg(land, 0.75))
            ctx.addPath(q)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(cg(border, 0.8))
            ctx.setLineWidth(0.8)
            ctx.addPath(q)
            ctx.strokePath()
        }
        if let country { fill(countryFill, path(country), ctx, p) }
        for r in markedRegions where meets(r.outline.box) { fill(r.fill, path(r.outline), ctx, p) }
        var flagged: [String: (CGMutablePath, AtlasBox)] = [:]
        for u in units where meets(u.outline.box) && size(u.outline.box) >= 0.5 {
            if case let .flag(iso2, box) = u.fill {
                let e = flagged[iso2] ?? (CGMutablePath(), box)
                e.0.addPath(path(u.outline))
                flagged[iso2] = e
            } else {
                fill(u.fill, path(u.outline), ctx, p)
            }
        }
        for (iso2, e) in flagged { fill(.flag(iso2: iso2, box: e.1), e.0, ctx, p) }
        // every unit's border once a unit is ~8 pt across, then the visited ones, regions, the country
        let faint = CGMutablePath()
        for o in allUnits where meets(o.box) && size(o.box) >= 8 { faint.addPath(path(o)) }
        stroke(faint, ctx, cg(border, dark ? 0.35 : 0.5), 0.5)
        let visitedPath = CGMutablePath()
        for u in units where meets(u.outline.box) && size(u.outline.box) >= 3 { visitedPath.addPath(path(u.outline)) }
        stroke(visitedPath, ctx, cg(border, dark ? 0.5 : 0.7), 0.6)
        let regionPath = CGMutablePath()
        for o in regions where meets(o.box) { regionPath.addPath(path(o)) }
        stroke(regionPath, ctx, cg(AtlasPalette.regionBorder(dark: dark), 0.95), 1)
        if let country { stroke(path(country), ctx, cg(border, 1), 1.6) }
        drawLabels(ctx, p, size)
        return ctx.makeImage().map(AtlasImage.init)
    }

    private func stroke(_ path: CGPath, _ ctx: CGContext, _ color: CGColor, _ width: CGFloat) {
        guard !path.isEmpty else { return }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private func fill(_ f: AtlasPaint.Fill, _ path: CGPath, _ ctx: CGContext, _ p: AtlasFlatProjection) {
        switch f {
        case .color(let c):
            ctx.setFillColor(AtlasTextureRenderer.cg(c, alpha: 1))
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        case .flag(let iso2, let box):
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip(using: .evenOdd)
            // the flag spans the country's flag box: the part showing is the part explored
            let a = p.view(AtlasPoint(lon: box.west, lat: box.north)), b = p.view(AtlasPoint(lon: box.east, lat: box.south))
            var r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
            if r.width < 1 || r.height < 1 || box.width > 180 { r = path.boundingBoxOfPath }
            if let img = flags[iso2]?.cg {
                ctx.translateBy(x: r.minX, y: r.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
            } else {
                ctx.setFillColor(AtlasTextureRenderer.cg(AtlasPalette.visitedCountry(dark: dark), alpha: 1))
                ctx.fill(r)
            }
            ctx.restoreGState()
        }
    }

    private func drawLabels(_ ctx: CGContext, _ p: AtlasFlatProjection, _ size: (AtlasBox) -> CGFloat) {
        var taken: [CGRect] = []
        let text = AtlasTextureRenderer.cg(AtlasPalette.label(dark: dark), alpha: 0.85)
        let halo = AtlasTextureRenderer.cg(AtlasPalette.labelHalo(dark: dark), alpha: 0.8)
        let font = CTFontCreateUIFontForLanguage(.system, 11, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        func line(_ s: String, _ attrs: [CFString: Any]) -> CTLine {
            var a: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            for (k, v) in attrs { a[NSAttributedString.Key(k as String)] = v }
            return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: a))
        }
        for l in labels.sorted(by: { $0.box.width * $0.box.height > $1.box.width * $1.box.height }) {
            let fill = line(l.text, [kCTForegroundColorAttributeName: text])
            let w = CGFloat(CTLineGetTypographicBounds(fill, nil, nil, nil))
            guard w < size(l.box) * 0.9 else { continue }
            let v = p.view(l.point)
            let r = CGRect(x: v.x - Double(w) / 2, y: v.y - 7, width: Double(w), height: 14).insetBy(dx: -4, dy: -2)
            guard r.intersects(CGRect(x: 0, y: 0, width: p.width, height: p.height)),
                  !taken.contains(where: { $0.intersects(r) }) else { continue }
            taken.append(r)
            let outline = line(l.text, [kCTStrokeColorAttributeName: halo, kCTStrokeWidthAttributeName: 24])
            ctx.saveGState()
            // the context is flipped (y down): flip the text back
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: v.x - Double(w) / 2, y: v.y + 4)
            CTLineDraw(outline, ctx)
            ctx.textPosition = CGPoint(x: v.x - Double(w) / 2, y: v.y + 4)
            CTLineDraw(fill, ctx)
            ctx.restoreGState()
        }
    }
}

/// A flat country map drawn from the shapes: a bitmap of the current view, moved and scaled by the fingers while they
/// are down and drawn again sharp when they stop. In the sheet it only takes taps; full screen it pans and zooms, and
/// in Scratch mode one finger scratches (a coating card over the place's outline) while two move the map.
final class AtlasFlatMapView: UIView, UIGestureRecognizerDelegate {
    var onTap: ((AtlasPoint) -> Void)?
    /// Scratch mode: what a finger at a point would scratch (nil: nothing to scratch there).
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?
    var reduceMotion = false

    private(set) var projection = AtlasFlatProjection(box: AtlasBox(west: -1, south: -1, east: 1, north: 1), width: 1, height: 1)
    private var content: AtlasFlatContent?
    private let image = CALayer()
    private var rendered: AtlasFlatProjection?
    private var renderTask: Task<Void, Never>?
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
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        image.anchorPoint = .zero
        image.contentsGravity = .resize
        layer.addSublayer(image)
        overlay.frame = bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlay)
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
        if refit || projection.width <= 1 {
            projection = AtlasFlatProjection(box: content.box, width: Double(bounds.width), height: Double(bounds.height))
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
        render()
    }

    private func updateGestures() {
        pan.isEnabled = interactive
        move.isEnabled = interactive && scratchMode
        pinch.isEnabled = interactive
        doubleTap.isEnabled = interactive && !scratchMode
        tap.isEnabled = !scratchMode
    }

    // MARK: drawing

    private var sea: AtlasPalette.RGB { AtlasPalette.oceanDeep(dark: content?.dark ?? false) }

    private func render() {
        guard let content, projection.width > 1 else { return }
        let p = projection, scale = traitCollection.displayScale, sea = self.sea
        renderTask?.cancel()
        renderTask = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { content.render(p, scale: scale, sea: sea) }.value
            guard let self, !Task.isCancelled, let made else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.image.contents = made.cg
            self.rendered = p
            self.updateTransform()
            CATransaction.commit()
        }
    }

    /// The last drawn bitmap moved to the current projection (both are a zoom and a move of the same fit).
    private func updateTransform() {
        guard let r = rendered else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        image.bounds = CGRect(x: 0, y: 0, width: r.width, height: r.height)
        image.position = .zero
        let s = projection.scale / r.scale
        let cx = projection.width / 2
        let cy = projection.height / 2
        let tx = cx + projection.offsetX - s * (cx + r.offsetX)
        let ty = cy + projection.offsetY - s * (cy + r.offsetY)
        image.setAffineTransform(CGAffineTransform(a: CGFloat(s), b: 0, c: 0, d: CGFloat(s), tx: CGFloat(tx), ty: CGFloat(ty)))
        CATransaction.commit()
        placeCard()
    }

    private func changed(final: Bool) {
        updateTransform()
        if final { render() }
    }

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
        let flags = content.flags.mapValues(\.cg)
        var flagRect: CGRect?
        if case let .flag(_, box) = t.fill {
            let a = projection.view(AtlasPoint(lon: box.west, lat: box.north))
            let b = projection.view(AtlasPoint(lon: box.east, lat: box.south))
            flagRect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
        }
        let fillImage = AtlasScratchCard.fillImage(t.fill, rings: rings, flagRect: flagRect, flags: flags,
                                                   scale: traitCollection.displayScale)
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

/// The flat map in SwiftUI.
struct AtlasFlatMap: UIViewRepresentable {
    let content: AtlasFlatContent?
    var interactive = true
    var scratchMode = false
    var reduceMotion = false
    var onTap: ((AtlasPoint) -> Void)?
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?

    func makeUIView(context: Context) -> AtlasFlatMapView {
        let v = AtlasFlatMapView(frame: .zero)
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

/// A place being scratched off on a flat map: its outline and what appears under the coating.
struct AtlasScratchTarget {
    let id: String
    let level: AtlasMark.Level
    let outline: AtlasOutline
    let fill: AtlasPaint.Fill
}

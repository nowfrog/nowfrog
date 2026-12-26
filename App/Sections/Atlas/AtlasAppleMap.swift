import MapKit
import SwiftUI
import UIKit
import os
import NowfrogCore

/// The shapes of one country map in Apple Maps' coordinates (map points), worked out off the main thread: every unit
/// of the pack, the regions and the country, each ring turned so outer rings go one way and holes the other (then a
/// non-zero fill of many shapes together is their union, and a shape added backwards cuts itself out).
final class AtlasMapGeometry: @unchecked Sendable {
    struct Shape {
        let id: String
        let rect: MKMapRect
        /// Outer rings positive, holes negative (signed area in map points).
        let rings: [[MKMapPoint]]
    }

    let units: [Shape]
    let regions: [Shape]
    let country: Shape?
    let visited: Set<String>
    let markedRegions: Set<String>
    let countryMarked: Bool
    let bounds: MKMapRect
    /// The middle latitude (map points per degree change with it).
    let latitude: Double
    let dark: Bool

    init(_ c: AtlasFlatContent) {
        units = c.allUnits.map(Self.shape)
        regions = c.regions.map(Self.shape)
        country = c.country.map(Self.shape)
        visited = c.visitedIDs
        markedRegions = Set(c.markedRegions.map(\.outline.id))
        countryMarked = c.countryMarked
        var b = Self.rect(c.box)
        for s in units + regions { b = b.union(s.rect) }
        if let country { b = b.union(country.rect) }
        bounds = b.insetBy(dx: -b.size.width * 0.05, dy: -b.size.height * 0.05)
        latitude = (c.box.south + c.box.north) / 2
        dark = c.dark
    }

    static func point(_ p: AtlasPoint) -> MKMapPoint {
        MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, min(85, p.lat)), longitude: p.lon))
    }

    static func rect(_ b: AtlasBox) -> MKMapRect {
        let a = point(AtlasPoint(lon: b.west, lat: b.north)), c = point(AtlasPoint(lon: b.east, lat: b.south))
        return MKMapRect(x: min(a.x, c.x), y: min(a.y, c.y), width: abs(c.x - a.x), height: abs(c.y - a.y))
    }

    static func area(_ ring: [MKMapPoint]) -> Double {
        guard ring.count >= 3 else { return 0 }
        var s = 0.0
        var j = ring.count - 1
        for i in 0..<ring.count {
            s += (ring[j].x - ring[i].x) * (ring[j].y + ring[i].y)
            j = i
        }
        return s / 2
    }

    static func shape(_ o: AtlasOutline) -> Shape {
        var rings: [[MKMapPoint]] = []
        for poly in o.polygons {
            var outer = poly.outer.map(point)
            if area(outer) < 0 { outer.reverse() }
            rings.append(outer)
            for h in poly.holes {
                var hole = h.map(point)
                if area(hole) > 0 { hole.reverse() }
                rings.append(hole)
            }
        }
        return Shape(id: o.id, rect: rect(o.box), rings: rings)
    }
}

/// The overlay that carries the coating and the faint unit borders (one per country map).
final class AtlasShapesOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let geometry: AtlasMapGeometry
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(_ g: AtlasMapGeometry) {
        geometry = g
        boundingMapRect = g.bounds
        coordinate = MKMapPoint(x: g.bounds.midX, y: g.bounds.midY).coordinate
    }
}

/// Draws, tile by tile (MapKit calls it off the main thread), the silver coating over the unexplored land in Scratch
/// mode and the faint borders of every unit big enough on screen. The coating's land follows the zoom like the nowfrog
/// map (`AtlasFlatDetail.land`: the country, its regions or each unit), less the visited places and the one being
/// scratched (its card covers it).
final class AtlasShapesRenderer: MKOverlayRenderer, @unchecked Sendable {
    struct State: Sendable {
        var scratch = false
        var excluded: String?
    }

    private let geometry: AtlasMapGeometry
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ overlay: AtlasShapesOverlay) {
        geometry = overlay.geometry
        super.init(overlay: overlay)
    }

    func set(_ s: State) {
        let changed = state.withLock { old -> Bool in
            let differs = old.scratch != s.scratch || old.excluded != s.excluded
            old = s
            return differs
        }
        if changed { setNeedsDisplay() }
    }

    nonisolated override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        let s = state.withLock { $0 }
        let g = geometry
        let o = g.bounds.origin
        let tile = mapRect.insetBy(dx: -mapRect.size.width * 0.05, dy: -mapRect.size.height * 0.05)
        let tileRect = CGRect(x: mapRect.origin.x - o.x, y: mapRect.origin.y - o.y, width: mapRect.size.width,
                              height: mapRect.size.height)
        let pt = 1 / Double(max(zoomScale, 1e-12))  // map points per screen point
        func add(_ shape: AtlasMapGeometry.Shape, to path: CGMutablePath, reversed: Bool = false) {
            for ring in shape.rings where ring.count >= 3 {
                let pts = ring.map { CGPoint(x: $0.x - o.x, y: $0.y - o.y) }
                path.addLines(between: reversed ? pts.reversed() : pts)
                path.closeSubpath()
            }
        }
        if s.scratch, !g.countryMarked {
            // device pixels per degree of latitude here (map points per degree grow as 1 / cos(lat))
            let perDegree = MKMapSize.world.width / 360 / max(cos(g.latitude * .pi / 180), 0.1)
            let px = perDegree * Double(zoomScale) * 3
            let land = AtlasFlatDetail.land(pixelsPerDegree: px, hasRegions: !g.regions.isEmpty, hasUnits: !g.units.isEmpty)
            let path = CGMutablePath()
            switch land {
            case .units:
                for u in g.units where u.rect.intersects(tile) && !g.visited.contains(u.id) && u.id != s.excluded {
                    add(u, to: path)
                }
            case .regions, .world:
                if land == .regions {
                    for r in g.regions where r.rect.intersects(tile) && !g.markedRegions.contains(r.id) { add(r, to: path) }
                } else if let c = g.country {
                    add(c, to: path)
                }
                // cut out what is visited and the place under its card
                for u in g.units where u.rect.intersects(tile) && (g.visited.contains(u.id) || u.id == s.excluded) {
                    add(u, to: path, reversed: true)
                }
                if g.units.isEmpty, let c = g.country, c.id == s.excluded { add(c, to: path, reversed: true) }
            }
            if !path.isEmpty {
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip(using: .winding)
                let sheen = g.country.map { c in
                    CGRect(x: c.rect.origin.x - o.x, y: c.rect.origin.y - o.y, width: c.rect.size.width, height: c.rect.size.height)
                } ?? CGRect(x: 0, y: 0, width: g.bounds.size.width, height: g.bounds.size.height)
                AtlasCoating.paint(ctx, clip: CGPath(rect: tileRect, transform: nil), bounds: tileRect, dark: g.dark,
                                   grainSize: CGFloat(90 * pt), sheen: sheen)
                ctx.restoreGState()
            }
        }
        // faint borders of every unit a few points across
        let borders = CGMutablePath()
        let minSide = 8 * pt
        for u in g.units where u.rect.intersects(tile) && max(u.rect.size.width, u.rect.size.height) >= minSide {
            add(u, to: borders)
        }
        if !borders.isEmpty {
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(g.dark ? CGColor(gray: 1, alpha: 0.32) : CGColor(gray: 0.25, alpha: 0.32))
            ctx.setLineWidth(CGFloat(0.6 * pt))
            ctx.addPath(borders)
            ctx.strokePath()
        }
    }
}

/// The country map on Apple Maps: Apple's map (muted, flat, no points of interest) with Apple's names, roads and zoom,
/// and only our shapes on top: the visited units in the accent green at ~45 % (MKMultiPolygon, holes kept), thin
/// region borders, the faint borders of every unit and, in Scratch mode, the silver coating over the unexplored land.
/// Nothing is sent anywhere but Apple's tile requests: no geocoding, no search. In Scratch mode one finger scratches
/// (a coating card over the place, projected with the map's own conversion, a €2 coin under the finger) and two fingers
/// move and zoom the map.
final class AtlasAppleMapView: UIView, MKMapViewDelegate, UIGestureRecognizerDelegate {
    var onTap: ((AtlasPoint) -> Void)?
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?
    var reduceMotion = false
    var focus: AtlasBox? {
        didSet { if focus != oldValue { pendingFit = true } }
    }

    let map = MKMapView(frame: .zero)
    private let overlay = AtlasOverlayView(frame: .zero)
    private let fx = AtlasScratchFX()
    private var content: AtlasFlatContent?
    private var pendingFit = true
    private var shapes: AtlasShapesOverlay?
    private weak var shapesRenderer: AtlasShapesRenderer?
    private var overlays: [MKOverlay] = []
    /// The fill opacity of each visited overlay (grouped by how green they are), by identity.
    private var visitedAlpha: [ObjectIdentifier: CGFloat] = [:]
    private var buildTask: Task<Void, Never>?
    private let scratchPan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private var card: AtlasScratchCard?
    private var cardTarget: AtlasScratchTarget?
    /// The card's frame when made, in map points (Mercator is linear in them: the card follows the map exactly).
    private var cardMapRect: MKMapRect?

    var scratchMode = false {
        didSet {
            guard scratchMode != oldValue else { return }
            scratchPan.isEnabled = scratchMode
            tap.isEnabled = !scratchMode
            setMapPansNeedTwoFingers(scratchMode)
            if !scratchMode { endCard() }
            updateRenderer()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        map.frame = bounds
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.showsUserLocation = false
        map.showsCompass = false
        map.delegate = self
        addSubview(map)
        overlay.frame = bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlay)
        fx.attach(to: overlay)
        scratchPan.addTarget(self, action: #selector(scratched(_:)))
        scratchPan.maximumNumberOfTouches = 1
        scratchPan.delegate = self
        scratchPan.isEnabled = false
        map.addGestureRecognizer(scratchPan)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        map.addGestureRecognizer(doubleTap)
        tap.addTarget(self, action: #selector(tapped(_:)))
        tap.require(toFail: doubleTap)
        tap.delegate = self
        map.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ content: AtlasFlatContent) {
        guard content.key != self.content?.key else { return }
        let refit = self.content?.countryID != content.countryID
        self.content = content
        fx.dark = content.dark
        overrideUserInterfaceStyle = content.dark ? .dark : .light
        if refit { pendingFit = true }
        fit()
        buildTask?.cancel()
        buildTask = Task { [weak self] in
            let geometry = await Task.detached(priority: .userInitiated) { AtlasMapGeometry(content) }.value
            guard let self, !Task.isCancelled else { return }
            self.install(content, geometry)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
    }

    private func fit() {
        guard pendingFit, let content, bounds.width > 1, bounds.height > 1 else { return }
        pendingFit = false
        let rect = AtlasMapGeometry.rect(focus ?? content.box)
        map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 96, left: 16, bottom: 24, right: 16), animated: false)
    }

    private func install(_ c: AtlasFlatContent, _ g: AtlasMapGeometry) {
        map.removeOverlays(overlays)
        overlays = []
        visitedAlpha = [:]
        let shapes = AtlasShapesOverlay(g)
        self.shapes = shapes
        overlays.append(shapes)
        // visited units, four shades of the accent: deeper with more days
        var buckets: [[MKPolygon]] = [[], [], [], []]
        let light = AtlasPalette.mapGreen(level: 0.25, dark: c.dark), deep = AtlasPalette.mapGreen(level: 1, dark: c.dark)
        for u in c.units {
            let t = (u.color.g - light.g) / max(deep.g - light.g, 1e-6)
            let i = max(0, min(3, Int((abs(t) * 4).rounded(.down))))
            buckets[i] += Self.polygons(u.outline)
        }
        for (i, polys) in buckets.enumerated() where !polys.isEmpty {
            let o = MKMultiPolygon(polys)
            visitedAlpha[ObjectIdentifier(o)] = 0.38 + CGFloat(i) * 0.07
            overlays.append(o)
        }
        let marked = c.markedRegions.flatMap { Self.polygons($0.outline) } + (c.countryMarked ? c.country.map(Self.polygons) ?? [] : [])
        if !marked.isEmpty {
            let o = MKMultiPolygon(marked)
            visitedAlpha[ObjectIdentifier(o)] = 0.22
            overlays.append(o)
        }
        let lines = c.regions.flatMap { r in
            r.rings.filter { $0.count >= 3 }.map { ring -> MKPolyline in
                var pts = ring.map(AtlasMapGeometry.point)
                pts.append(pts[0])
                return MKPolyline(points: pts, count: pts.count)
            }
        }
        if !lines.isEmpty { overlays.append(MKMultiPolyline(lines)) }
        map.addOverlays(overlays, level: .aboveRoads)
        updateRenderer()
    }

    static func polygons(_ o: AtlasOutline) -> [MKPolygon] {
        o.polygons.map { p in
            let outer = p.outer.map(AtlasMapGeometry.point)
            let holes = p.holes.map { h -> MKPolygon in
                let pts = h.map(AtlasMapGeometry.point)
                return MKPolygon(points: pts, count: pts.count)
            }
            return MKPolygon(points: outer, count: outer.count, interiorPolygons: holes)
        }
    }

    private func updateRenderer() {
        shapesRenderer?.set(AtlasShapesRenderer.State(scratch: scratchMode,
                                                      excluded: card?.revealed == false ? cardTarget?.id : nil))
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        let accent = UIColor(red: AtlasPalette.accent.r, green: AtlasPalette.accent.g, blue: AtlasPalette.accent.b, alpha: 1)
        let dark = content?.dark ?? false
        switch overlay {
        case let o as AtlasShapesOverlay:
            let r = AtlasShapesRenderer(o)
            shapesRenderer = r
            r.set(AtlasShapesRenderer.State(scratch: scratchMode, excluded: card?.revealed == false ? cardTarget?.id : nil))
            return r
        case let o as MKMultiPolygon:
            let r = MKMultiPolygonRenderer(multiPolygon: o)
            let alpha = visitedAlpha[ObjectIdentifier(o)] ?? 0.45
            r.fillColor = (dark ? UIColor(red: 0.3, green: 0.78, blue: 0.45, alpha: 1) : accent).withAlphaComponent(alpha)
            r.strokeColor = accent.withAlphaComponent(0.85)
            r.lineWidth = 0.8
            return r
        case let o as MKMultiPolyline:
            let r = MKMultiPolylineRenderer(multiPolyline: o)
            r.strokeColor = dark ? UIColor(white: 1, alpha: 0.5) : UIColor(white: 0.2, alpha: 0.5)
            r.lineWidth = 1.2
            return r
        default:
            return MKOverlayRenderer(overlay: overlay)
        }
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { placeCard() }

    // MARK: gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // our taps alongside MapKit's own (its double tap still zooms); the scratch never with a map pan
        g === tap || g === doubleTap
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === scratchPan else { return true }
        let p = g.location(in: map)
        let point = atlasPoint(p)
        if let card, !card.revealed, cardTarget?.outline.contains(point) == true { return true }
        return scratchTarget?(point) != nil
    }

    /// In Scratch mode MapKit's own pans need two fingers (one finger scratches).
    private func setMapPansNeedTwoFingers(_ two: Bool) {
        func visit(_ v: UIView) {
            for g in v.gestureRecognizers ?? [] {
                if let p = g as? UIPanGestureRecognizer, p !== scratchPan { p.minimumNumberOfTouches = two ? 2 : 1 }
            }
            v.subviews.forEach(visit)
        }
        visit(map)
    }

    private func atlasPoint(_ p: CGPoint) -> AtlasPoint {
        let c = map.convert(p, toCoordinateFrom: map)
        return AtlasPoint(lon: c.longitude, lat: c.latitude)
    }

    private func viewPoint(_ p: AtlasPoint) -> CGPoint {
        map.convert(CLLocationCoordinate2D(latitude: max(-85, min(85, p.lat)), longitude: p.lon), toPointTo: overlay)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        onTap?(atlasPoint(g.location(in: map)))
    }

    @objc private func scratched(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: overlay)
        switch g.state {
        case .began:
            let t = g.translation(in: overlay)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            let point = atlasPoint(map.convert(start, from: overlay))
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

    // MARK: the card

    private func startCard(_ t: AtlasScratchTarget) {
        guard let content else { return }
        let rings = t.outline.rings.filter { $0.count >= 3 }.map { ring -> [CGPoint] in
            let step = max(1, ring.count / 1500)
            return stride(from: 0, to: ring.count, by: step).map { viewPoint(ring[$0]) }
        }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        let fill = AtlasScratchCard.fillImage(t.color, alpha: 0.6, rings: rings, scale: scale)
        guard let c = AtlasScratchCard(rings: rings, host: overlay, fx: fx, dark: content.dark, reduceMotion: reduceMotion,
                                       fill: fill) else { return }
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
        let f = c.madeFrame
        let a = MKMapPoint(map.convert(CGPoint(x: f.minX, y: f.minY), toCoordinateFrom: overlay))
        let b = MKMapPoint(map.convert(CGPoint(x: f.maxX, y: f.maxY), toCoordinateFrom: overlay))
        cardMapRect = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        updateRenderer()
    }

    /// A card over `target` as if a finger had touched it (previews).
    func previewCard(_ target: AtlasScratchTarget) {
        endCard()
        startCard(target)
    }

    private func endCard() {
        card?.remove()
        card = nil
        cardTarget = nil
        cardMapRect = nil
        updateRenderer()
    }

    private func placeCard() {
        guard let card, let r = cardMapRect else { return }
        let a = map.convert(MKMapPoint(x: r.minX, y: r.minY).coordinate, toPointTo: overlay)
        let b = map.convert(MKMapPoint(x: r.maxX, y: r.maxY).coordinate, toPointTo: overlay)
        card.place(CGRect(x: a.x, y: a.y, width: max(1, b.x - a.x), height: max(1, b.y - a.y)))
    }
}

/// The Apple Maps country map in SwiftUI.
struct AtlasAppleMap: UIViewRepresentable {
    let content: AtlasFlatContent?
    var scratchMode = false
    var reduceMotion = false
    var focus: AtlasBox?
    var onTap: ((AtlasPoint) -> Void)?
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?

    func makeUIView(context: Context) -> AtlasAppleMapView {
        let v = AtlasAppleMapView(frame: .zero)
        v.focus = focus
        update(v)
        return v
    }

    func updateUIView(_ v: AtlasAppleMapView, context: Context) { update(v) }

    private func update(_ v: AtlasAppleMapView) {
        v.onTap = onTap
        v.scratchTarget = scratchTarget
        v.onScratched = onScratched
        v.reduceMotion = reduceMotion
        v.scratchMode = scratchMode
        if let content { v.show(content) }
    }
}

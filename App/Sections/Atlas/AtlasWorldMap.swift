import MapKit
import SwiftUI
import UIKit
import os
import NowfrogCore

// Atlas v4: one continuous map of the whole world. Apple Maps (MapKit's own 3D globe far out, street level close in)
// with every visited place of every country drawn on top by one tile renderer, at the detail the zoom shows: visited
// countries tinted far out, the visited units (comuni, counties, Kreise) in green as soon as they are big enough to
// see, the borders of every unit of the country packs close in, and in Scratch mode the silver coating over the
// unexplored land. MapKit only renders these shapes: no geocoding, no search, nothing of ours is sent anywhere.

/// Every shape the map can draw, in map points, worked out off the main thread: the world's countries, the regions and
/// units of atlas.json (the visited ones) and of every loaded country pack (all of them). Each ring is turned so outer
/// rings go one way and holes the other (a non-zero fill of many shapes together is their union, a shape added
/// backwards cuts itself out) and made continuous across the antimeridian (`shifts`: where else it is drawn).
final class AtlasWorldGeometry: @unchecked Sendable {
    struct Shape: Sendable {
        let id: String
        let country: String
        let rect: MKMapRect
        let rings: [[MKMapPoint]]
        /// Horizontal shifts (map points) at which the shape is also drawn: 0, and ± the world's width across 180°.
        let shifts: [Double]
    }

    let countries: [Shape]
    let regions: [Shape]
    let units: [Shape]
    /// By country: its regions and units, and whether they are complete (a pack: every unit, not only the visited).
    let regionsOf: [String: [Int]]
    let unitsOf: [String: [Int]]
    let packCountries: Set<String>
    let key: String

    init(outlines: AtlasOutlines, packs: [String: AtlasOutlines], key: String) {
        self.key = key
        countries = outlines.world.map { Self.shape($0, country: $0.id) }
        var regions: [Shape] = [], units: [Shape] = []
        var seenRegions = Set<String>(), seenUnits = Set<String>()
        for (c, p) in packs.sorted(by: { $0.key < $1.key }) {
            for r in p.regions where seenRegions.insert(r.id).inserted { regions.append(Self.shape(r, country: c)) }
            for u in p.units where seenUnits.insert(u.id).inserted { units.append(Self.shape(u, country: c)) }
        }
        for r in outlines.regions where seenRegions.insert(r.id).inserted {
            regions.append(Self.shape(r, country: String(r.id.prefix(3))))
        }
        for u in outlines.units where seenUnits.insert(u.id).inserted {
            units.append(Self.shape(u, country: String(u.id.prefix(3))))
        }
        self.regions = regions
        self.units = units
        regionsOf = Dictionary(grouping: regions.indices, by: { regions[$0].country })
        unitsOf = Dictionary(grouping: units.indices, by: { units[$0].country })
        packCountries = Set(packs.filter { !$0.value.units.isEmpty }.keys)
    }

    static let worldWidth = MKMapSize.world.width

    /// A point in map points; longitudes past ±180 go on past the world's edge (continuous rings).
    static func point(_ p: AtlasPoint) -> MKMapPoint {
        let y = MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, min(85, p.lat)), longitude: 0)).y
        return MKMapPoint(x: (p.lon + 180) / 360 * worldWidth, y: y)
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

    static func shape(_ o: AtlasOutline, country: String) -> Shape {
        var rings: [[MKMapPoint]] = []
        var shifts: Set<Double> = [0]
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        func add(_ ring: [AtlasPoint], outer: Bool) {
            let u = AtlasWorldMap.unwrapped(ring)
            var pts = u.ring.map(point)
            guard pts.count >= 3 else { return }
            if (area(pts) < 0) == outer { pts.reverse() }
            for p in pts {
                x0 = min(x0, p.x); x1 = max(x1, p.x); y0 = min(y0, p.y); y1 = max(y1, p.y)
            }
            for s in u.shifts { shifts.insert(s / 360 * worldWidth) }
            rings.append(pts)
        }
        for poly in o.polygons {
            add(poly.outer, outer: true)
            for h in poly.holes { add(h, outer: false) }
        }
        let rect = x0.isFinite ? MKMapRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : MKMapRect.null
        return Shape(id: o.id, country: country, rect: rect, rings: rings, shifts: shifts.sorted())
    }
}

/// What is visited (and how green), what is marked, and the Scratch mode's state: cheap to change (a reveal step, a
/// mark, the year filter) without touching the geometry.
struct AtlasWorldPaint: Sendable, Equatable {
    var visitedCountries: Set<String> = []
    var markedCountries: Set<String> = []
    var markedRegions: Set<String> = []
    /// Visited units: their shade, 0 (one day) … 3 (many days).
    var unitShades: [String: Int] = [:]
    var dark = false
    var scratch = false
    /// The place under a scratch card: the card covers it, the map shows it uncoated.
    var excluded: String?

    init() {}

    /// The paint of `file` (the year filter applied): visited places always in the maps' green, never a flag.
    init(file: AtlasFile, year: Int?, dark: Bool) {
        let paint = AtlasPaint(file: file, year: year, style: .green, dark: dark)
        let stats = paint.stats
        visitedCountries = Set(stats.countries.map(\.id))
        markedCountries = year == nil ? Set(file.markedCountries) : []
        markedRegions = paint.regionsMarked
        for u in file.units where stats.visitedUnits.contains(u.id) {
            let level = AtlasShade.level(days: u.days(in: year).count, photos: u.photos.count, manual: u.manual)
            unitShades[u.id] = Self.shade(level)
        }
        self.dark = dark
    }

    static func shade(_ level: Double) -> Int { max(0, min(3, Int(((level - 0.25) / 0.75 * 4).rounded(.down)))) }

    static func green(shade: Int, dark: Bool) -> AtlasPalette.RGB {
        AtlasPalette.mapGreen(level: 0.25 + 0.25 * Double(shade), dark: dark)
    }

    func visited(_ unit: String) -> Bool { unitShades[unit] != nil }
}

/// The one overlay: the whole world.
final class AtlasWorldOverlay: NSObject, MKOverlay, @unchecked Sendable {
    let boundingMapRect = MKMapRect.world
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
}

/// Draws the world's visited places tile by tile (MapKit calls it off the main thread, several tiles at once), only
/// what meets the tile and is big enough on screen to see, so the map stays smooth with tens of thousands of units.
final class AtlasWorldRenderer: MKOverlayRenderer, @unchecked Sendable {
    private struct State: Sendable {
        var geometry: AtlasWorldGeometry?
        var paint = AtlasWorldPaint()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(geometry: AtlasWorldGeometry) {
        state.withLock { $0.geometry = geometry }
        setNeedsDisplay()
    }

    func set(paint: AtlasWorldPaint) {
        let changed = state.withLock { s -> Bool in
            let differs = s.paint != paint
            s.paint = paint
            return differs
        }
        if changed { setNeedsDisplay() }
    }

    nonisolated override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        let (geometry, s) = state.withLock { ($0.geometry, $0.paint) }
        guard let g = geometry else { return }
        Self.draw(g, s, mapRect: mapRect, zoomScale: Double(zoomScale), ctx: ctx)
    }

    /// The drawing, in map points (the overlay is the whole world: renderer points are map points). Also used by the
    /// previews.
    nonisolated static func draw(_ g: AtlasWorldGeometry, _ s: AtlasWorldPaint, mapRect: MKMapRect, zoomScale: Double,
                                 ctx: CGContext) {
        let tile = mapRect.insetBy(dx: -mapRect.size.width * 0.05, dy: -mapRect.size.height * 0.05)
        let pt = 1 / max(zoomScale, 1e-12)  // map points per screen point
        let minSize = AtlasWorldMap.minimumShapePoints * pt
        func size(_ sh: AtlasWorldGeometry.Shape) -> Double { max(sh.rect.size.width, sh.rect.size.height) }
        /// The shifts at which `sh` meets the tile.
        func shifts(_ sh: AtlasWorldGeometry.Shape) -> [Double] {
            sh.shifts.filter { sh.rect.offsetBy(dx: $0, dy: 0).intersects(tile) }
        }
        func add(_ sh: AtlasWorldGeometry.Shape, to path: CGMutablePath, reversed: Bool = false) {
            for dx in shifts(sh) {
                for ring in sh.rings {
                    let pts = ring.map { CGPoint(x: $0.x + dx, y: $0.y) }
                    path.addLines(between: reversed ? pts.reversed() : pts)
                    path.closeSubpath()
                }
            }
        }
        func fill(_ path: CGPath, _ c: AtlasPalette.RGB, _ alpha: Double) {
            guard !path.isEmpty, alpha > 0.005 else { return }
            ctx.addPath(path)
            ctx.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha))
            ctx.fillPath(using: .winding)
        }
        func stroke(_ path: CGPath, _ color: CGColor, _ width: Double) {
            guard !path.isEmpty else { return }
            ctx.addPath(path)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(CGFloat(width * pt))
            ctx.strokePath()
        }
        ctx.setLineJoin(.round)
        let dark = s.dark
        let countriesHere = g.countries.filter { !shifts($0).isEmpty }

        // 1. visited countries: a light tint far out, where their units are specks
        for c in countriesHere where s.visitedCountries.contains(c.id) || s.markedCountries.contains(c.id) {
            var alpha = AtlasWorldMap.countryTint(screenWidth: c.rect.size.width * zoomScale)
            if s.markedCountries.contains(c.id) { alpha = max(alpha, 0.3) }
            let p = CGMutablePath()
            add(c, to: p)
            fill(p, AtlasPalette.mapGreen(level: 0.25, dark: dark), alpha)
        }

        // 2. regions marked as a whole
        let marked = CGMutablePath()
        for r in g.regions where s.markedRegions.contains(r.id) && size(r) >= minSize { add(r, to: marked) }
        fill(marked, AtlasPalette.mapGreen(level: 0.25, dark: dark), 0.35)

        // 3. visited units, four shades of green, deeper with more days
        var shades = [CGMutablePath(), CGMutablePath(), CGMutablePath(), CGMutablePath()]
        let edges = CGMutablePath()
        for u in g.units {
            guard let shade = s.unitShades[u.id], size(u) >= minSize, !shifts(u).isEmpty else { continue }
            add(u, to: shades[shade])
            if size(u) >= 4 * pt { add(u, to: edges) }
        }
        for (i, p) in shades.enumerated() {
            fill(p, AtlasWorldPaint.green(shade: i, dark: dark), 0.55 + 0.07 * Double(i))
        }

        // 4. Scratch mode: the coating over the unexplored land of every country here
        if s.scratch {
            drawCoating(g, s, countries: countriesHere, tile: tile, zoomScale: zoomScale, ctx: ctx, add: add)
        }

        // 5. borders: every unit of a pack once it is a few points across, the visited ones, the regions
        let faint = CGMutablePath()
        for c in countriesHere where g.packCountries.contains(c.id) && c.rect.size.width * zoomScale > 200 {
            for i in g.unitsOf[c.id] ?? [] where size(g.units[i]) >= 8 * pt { add(g.units[i], to: faint) }
        }
        stroke(faint, dark ? CGColor(gray: 1, alpha: 0.3) : CGColor(gray: 0.25, alpha: 0.3), 0.6)
        let edge = AtlasPalette.mapGreen(level: 1, dark: dark)
        stroke(edges, CGColor(srgbRed: edge.r, green: edge.g, blue: edge.b, alpha: 0.85), 0.8)
        let regionLines = CGMutablePath()
        for c in countriesHere where c.rect.size.width * zoomScale > 260 {
            for i in g.regionsOf[c.id] ?? [] where size(g.regions[i]) >= 24 * pt { add(g.regions[i], to: regionLines) }
        }
        stroke(regionLines, dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0.2, alpha: 0.5), 1.2)
    }

    /// The silver coating: per country, its land at the layer exact at this zoom (`AtlasFlatDetail.land`: the country,
    /// its regions or each unit of its pack), less what is visited and the place under a scratch card.
    nonisolated private static func drawCoating(_ g: AtlasWorldGeometry, _ s: AtlasWorldPaint,
                                                countries: [AtlasWorldGeometry.Shape], tile: MKMapRect,
                                                zoomScale: Double, ctx: CGContext,
                                                add: (AtlasWorldGeometry.Shape, CGMutablePath, Bool) -> Void) {
        let path = CGMutablePath()
        var sheen = MKMapRect.null
        for c in countries where !s.markedCountries.contains(c.id) {
            let units = (g.unitsOf[c.id] ?? []).map { g.units[$0] }
            let complete = g.packCountries.contains(c.id)
            let regions = complete ? (g.regionsOf[c.id] ?? []).map { g.regions[$0] } : []
            // device pixels per degree of latitude here (map points per degree grow as 1 / cos(lat))
            let lat = MKMapPoint(x: c.rect.midX, y: c.rect.midY).coordinate.latitude
            let perDegree = AtlasWorldGeometry.worldWidth / 360 / max(cos(lat * .pi / 180), 0.1)
            let land = AtlasFlatDetail.land(pixelsPerDegree: perDegree * zoomScale * 3, hasRegions: !regions.isEmpty,
                                            hasUnits: complete)
            switch land {
            case .units:
                for u in units where !s.visited(u.id) && u.id != s.excluded && u.rect.intersects(tile) { add(u, path, false) }
            case .regions, .world:
                if land == .regions {
                    for r in regions where !s.markedRegions.contains(r.id) && r.rect.intersects(tile) { add(r, path, false) }
                } else if c.id != s.excluded {
                    add(c, path, false)
                }
                for u in units where (s.visited(u.id) || u.id == s.excluded) && u.rect.intersects(tile) { add(u, path, true) }
            }
            sheen = sheen.union(c.rect)
        }
        guard !path.isEmpty else { return }
        let pt = 1 / max(zoomScale, 1e-12)
        let area = CGRect(x: tile.origin.x, y: tile.origin.y, width: tile.size.width, height: tile.size.height)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip(using: .winding)
        AtlasCoating.paint(ctx, clip: CGPath(rect: area, transform: nil), bounds: area, dark: s.dark,
                           grainSize: CGFloat(90 * pt),
                           sheen: CGRect(x: sheen.origin.x, y: sheen.origin.y, width: sheen.size.width, height: sheen.size.height))
        ctx.restoreGState()
    }
}

/// A place being scratched off on the map: its outline and the green that appears under the coating.
struct AtlasScratchTarget {
    let id: String
    let level: AtlasMark.Level
    let outline: AtlasOutline
    let color: AtlasPalette.RGB
}

/// The world map: Apple's map (muted, no points of interest, the 3D globe far out) with our one overlay on top.
/// Scratching (Scratch mode, or a place of the reveal): one finger scratches a coating card laid exactly on the place
/// (projected with the map's own conversion and kept there as the map moves), a €2 coin under the finger; two fingers
/// move and zoom the map.
final class AtlasWorldMapView: UIView, MKMapViewDelegate, UIGestureRecognizerDelegate {
    var onTap: ((AtlasPoint) -> Void)?
    /// The map moved: the point at the centre and how many degrees of longitude are in view.
    var onMoved: ((AtlasPoint, Double) -> Void)?
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?
    var reduceMotion = false
    /// Room kept free at the top and bottom (the header, the cards) when the map frames a place.
    var framePadding = UIEdgeInsets(top: 150, left: 24, bottom: 220, right: 24)

    let map = MKMapView(frame: .zero)
    private let overlayView = AtlasOverlayView(frame: .zero)
    private let fx = AtlasScratchFX()
    private let world = AtlasWorldOverlay()
    private var renderer: AtlasWorldRenderer?
    private var geometry: AtlasWorldGeometry?
    private var paint = AtlasWorldPaint()
    private var geometryTask: Task<Void, Never>?
    private let scratchPan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private var card: AtlasScratchCard?
    private var cardTarget: AtlasScratchTarget?
    /// The card's frame when made, in map points (Mercator is linear in them: the card follows the map exactly).
    private var cardMapRect: MKMapRect?
    /// A reveal card is up: it takes the one-finger scratch, wherever the finger starts.
    private var revealing = false
    private var flights: [CheckedContinuation<Void, Never>] = []
    private var startedAtHome = false

    var scratchMode = false {
        didSet {
            guard scratchMode != oldValue else { return }
            if !scratchMode, !revealing { endCard() }
            updateGestures()
            updatePaint()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        map.frame = bounds
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // realistic elevation: MapKit's own 3D globe when zoomed out, so the world and a street are one zoom
        let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.showsUserLocation = false
        map.showsCompass = false
        map.delegate = self
        addSubview(map)
        overlayView.frame = bounds
        overlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlayView)
        fx.attach(to: overlayView)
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
        map.addOverlay(world, level: .aboveRoads)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !startedAtHome, bounds.width > 1 else { return }
        startedAtHome = true
        goHome(animated: false)
    }

    /// The whole globe, Italy in the middle.
    func goHome(animated: Bool = true) {
        let home = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: 42, longitude: 12.5),
                               fromDistance: 16_000_000, pitch: 0, heading: 0)
        map.setCamera(home, animated: animated && !reduceMotion)
    }

    // MARK: content

    /// New shapes (a pack loaded, new outlines): the geometry is worked out off the main thread.
    func show(outlines: AtlasOutlines, packs: [String: AtlasOutlines], key: String) {
        guard key != geometry?.key, geometryTask == nil || key != pendingKey else { return }
        pendingKey = key
        geometryTask?.cancel()
        geometryTask = Task { [weak self] in
            let g = await Task.detached(priority: .userInitiated) {
                AtlasWorldGeometry(outlines: outlines, packs: packs, key: key)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.geometry = g
            self.renderer?.set(geometry: g)
            self.geometryTask = nil
        }
    }

    private var pendingKey: String?

    /// What is visited and how green (the year filter, a mark, a step of the reveal).
    func show(paint p: AtlasWorldPaint) {
        var p = p
        p.scratch = paint.scratch
        p.excluded = paint.excluded
        guard p != paint else { return }
        paint = p
        fx.dark = p.dark
        overrideUserInterfaceStyle = p.dark ? .dark : .light
        updatePaint()
    }

    private func updatePaint() {
        paint.scratch = scratchMode && !revealing
        paint.excluded = card?.revealed == false ? cardTarget?.id : nil
        renderer?.set(paint: paint)
    }

    private func updateGestures() {
        let scratching = scratchMode || revealing
        scratchPan.isEnabled = scratching
        tap.isEnabled = !scratching
        setMapPansNeedTwoFingers(scratching)
    }

    // MARK: camera

    /// Flies to `box` (the place filling the space between the header and the cards); returns once there.
    func fly(to box: AtlasBox) async {
        let rect = AtlasWorldGeometry.rect(box)
        let animated = window != nil && !reduceMotion
        map.setVisibleMapRect(rect, edgePadding: framePadding, animated: animated)
        guard animated else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            flights.append(c)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                self?.landed()
            }
        }
    }

    private func landed() {
        let f = flights
        flights = []
        f.forEach { $0.resume() }
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard overlay === world else { return MKOverlayRenderer(overlay: overlay) }
        let r = AtlasWorldRenderer(overlay: overlay)
        if let geometry { r.set(geometry: geometry) }
        r.set(paint: paint)
        renderer = r
        return r
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { placeCard() }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        placeCard()
        landed()
        let c = mapView.centerCoordinate
        onMoved?(AtlasPoint(lon: c.longitude, lat: c.latitude), mapView.region.span.longitudeDelta)
    }

    // MARK: gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // our taps alongside MapKit's own (its double tap still zooms); the scratch never with a map pan
        g === tap || g === doubleTap
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === scratchPan else { return true }
        if revealing { return card?.revealed == false }
        guard let point = atlasPoint(g.location(in: map)) else { return false }
        if let card, !card.revealed, cardTarget?.outline.contains(point) == true { return true }
        return scratchTarget?(point) != nil
    }

    /// While scratching, MapKit's own pans need two fingers (one finger scratches).
    private func setMapPansNeedTwoFingers(_ two: Bool) {
        func visit(_ v: UIView) {
            for g in v.gestureRecognizers ?? [] {
                if let p = g as? UIPanGestureRecognizer, p !== scratchPan { p.minimumNumberOfTouches = two ? 2 : 1 }
            }
            v.subviews.forEach(visit)
        }
        visit(map)
    }

    /// The point of the world under a point of the map view (nil off the globe, in the sky).
    private func atlasPoint(_ p: CGPoint) -> AtlasPoint? {
        let c = map.convert(p, toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(c) else { return nil }
        return AtlasPoint(lon: c.longitude, lat: c.latitude)
    }

    private func viewPoint(_ p: AtlasPoint) -> CGPoint {
        map.convert(CLLocationCoordinate2D(latitude: max(-85, min(85, p.lat)), longitude: p.lon), toPointTo: overlayView)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let p = atlasPoint(g.location(in: map)) else { return }
        onTap?(p)
    }

    @objc private func scratched(_ g: UIPanGestureRecognizer) {
        // the finger in the overlay's points: the card, the coin and the coating all live there
        let p = g.location(in: overlayView)
        switch g.state {
        case .began:
            let t = g.translation(in: overlayView)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            if revealing {
                card?.begin(at: start)
            } else if let point = atlasPoint(map.convert(start, from: overlayView)) {
                if let card, !card.revealed, cardTarget?.outline.contains(point) == true {
                    card.begin(at: start)
                } else if let target = scratchTarget?(point) {
                    endCard()
                    startCard(target)
                    card?.begin(at: start)
                }
            }
            card?.scratch(to: p)
        case .changed:
            card?.scratch(to: p)
        default:
            card?.end()
        }
    }

    // MARK: the card

    @discardableResult
    private func startCard(_ t: AtlasScratchTarget) -> AtlasScratchCard? {
        // the outline in the overlay's points (the parts on screen; a ring is thinned to ~1500 points)
        let rings = t.outline.rings.filter { $0.count >= 3 }.map { ring -> [CGPoint] in
            let step = max(1, ring.count / 1500)
            return stride(from: 0, to: ring.count, by: step).map { viewPoint(ring[$0]) }
        }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        // under the coating the place's green, a little see-through so Apple's map shows (never a flag, never red)
        let fill = AtlasScratchCard.fillImage(t.color, alpha: 0.62, rings: rings, scale: scale)
        guard let c = AtlasScratchCard(rings: rings, host: overlayView, fx: fx, dark: paint.dark,
                                       reduceMotion: reduceMotion, fill: fill) else { return nil }
        c.onRevealed = { [weak self] in
            guard let self, let target = self.cardTarget, !self.revealing else { return }
            self.onScratched?(target)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1800))
                self?.endCard()
            }
        }
        card = c
        cardTarget = t
        let f = c.madeFrame
        let a = MKMapPoint(map.convert(CGPoint(x: f.minX, y: f.minY), toCoordinateFrom: overlayView))
        let b = MKMapPoint(map.convert(CGPoint(x: f.maxX, y: f.maxY), toCoordinateFrom: overlayView))
        cardMapRect = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        updatePaint()
        return c
    }

    /// The reveal: a coating card on `target` (one finger scratches it anywhere on the map, two move the map);
    /// `onRevealed` once it is scratched past the threshold or `revealNow` cleared it.
    func reveal(_ target: AtlasScratchTarget, onRevealed: @escaping @MainActor () -> Void) {
        endCard()
        revealing = true
        updateGestures()
        updatePaint()
        guard let c = startCard(target) else {
            onRevealed()
            return
        }
        let previous = c.onRevealed
        c.onRevealed = {
            previous?()
            onRevealed()
        }
    }

    /// Clears the reveal card without scratching.
    func revealNow() {
        card?.reveal()
    }

    /// The reveal card goes (after its flourish); the map is a map again.
    func endReveal() {
        revealing = false
        endCard()
        updateGestures()
        updatePaint()
    }

    private func endCard() {
        card?.remove()
        card = nil
        cardTarget = nil
        cardMapRect = nil
        fx.lift()
        updatePaint()
    }

    private func placeCard() {
        guard let card, let r = cardMapRect else { return }
        let a = map.convert(MKMapPoint(x: r.minX, y: r.minY).coordinate, toPointTo: overlayView)
        let b = map.convert(MKMapPoint(x: r.maxX, y: r.maxY).coordinate, toPointTo: overlayView)
        card.place(CGRect(x: a.x, y: a.y, width: max(1, b.x - a.x), height: max(1, b.y - a.y)))
    }
}

/// Where AtlasView and the reveal reach the map view SwiftUI made.
@MainActor
final class AtlasMapHandle {
    weak var view: AtlasWorldMapView?
}

/// The world map in SwiftUI.
struct AtlasWorldMapRepresentable: UIViewRepresentable {
    let handle: AtlasMapHandle
    let outlines: AtlasOutlines?
    let packs: [String: AtlasOutlines]
    let geometryKey: String
    let paint: AtlasWorldPaint?
    var scratchMode = false
    var reduceMotion = false
    var onTap: ((AtlasPoint) -> Void)?
    var onMoved: ((AtlasPoint, Double) -> Void)?
    var scratchTarget: ((AtlasPoint) -> AtlasScratchTarget?)?
    var onScratched: ((AtlasScratchTarget) -> Void)?

    func makeUIView(context: Context) -> AtlasWorldMapView {
        let v = AtlasWorldMapView(frame: .zero)
        handle.view = v
        update(v)
        return v
    }

    func updateUIView(_ v: AtlasWorldMapView, context: Context) { update(v) }

    private func update(_ v: AtlasWorldMapView) {
        v.onTap = onTap
        v.onMoved = onMoved
        v.scratchTarget = scratchTarget
        v.onScratched = onScratched
        v.reduceMotion = reduceMotion
        v.scratchMode = scratchMode
        if let outlines { v.show(outlines: outlines, packs: packs, key: geometryKey) }
        if let paint { v.show(paint: paint) }
    }
}

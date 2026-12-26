import MapKit
import NowfrogCore
import SceneKit
import UIKit
import XCTest

// Atlas drawn the way the app draws it (App/Sections/Atlas: the same SceneKit sphere and shaders, the scratch card with
// its coating and €2 coin, the nowfrog flat map with its names, the Apple Maps coating renderer), with made-up shapes
// only: rectangles, a staircase coast and an octagon for countries, never real borders or places. Checks that the
// shaders compile (a broken shader modifier leaves the sphere undrawn), that the coating is really drawn, that the flat
// map covers the whole view and its coast comes from the units, that visited places are green, and writes PNGs to look
// at, Light and Dark Mode.

final class AtlasPreviewSheets: XCTestCase {
    nonisolated var out: URL {
        let env = ProcessInfo.processInfo.environment["PREVIEW_OUT"]
        let url = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("widget-previews")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let size = CGSize(width: 390, height: 640)
    static let W = 390.0, H = 640.0

    private static func box(_ id: String, _ w: Double, _ s: Double, _ e: Double, _ n: Double, name: String) -> AtlasOutline {
        let ring = [AtlasPoint(lon: w, lat: s), AtlasPoint(lon: e, lat: s), AtlasPoint(lon: e, lat: n),
                    AtlasPoint(lon: w, lat: n), AtlasPoint(lon: w, lat: s)]
        return AtlasOutline(id: id, box: AtlasBox(west: w, south: s, east: e, north: n), rings: [ring], name: name)
    }

    private static let syllables = ["va", "lo", "ren", "ta", "mi", "co", "sel", "da", "ri", "no", "bra", "ve", "lu", "pa", "gor"]

    /// A made-up place name, the same for the same cell.
    private static func name(_ i: Int, _ j: Int) -> String {
        let a = syllables[(i * 7 + j * 3) % syllables.count], b = syllables[(i * 2 + j * 5 + 1) % syllables.count]
        let c = (i + j) % 3 == 0 ? syllables[(i + j * 4) % syllables.count] : ""
        return (a + b + c).capitalized
    }

    /// Cells of the made-up country "Homeland" (1° squares, lon 6…18, lat 37…47) that are land: a bay in the south
    /// east, a gulf in the west, a lake inside.
    private static func isLand(_ i: Int, _ j: Int) -> Bool {
        if i >= 8 && j <= 2 { return false }
        if i == 0 && (3...5).contains(j) { return false }
        if i == 5 && j == 5 { return false }
        return true
    }

    /// A made-up world: "Homeland" around the camera's home (its units a staircase coast, its world outline a coarse
    /// octagon over them, like a simplified coastline), neighbours and far lands.
    private static func world() -> (file: AtlasFile, outlines: AtlasOutlines, units: [AtlasOutline]) {
        let coarse = [AtlasPoint(lon: 6.3, lat: 38), AtlasPoint(lon: 9, lat: 36.8), AtlasPoint(lon: 15, lat: 37.4),
                      AtlasPoint(lon: 18.2, lat: 40), AtlasPoint(lon: 17.8, lat: 46), AtlasPoint(lon: 12, lat: 47.3),
                      AtlasPoint(lon: 6, lat: 46.4), AtlasPoint(lon: 6.3, lat: 38)]
        let home = AtlasOutline(id: "AAA", box: AtlasBox(west: 6, south: 36.8, east: 18.2, north: 47.3), rings: [coarse],
                                name: "Homeland")
        let lands = [
            home,
            box("BBB", -5, 42, 5.8, 51, name: "Westland"),
            box("CCC", 18.4, 40, 30, 50, name: "Eastland"),
            box("DDD", -10, 5, 40, 33, name: "Southland"),
            box("EEE", 60, 10, 140, 60, name: "Farland"),
            box("FFF", -120, 25, -70, 55, name: "Overland"),
        ]
        var regions: [AtlasOutline] = [], units: [AtlasOutline] = []
        for i in 0..<3 {
            for j in 0..<2 {
                let w = 6 + Double(i) * 4, s = 37 + Double(j) * 5
                regions.append(box("AAA.R.\(i)\(j)", w, s, w + 4, s + 5, name: "\(["South", "North"][j]) \(["West", "Middle", "East"][i])"))
            }
        }
        for i in 0..<12 {
            for j in 0..<10 where isLand(i, j) {
                let uw = 6 + Double(i), us = 37 + Double(j)
                units.append(box("AAA.U.\(i).\(j)", uw, us, uw + 1, us + 1, name: name(i, j)))
            }
        }
        let visited = units.enumerated().filter { $0.offset % 4 == 1 }.map {
            AtlasUnit(id: $0.element.id, name: $0.element.name ?? "Place", c: "AAA", r: "AAA.R.00", photos: ["x"],
                      days: (0..<(1 + $0.offset % 23)).map { d in String(format: "2024-05-%02d", 1 + d % 28) })
        }
        let file = AtlasFile(countries: [
            AtlasCountry(id: "AAA", iso2: "", name: "Homeland", totalUnits: units.count, totalRegions: regions.count),
            AtlasCountry(id: "EEE", iso2: "", name: "Farland"),
        ], units: visited + [AtlasUnit(id: "EEE.U.1", name: "Far place", c: "EEE", photos: ["y"], days: ["2023-08-02"])])
        let visitedOutlines = units.filter { u in visited.contains { $0.id == u.id } }
        return (file, AtlasOutlines(world: lands, regions: regions, units: visitedOutlines), units)
    }

    /// The flat map's content for the made-up country, as the app builds it.
    private static func content(dark: Bool) -> AtlasFlatContent {
        let (file, outlines, units) = world()
        let pack = AtlasOutlines(regions: outlines.regions, units: units)
        let regionNames = Dictionary(outlines.regions.map { ($0.id, $0.name ?? $0.id) }, uniquingKeysWith: { a, _ in a })
        let unitNames = Dictionary(units.map { ($0.id, $0.name ?? $0.id) }, uniquingKeysWith: { a, _ in a })
        return AtlasFlatContent.build(countryID: "AAA", outlines: outlines, pack: pack, file: file, year: nil, dark: dark,
                                      paint: AtlasPaint(file: file, dark: dark), regionNames: regionNames,
                                      unitNames: unitNames, key: "preview-\(dark)")
    }

    // MARK: the globe, and a place being revealed on it

    @MainActor func testGlobeAndReveal() throws {
        let (file, outlines, _) = Self.world()
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let paint = AtlasPaint(file: file, year: nil, style: .green, dark: dark)
            let texture = try XCTUnwrap(AtlasTextureRenderer.render(paint: paint, outlines: outlines, flags: [:],
                                                                    width: 2048, height: 1024))
            let controller = AtlasGlobeController()
            let view = controller.makeView()
            view.frame = CGRect(origin: .zero, size: Self.size)
            view.layoutIfNeeded()
            controller.viewDidLayout(Self.size)
            controller.set(dark: dark)
            controller.set(texture: UIImage(cgImage: texture.cg))
            controller.goHome(animated: false)
            try write(view, controller: controller, name: "atlas-globe-\(suffix)")

            // the reveal: the globe on a place, its coating card on the projected outline, the €2 coin scratching
            let place = AtlasBox(west: 10, south: 41, east: 14, north: 45)
            controller.fly(to: controller.framing(place, fill: 0.55), duration: 0)
            let ring = [AtlasPoint(lon: 10, lat: 41), AtlasPoint(lon: 12, lat: 40.6), AtlasPoint(lon: 14, lat: 41.4),
                        AtlasPoint(lon: 13.6, lat: 45), AtlasPoint(lon: 11, lat: 45.2), AtlasPoint(lon: 9.8, lat: 43)]
            let pts = ring.map { p -> CGPoint in
                let s = controller.screen(p)
                return CGPoint(x: s.x, y: s.y)
            }
            let fx = AtlasScratchFX()
            fx.dark = dark
            fx.attach(to: controller.overlay)
            let card = try XCTUnwrap(AtlasScratchCard(rings: [pts], host: controller.overlay, fx: fx, dark: dark,
                                                      reduceMotion: true))
            let coated = try write(view, controller: controller, name: "atlas-reveal-coating-\(suffix)")
            // the coating really lies over the place (the globe under it is already green): silver, not green
            let r = card.madeFrame
            let inside = controller.screen(AtlasPoint(lon: 11.2, lat: 42.2))
            let silver = Self.pixel(coated, x: inside.x / Self.W, y: inside.y / Self.H)
            XCTAssertLessThan(silver.g - min(silver.r, silver.b), 0.08, "the coating must cover the place, got \(silver)")
            var strokes: [CGPoint] = []
            for k in 0..<5 {
                let y = r.minY + r.height * (0.3 + 0.08 * CGFloat(k))
                strokes.append(CGPoint(x: r.minX + r.width * 0.3, y: y))
                strokes.append(CGPoint(x: r.minX + r.width * 0.62, y: y + r.height * 0.05))
            }
            card.begin(at: strokes[0])
            for p in strokes.dropFirst() { card.scratch(to: p) }
            XCTAssertFalse(card.revealed, "a few strokes must not clear the whole place")
            try write(view, controller: controller, name: "atlas-reveal-scratching-\(suffix)")
            card.remove(animated: false)
            controller.stopMotion()
        }
    }

    /// The globe over the sky, with the overlay (card, coin) on top, as a PNG; fails when the sphere did not draw (a
    /// shader that did not compile).
    @MainActor @discardableResult
    private func write(_ view: SCNView, controller: AtlasGlobeController, name: String) throws -> UIImage {
        let globe = view.snapshot()
        let centre = Self.pixel(globe, x: 0.5, y: 0.5)
        XCTAssertGreaterThan(centre.a, 0.9, "\(name): nothing drawn at the centre of the globe (shader not compiled?)")
        let sky = AtlasStarfieldView.still(size: Self.size)
        let image = UIGraphicsImageRenderer(size: Self.size).image { r in
            sky.draw(in: CGRect(origin: .zero, size: Self.size))
            globe.draw(in: CGRect(origin: .zero, size: Self.size))
            controller.overlay.layer.render(in: r.cgContext)
        }
        try save(image, name)
        return image
    }

    // MARK: the nowfrog flat map

    @MainActor func testFlatMap() throws {
        for dark in [false, true] {
            let content = Self.content(dark: dark)
            let suffix = dark ? "dark" : "light"

            // the whole country: region names, every visited place green
            let whole = flatView(content)
            XCTAssertTrue(whole.mapCoversView, "the map must reach every edge of the view")
            let a = try snapshot(whole, "atlas-flat-\(suffix)")
            for f in content.units.prefix(12) {
                let b = f.outline.box
                // a corner of the place, clear of its name
                let c = whole.projection.view(AtlasPoint(lon: b.west + b.width * 0.2, lat: b.south + b.height * 0.2))
                guard c.x > 4, c.y > 4, c.x < Self.W - 4, c.y < Self.H - 4 else { continue }
                let p = Self.pixel(a, x: c.x / Self.W, y: c.y / Self.H)
                XCTAssertTrue(p.g > p.r + 0.05 && p.g > p.b, "a visited place must be green, got \(p) at \(f.outline.id)")
            }

            // zoomed in on a few cells: the land is the units' own staircase coast, the units' names fade in
            let near = flatView(content, focus: AtlasBox(west: 12.6, south: 37.2, east: 15.4, north: 40.4))
            XCTAssertTrue(near.mapCoversView, "zoomed in, the map must reach every edge of the view")
            let b = try snapshot(near, "atlas-flat-zoomed-\(suffix)")
            // a cell of the bay (lon 14…15, lat 37…38) is sea, though the coarse country outline covers it
            let sea = AtlasPalette.oceanDeep(dark: dark)
            let bay = near.projection.view(AtlasPoint(lon: 14.5, lat: 37.5))
            if bay.x > 0, bay.y > 0, bay.x < Self.W, bay.y < Self.H {
                let px = Self.pixel(b, x: bay.x / Self.W, y: bay.y / Self.H)
                XCTAssertEqual(px.b, sea.b, accuracy: 0.08, "the bay must be sea: the land comes from the units")
            }

            // Scratch mode: the silver coating over the unexplored land, a card being scratched with the coin
            let scratch = flatView(content, focus: AtlasBox(west: 7, south: 41.5, east: 11, north: 45.5))
            scratch.scratchMode = true
            scratch.renderNow()
            let coated = try snapshot(scratch, "atlas-flat-scratch-\(suffix)")
            let land = AtlasPalette.land(dark: dark)
            let unexplored = content.allUnits.first {
                !content.visitedIDs.contains($0.id) && $0.box.west >= 8 && $0.box.south >= 43 && $0.box.east <= 10
            }
            if let u = unexplored {
                let c = scratch.projection.view(AtlasPoint(lon: (u.box.west + u.box.east) / 2, lat: (u.box.south + u.box.north) / 2))
                let p = Self.pixel(coated, x: c.x / Self.W, y: c.y / Self.H)
                XCTAssertGreaterThan(abs(p.r - land.r) + abs(p.g - land.g) + abs(p.b - land.b), 0.03,
                                     "the coating must look different from plain land")
                let target = AtlasScratchTarget(id: u.id, level: .unit, outline: u,
                                                color: AtlasPalette.mapGreen(level: AtlasShade.level(days: 1), dark: dark))
                let tl = scratch.projection.view(AtlasPoint(lon: u.box.west + 0.2, lat: u.box.north - 0.25))
                let br = scratch.projection.view(AtlasPoint(lon: u.box.east - 0.25, lat: u.box.south + 0.3))
                let strokes = (0..<6).flatMap { k -> [CGPoint] in
                    let y = tl.y + (br.y - tl.y) * Double(k) / 5 * 0.6
                    return [CGPoint(x: tl.x, y: y), CGPoint(x: tl.x + (br.x - tl.x) * 0.7, y: y + 6)]
                }
                scratch.previewCard(target, scratchedTo: strokes)
                scratch.renderNow()
                try snapshot(scratch, "atlas-flat-scratching-\(suffix)")
            } else {
                XCTFail("no unexplored cell in the scratch view")
            }
        }
    }

    @MainActor private func flatView(_ content: AtlasFlatContent, focus: AtlasBox? = nil) -> AtlasFlatMapView {
        let v = AtlasFlatMapView(frame: CGRect(origin: .zero, size: Self.size))
        v.overrideUserInterfaceStyle = content.dark ? .dark : .light
        v.focus = focus
        v.layoutIfNeeded()
        v.show(content)
        v.renderNow()
        v.layoutIfNeeded()
        return v
    }

    @MainActor @discardableResult
    private func snapshot(_ v: UIView, _ name: String) throws -> UIImage {
        let image = UIGraphicsImageRenderer(size: Self.size).image { r in v.layer.render(in: r.cgContext) }
        try save(image, name)
        return image
    }

    // MARK: Apple Maps (when the simulator can fetch Apple's tiles)

    private final class Box: @unchecked Sendable {
        var snapshot: MKMapSnapshotter.Snapshot?
        var error: Error?
    }

    @MainActor func testAppleMapsCoating() async throws {
        let content = Self.content(dark: false)
        let area = AtlasBox(west: 7, south: 40.5, east: 13, north: 46.5)
        let options = MKMapSnapshotter.Options()
        options.mapRect = AtlasMapGeometry.rect(area)
        options.size = Self.size
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = config
        options.traitCollection = UITraitCollection(userInterfaceStyle: .light)
        let snapshotter = MKMapSnapshotter(options: options)
        let box = Box()
        let done = XCTestExpectation(description: "Apple Maps snapshot")
        snapshotter.start(with: .main) { s, e in
            box.snapshot = s
            box.error = e
            done.fulfill()
        }
        let waited = await XCTWaiter().fulfillment(of: [done], timeout: 60)
        guard waited == .completed, let snapshot = box.snapshot else {
            snapshotter.cancel()
            print("Apple Maps preview skipped: \(box.error.map { "\($0)" } ?? "no answer in time")")
            return
        }
        let geometry = AtlasMapGeometry(content)
        let renderer = AtlasShapesRenderer(AtlasShapesOverlay(geometry))
        renderer.set(AtlasShapesRenderer.State(scratch: true, excluded: nil))
        let accent = UIColor(red: AtlasPalette.accent.r, green: AtlasPalette.accent.g, blue: AtlasPalette.accent.b, alpha: 1)
        let image = UIGraphicsImageRenderer(size: Self.size).image { r in
            snapshot.image.draw(at: .zero)
            let ctx = r.cgContext
            // map points → snapshot points (linear: Mercator), the coating and the faint unit borders as MapKit asks
            let pa = AtlasPoint(lon: area.west, lat: area.north), pb = AtlasPoint(lon: area.east, lat: area.south)
            let ma = AtlasMapGeometry.point(pa), mb = AtlasMapGeometry.point(pb)
            let sa = snapshot.point(for: CLLocationCoordinate2D(latitude: pa.lat, longitude: pa.lon))
            let sb = snapshot.point(for: CLLocationCoordinate2D(latitude: pb.lat, longitude: pb.lon))
            let zs = (sb.x - sa.x) / CGFloat(mb.x - ma.x)
            let o = geometry.bounds.origin
            ctx.saveGState()
            ctx.translateBy(x: sa.x + CGFloat(o.x - ma.x) * zs, y: sa.y + CGFloat(o.y - ma.y) * zs)
            ctx.scaleBy(x: zs, y: zs)
            renderer.draw(geometry.bounds, zoomScale: zs, in: ctx)
            ctx.restoreGState()
            // the visited units as the app's MKMultiPolygon overlays draw them: accent green at ~45 %
            for u in content.units {
                let path = UIBezierPath()
                for ring in u.outline.rings where ring.count >= 3 {
                    let pts = ring.map { snapshot.point(for: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
                    path.move(to: pts[0])
                    pts.dropFirst().forEach { path.addLine(to: $0) }
                    path.close()
                }
                accent.withAlphaComponent(0.45).setFill()
                path.fill()
                accent.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 0.8
                path.stroke()
            }
        }
        try save(image, "atlas-apple-maps-scratch-light")
    }

    // MARK: files

    private func save(_ image: UIImage, _ name: String) throws {
        let file = out.appendingPathComponent("\(name).png")
        try XCTUnwrap(image.pngData()).write(to: file)
        print("wrote \(file.path)")
    }

    /// RGBA 0...1 of the pixel at a fraction of the image.
    private static func pixel(_ image: UIImage, x: Double, y: Double) -> (r: Double, g: Double, b: Double, a: Double) {
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (0, 0, 0, 0) }
        var data = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0, 0) }
        let px = Double(cg.width) * x, py = Double(cg.height) * (1 - y)
        ctx.draw(cg, in: CGRect(x: -px, y: -py, width: Double(cg.width), height: Double(cg.height)))
        return (Double(data[0]) / 255, Double(data[1]) / 255, Double(data[2]) / 255, Double(data[3]) / 255)
    }
}

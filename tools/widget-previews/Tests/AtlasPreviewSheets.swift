import MapKit
import NowfrogCore
import SwiftUI
import UIKit
import XCTest

// Atlas v4 drawn the way the app draws it (App/Sections/Atlas: the world map's tile renderer over Apple's map, the
// scratch card with its coating and €2 coin, the header and the place card), with made-up shapes only: rectangles, a
// staircase coast and an octagon for countries, never real borders or places. Apple's map comes from MKMapSnapshotter
// when the simulator can fetch its tiles (a plain background otherwise; MapKit's 3D globe cannot be snapshotted, so the
// world view is the flat world at the same zoom). Checks that visited places are green (never red), that the coating
// is drawn, that the scratch follows the finger exactly, and writes PNGs to look at, Light and Dark Mode.

final class AtlasPreviewSheets: XCTestCase {
    nonisolated var out: URL {
        let env = ProcessInfo.processInfo.environment["PREVIEW_OUT"]
        let url = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("widget-previews")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let size = CGSize(width: 390, height: 844)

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

    private struct World {
        let file: AtlasFile
        let outlines: AtlasOutlines
        let regions: [AtlasOutline]
        let units: [AtlasOutline]
    }

    /// A made-up world: "Homeland" (its units a staircase coast, its world outline a coarse octagon over them),
    /// neighbours and far lands, one of them across the antimeridian.
    private static func world() -> World {
        let coarse = [AtlasPoint(lon: 6.3, lat: 38), AtlasPoint(lon: 9, lat: 36.8), AtlasPoint(lon: 15, lat: 37.4),
                      AtlasPoint(lon: 18.2, lat: 40), AtlasPoint(lon: 17.8, lat: 46), AtlasPoint(lon: 12, lat: 47.3),
                      AtlasPoint(lon: 6, lat: 46.4), AtlasPoint(lon: 6.3, lat: 38)]
        let home = AtlasOutline(id: "AAA", box: AtlasBox(west: 6, south: 36.8, east: 18.2, north: 47.3), rings: [coarse],
                                name: "Homeland")
        let isle = [AtlasPoint(lon: 175, lat: -20), AtlasPoint(lon: -175, lat: -20), AtlasPoint(lon: -175, lat: -12),
                    AtlasPoint(lon: 175, lat: -12)]
        let lands = [
            home,
            box("BBB", -5, 42, 5.8, 51, name: "Westland"),
            box("CCC", 18.4, 40, 30, 50, name: "Eastland"),
            box("DDD", -10, 5, 40, 33, name: "Southland"),
            box("EEE", 60, 10, 140, 60, name: "Farland"),
            box("FFF", -120, 25, -70, 55, name: "Overland"),
            AtlasOutline(id: "GGG", box: AtlasBox(west: 175, south: -20, east: 185, north: -12), rings: [isle], name: "Dateline"),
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
            AtlasCountry(id: "AAA", iso2: "", name: "Homeland", unitLabel: "comuni", regionLabel: "regions",
                         totalUnits: units.count, totalRegions: regions.count),
            AtlasCountry(id: "EEE", iso2: "", name: "Farland"),
            AtlasCountry(id: "GGG", iso2: "", name: "Dateline"),
        ], units: visited + [AtlasUnit(id: "EEE.U.1", name: "Far place", c: "EEE", photos: ["y"], days: ["2023-08-02"]),
                             AtlasUnit(id: "GGG.U.1", name: "Isle", c: "GGG", photos: ["z"], days: ["2022-01-03"])])
        let farUnit = box("EEE.U.1", 100, 30, 104, 34, name: "Far place")
        let isleUnit = AtlasOutline(id: "GGG.U.1", box: AtlasBox(west: 178, south: -18, east: 182, north: -14),
                                    rings: [[AtlasPoint(lon: 178, lat: -18), AtlasPoint(lon: -178, lat: -18),
                                             AtlasPoint(lon: -178, lat: -14), AtlasPoint(lon: 178, lat: -14)]], name: "Isle")
        let visitedOutlines = units.filter { u in visited.contains { $0.id == u.id } } + [farUnit, isleUnit]
        return World(file: file, outlines: AtlasOutlines(world: lands, regions: regions, units: visitedOutlines),
                     regions: regions, units: units)
    }

    private static func geometry(_ w: World) -> AtlasWorldGeometry {
        AtlasWorldGeometry(outlines: w.outlines, packs: ["AAA": AtlasOutlines(regions: w.regions, units: w.units)],
                           key: "preview")
    }

    // MARK: Apple's map under our renderer

    private final class Box: @unchecked Sendable {
        var snapshot: MKMapSnapshotter.Snapshot?
    }

    /// Map points → view points for one picture.
    private struct Frame {
        let rect: MKMapRect
        let size: CGSize
        var zoomScale: Double { Double(size.width) / rect.size.width }

        func point(_ p: AtlasPoint) -> CGPoint {
            let m = AtlasWorldGeometry.point(p)
            return CGPoint(x: (m.x - rect.origin.x) * zoomScale, y: (m.y - rect.origin.y) * zoomScale)
        }

        /// `width` map points across the picture, centred on `centre`, with the picture's proportions.
        static func around(_ centre: AtlasPoint, longitudes: Double, size: CGSize) -> Frame {
            let c = AtlasWorldGeometry.point(centre)
            let w = longitudes / 360 * AtlasWorldGeometry.worldWidth
            let h = w * Double(size.height / size.width)
            return Frame(rect: MKMapRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), size: size)
        }
    }

    /// Apple's map for `frame` (muted, no points of interest), or nil when no tiles came in time.
    @MainActor private func appleMap(_ frame: Frame, dark: Bool) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        options.mapRect = frame.rect
        options.size = frame.size
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = config
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let snapshotter = MKMapSnapshotter(options: options)
        let box = Box()
        let done = XCTestExpectation(description: "Apple Maps snapshot")
        snapshotter.start(with: .main) { s, _ in
            box.snapshot = s
            done.fulfill()
        }
        let waited = await XCTWaiter().fulfillment(of: [done], timeout: 45)
        guard waited == .completed, let s = box.snapshot else {
            snapshotter.cancel()
            print("Apple Maps tiles not available: plain background")
            return nil
        }
        // drawn where our frame says (the snapshotter may round the rect): align on two corners
        let a = s.point(for: MKMapPoint(x: frame.rect.minX, y: frame.rect.minY).coordinate)
        let b = s.point(for: MKMapPoint(x: frame.rect.maxX, y: frame.rect.maxY).coordinate)
        guard b.x - a.x > 1, b.y - a.y > 1 else { return s.image }
        return UIGraphicsImageRenderer(size: frame.size).image { _ in
            let k = CGSize(width: frame.size.width / (b.x - a.x), height: frame.size.height / (b.y - a.y))
            s.image.draw(in: CGRect(x: -a.x * k.width, y: -a.y * k.height, width: frame.size.width * k.width,
                                    height: frame.size.height * k.height))
        }
    }

    /// The map of `frame`: Apple's map, then our renderer exactly as MapKit asks it (one big tile).
    @MainActor private func mapImage(_ frame: Frame, _ g: AtlasWorldGeometry, _ paint: AtlasWorldPaint) async -> UIImage {
        let base = await appleMap(frame, dark: paint.dark)
        return UIGraphicsImageRenderer(size: frame.size).image { r in
            if let base {
                base.draw(at: .zero)
            } else {
                (paint.dark ? UIColor(white: 0.16, alpha: 1) : UIColor(white: 0.93, alpha: 1)).setFill()
                r.fill(CGRect(origin: .zero, size: frame.size))
            }
            let ctx = r.cgContext
            ctx.saveGState()
            ctx.scaleBy(x: frame.zoomScale, y: frame.zoomScale)
            ctx.translateBy(x: -frame.rect.origin.x, y: -frame.rect.origin.y)
            AtlasWorldRenderer.draw(g, paint, mapRect: frame.rect, zoomScale: frame.zoomScale, ctx: ctx)
            ctx.restoreGState()
        }
    }

    /// A SwiftUI view as an image (the header, the place card).
    @MainActor private func swiftUIImage<V: View>(_ v: V, width: CGFloat) -> UIImage? {
        let r = ImageRenderer(content: v.frame(width: width).environment(\.colorScheme, .dark))
        r.scale = 3
        return r.uiImage
    }

    // MARK: the world, far out

    @MainActor func testWorldMap() async throws {
        let w = Self.world()
        let g = Self.geometry(w)
        for dark in [false, true] {
            let paint = AtlasWorldPaint(file: w.file, year: nil, dark: dark)
            let frame = Frame.around(AtlasPoint(lon: 60, lat: 30), longitudes: 160, size: Self.size)
            let map = await mapImage(frame, g, paint)
            let image = UIGraphicsImageRenderer(size: Self.size).image { _ in
                map.draw(at: .zero)
                let header = swiftUIImage(AtlasHeader(content: .world(countries: 3, share: "2%", continents: 3, regions: 1,
                                                                      places: 30)), width: Self.size.width - 32)
                header?.draw(at: CGPoint(x: 16, y: 60))
            }
            // a visited country far out: tinted green (Farland)
            let farland = frame.point(AtlasPoint(lon: 120, lat: 50))
            let p = Self.pixel(image, farland)
            XCTAssertGreaterThan(p.g, p.r, "a visited country must look green far out, got \(p)")
            try save(image, "atlas-world-\(dark ? "dark" : "light")")
        }
    }

    // MARK: a country close in, its card over the map

    @MainActor func testCountryWithCard() async throws {
        let w = Self.world()
        let g = Self.geometry(w)
        for dark in [false, true] {
            let paint = AtlasWorldPaint(file: w.file, year: nil, dark: dark)
            let frame = Frame.around(AtlasPoint(lon: 12, lat: 41.5), longitudes: 16, size: Self.size)
            let map = await mapImage(frame, g, paint)
            // every visited unit green, never red
            for v in w.file.units where v.c == "AAA" {
                guard let o = w.units.first(where: { $0.id == v.id }) else { continue }
                let c = frame.point(AtlasPoint(lon: o.box.west + 0.25, lat: o.box.south + 0.25))
                guard c.y > 140, c.y < Self.size.height - 280, c.x > 4, c.x < Self.size.width - 4 else { continue }
                let p = Self.pixel(map, c)
                XCTAssertTrue(p.g > p.r + 0.04 && p.g > p.b, "a visited unit must be green, got \(p) at \(v.id)")
            }
            let info = AtlasPlaceInfo(flag: "🏳️", title: "Homeland", subtitle: "Visited · Europe",
                                      headline: "29 / 115 comuni · 1 / 6 regions", firstDay: "2024-05-01",
                                      lastDay: "2024-05-23", photos: 29, days: 23, actions: [
                                          .init(kind: .places("AAA"), label: "Places", systemImage: "list.bullet"),
                                      ])
            let image = UIGraphicsImageRenderer(size: Self.size).image { _ in
                map.draw(at: .zero)
                let header = swiftUIImage(AtlasHeader(content: .country(flag: "🏳️", name: "Homeland",
                                                                        headline: "29 / 115 comuni · 1 / 6 regions",
                                                                        dates: "1 May 2024 – 23 May 2024")),
                                          width: Self.size.width - 32)
                header?.draw(at: CGPoint(x: 16, y: 60))
                if let card = swiftUIImage(AtlasPlaceCard(info: info), width: Self.size.width - 32) {
                    card.draw(at: CGPoint(x: 16, y: Self.size.height - card.size.height - 34))
                }
            }
            try save(image, "atlas-country-card-\(dark ? "dark" : "light")")
        }
    }

    // MARK: scratching, half way

    @MainActor func testScratchHalfWay() async throws {
        let w = Self.world()
        let g = Self.geometry(w)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            var paint = AtlasWorldPaint(file: w.file, year: nil, dark: dark)
            paint.scratch = true
            let frame = Frame.around(AtlasPoint(lon: 9.5, lat: 43.5), longitudes: 4.5, size: Self.size)
            let unexplored = w.units.filter {
                !paint.visited($0.id) && $0.box.west >= 8 && $0.box.east <= 11 && $0.box.south >= 42 && $0.box.north <= 45
            }
            let target = try XCTUnwrap(unexplored.first, "an unexplored place to scratch")
            let other = try XCTUnwrap(unexplored.last { $0.id != target.id }, "another unexplored place")
            paint.excluded = target.id
            let map = await mapImage(frame, g, paint)
            // the coating really lies on unexplored land: silver, not the map
            let silver = Self.pixel(map, frame.point(AtlasPoint(lon: other.box.west + 0.5, lat: other.box.south + 0.3)))
            XCTAssertLessThan(abs(silver.g - silver.r), 0.06, "unexplored land must be under the silver coating, got \(silver)")

            // the card on the place, exactly over its outline, scratched by a finger along known points
            let host = UIView(frame: CGRect(origin: .zero, size: Self.size))
            let fx = AtlasScratchFX()
            fx.dark = dark
            fx.attach(to: host)
            let rings = target.rings.map { $0.map(frame.point) }
            let green = AtlasPalette.mapGreen(level: AtlasShade.level(days: 1), dark: dark)
            let fill = AtlasScratchCard.fillImage(green, alpha: 0.62, rings: rings, scale: 3)
            let card = try XCTUnwrap(AtlasScratchCard(rings: rings, host: host, fx: fx, dark: dark, reduceMotion: true,
                                                      fill: fill))
            let b0 = target.box
            let tl = frame.point(AtlasPoint(lon: b0.west + 0.15, lat: b0.north - 0.15))
            let br = frame.point(AtlasPoint(lon: b0.east - 0.15, lat: b0.south + 0.15))
            var strokes: [CGPoint] = []
            for k in 0..<4 {
                let y = tl.y + (br.y - tl.y) * CGFloat(k) / 3 * 0.55
                strokes.append(CGPoint(x: tl.x, y: y))
                strokes.append(CGPoint(x: tl.x + (br.x - tl.x) * 0.75, y: y + 8))
            }
            card.begin(at: strokes[0])
            for p in strokes.dropFirst() { card.scratch(to: p) }
            card.end()
            XCTAssertFalse(card.revealed, "a few strokes must not clear the whole place")
            // exactly under the finger: bare; far from it, inside the place: still coated
            for p in strokes {
                XCTAssertLessThan(card.coatingAlpha(at: p), 0.05, "the coating must come off where the finger went, at \(p)")
            }
            let untouched = frame.point(AtlasPoint(lon: b0.east - 0.12, lat: b0.south + 0.12))
            XCTAssertGreaterThan(card.coatingAlpha(at: untouched), 0.9, "the coating must stay where the finger did not go")
            let image = UIGraphicsImageRenderer(size: Self.size).image { r in
                map.draw(at: .zero)
                host.layer.render(in: r.cgContext)
            }
            // under a scratched stroke: the place's green (never red)
            let bare = Self.pixel(image, CGPoint(x: (strokes[2].x + strokes[3].x) / 2, y: (strokes[2].y + strokes[3].y) / 2))
            XCTAssertTrue(bare.g > bare.r + 0.04, "the green must show where the coating came off, got \(bare)")
            try save(image, "atlas-scratch-halfway-\(suffix)")
            card.remove(animated: false)
            fx.detach()
        }
    }

    // MARK: zoomed in close (Europe-like zoom): vector shapes, sharp at screen scale

    @MainActor func testZoomedIn() async throws {
        let w = Self.world()
        let g = Self.geometry(w)
        for dark in [false, true] {
            let paint = AtlasWorldPaint(file: w.file, year: nil, dark: dark)
            let frame = Frame.around(AtlasPoint(lon: 7.5, lat: 38.5), longitudes: 2.2, size: Self.size)
            let map = await mapImage(frame, g, paint)
            // a visited unit's edge is crisp: one point inside it is green, one point outside (unexplored) is not
            let view = AtlasBox(west: 6.6, south: 37.2, east: 8.4, north: 39.8)
            let inView = w.units.filter { view.contains(AtlasPoint(lon: $0.box.west, lat: $0.box.south + 0.5)) }
            let edge = inView.first { o in
                paint.visited(o.id) && inView.contains { !paint.visited($0.id) && abs($0.box.east - o.box.west) < 1e-9
                    && abs($0.box.south - o.box.south) < 1e-9 }
            }
            XCTAssertNotNil(edge, "a visited place next to an unexplored one in view")
            if let o = edge {
                let inside = frame.point(AtlasPoint(lon: o.box.west + 0.02, lat: o.box.south + 0.5))
                let outside = frame.point(AtlasPoint(lon: o.box.west - 0.02, lat: o.box.south + 0.5))
                let a = Self.pixel(map, inside), b = Self.pixel(map, outside)
                XCTAssertGreaterThan(a.g - a.r, b.g - b.r + 0.03, "the unit's edge must be sharp, got \(a) vs \(b)")
            }
            try save(map, "atlas-zoomed-\(dark ? "dark" : "light")")
        }
    }

    // MARK: files

    private func save(_ image: UIImage, _ name: String) throws {
        let file = out.appendingPathComponent("\(name).png")
        try XCTUnwrap(image.pngData()).write(to: file)
        print("wrote \(file.path)")
    }

    /// RGBA 0...1 of the pixel at a point of the image (points).
    private static func pixel(_ image: UIImage, _ p: CGPoint) -> (r: Double, g: Double, b: Double, a: Double) {
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (0, 0, 0, 0) }
        var data = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0, 0) }
        let x = Double(p.x) / Double(image.size.width), y = Double(p.y) / Double(image.size.height)
        let px = Double(cg.width) * x, py = Double(cg.height) * (1 - y)
        ctx.draw(cg, in: CGRect(x: -px, y: -py, width: Double(cg.width), height: Double(cg.height)))
        return (Double(data[0]) / 255, Double(data[1]) / 255, Double(data[2]) / 255, Double(data[3]) / 255)
    }
}

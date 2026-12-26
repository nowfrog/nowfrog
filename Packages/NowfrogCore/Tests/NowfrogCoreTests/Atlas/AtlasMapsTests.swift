import XCTest
@testable import NowfrogCore

/// Atlas v3 (synthetic shapes only): polygons with holes for Apple Maps, the flat map's level of detail and deeper
/// zoom, the names on the map, the hand-over from the globe and the map style setting.
final class AtlasMapsTests: XCTestCase {
    private func square(_ w: Double, _ s: Double, _ e: Double, _ n: Double, clockwise: Bool = false) -> [AtlasPoint] {
        let r = [AtlasPoint(lon: w, lat: s), AtlasPoint(lon: e, lat: s), AtlasPoint(lon: e, lat: n), AtlasPoint(lon: w, lat: n)]
        return clockwise ? r.reversed() : r
    }

    // MARK: polygons

    func testRingsBecomePolygonsWithHoles() {
        // a country with a lake, an island in the lake and a separate island; rings in mixed directions
        let land = square(0, 0, 10, 10)
        let lake = square(2, 2, 6, 6, clockwise: false)
        let islet = square(3, 3, 4, 4, clockwise: true)
        let island = square(20, 0, 22, 2, clockwise: true)
        let polys = AtlasPolygon.make([land, lake, islet, island])
        XCTAssertEqual(polys.count, 3)
        let main = polys.first { $0.outer == land }
        XCTAssertEqual(main?.holes, [lake])
        XCTAssertTrue(polys.contains { $0.outer == islet && $0.holes.isEmpty })
        XCTAssertTrue(polys.contains { $0.outer == island && $0.holes.isEmpty })
        // the same answer as the even-odd hit test the app uses for taps
        let o = AtlasOutline(id: "X", box: AtlasBox(west: 0, south: 0, east: 22, north: 10), rings: [land, lake, islet, island])
        for p in [AtlasPoint(lon: 1, lat: 1), AtlasPoint(lon: 5, lat: 5), AtlasPoint(lon: 3.5, lat: 3.5), AtlasPoint(lon: 21, lat: 1)] {
            let inPolys = o.polygons.contains { poly in
                AtlasPolygon.ringContains(poly.outer, p) && !poly.holes.contains { AtlasPolygon.ringContains($0, p) }
            }
            XCTAssertEqual(inPolys, o.contains(p), "\(p)")
        }
    }

    func testAHoleSharingAVertexWithItsRingIsStillAHole() {
        // simplified shapes touch: the lake starts on the shore
        let land = square(0, 0, 10, 10)
        let bay = [AtlasPoint(lon: 0, lat: 0), AtlasPoint(lon: 5, lat: 2), AtlasPoint(lon: 6, lat: 6), AtlasPoint(lon: 2, lat: 5)]
        let polys = AtlasPolygon.make([land, bay])
        XCTAssertEqual(polys.count, 1)
        XCTAssertEqual(polys.first?.holes.count, 1)
        XCTAssertEqual(AtlasPolygon.make([land]).first?.outer, land)
        XCTAssertGreaterThan(AtlasPolygon.signedArea(land), 0)
        XCTAssertLessThan(AtlasPolygon.signedArea(square(0, 0, 1, 1, clockwise: true)), 0)
    }

    // MARK: level of detail

    func testLandComesFromTheFinestLayerTheZoomNeeds() {
        // far out the world outline is exact enough; then the regions; close in, the union of the units
        XCTAssertEqual(AtlasFlatDetail.land(pixelsPerDegree: 30, hasRegions: true, hasUnits: true), .world)
        XCTAssertEqual(AtlasFlatDetail.land(pixelsPerDegree: 150, hasRegions: true, hasUnits: true), .regions)
        XCTAssertEqual(AtlasFlatDetail.land(pixelsPerDegree: 2_000, hasRegions: true, hasUnits: true), .units)
        // without a pack, the best there is
        XCTAssertEqual(AtlasFlatDetail.land(pixelsPerDegree: 2_000, hasRegions: false, hasUnits: false), .world)
        XCTAssertEqual(AtlasFlatDetail.land(pixelsPerDegree: 2_000, hasRegions: true, hasUnits: false), .regions)
        XCTAssertEqual(AtlasFlatDetail.land(pixelsPerDegree: 150, hasRegions: false, hasUnits: true), .units)
        // borders of a coarse layer fade before their error shows
        XCTAssertEqual(AtlasFlatDetail.borderAlpha(tolerance: 0.004, pixelsPerDegree: 100), 1)
        XCTAssertEqual(AtlasFlatDetail.borderAlpha(tolerance: 0.004, pixelsPerDegree: 1_000), 0)
        let mid = AtlasFlatDetail.borderAlpha(tolerance: 0.004, pixelsPerDegree: 500)
        XCTAssertTrue(mid > 0 && mid < 1)
    }

    func testFlatMapZoomsMuchCloserAndFocusesOnABox() {
        let p = AtlasFlatProjection(box: AtlasBox(west: 6, south: 47, east: 15, north: 55), width: 390, height: 700)
        // about 6 m per point at the closest
        let deepest = p.zoomed(by: 1e9, at: 195, 350)
        XCTAssertEqual(deepest.pointsPerDegree, AtlasFlatProjection.closestPointsPerDegree, accuracy: 1e-6)
        XCTAssertGreaterThan(deepest.scale, 60)
        // a box in view
        let v = p.visibleBox
        XCTAssertLessThan(v.west, 6)
        XCTAssertGreaterThan(v.east, 15)
        XCTAssertEqual(v.north - v.south, 700 / p.pointsPerDegree, accuracy: 1e-9)
        // the globe's view handed over: the flat map shows the same box
        let focus = AtlasBox(west: 9, south: 50, east: 10, north: 51)
        let f = p.focused(on: focus)
        let c = f.view(AtlasPoint(lon: 9.5, lat: 50.5))
        XCTAssertEqual(c.x, 195, accuracy: 1e-6)
        XCTAssertEqual(c.y, 350, accuracy: 1e-6)
        let fb = f.visibleBox
        XCTAssertTrue(fb.west <= 9 + 1e-9 && fb.east >= 10 - 1e-9)
        XCTAssertLessThan(fb.width, 3)
    }

    // MARK: names

    private func candidate(_ id: String, _ kind: AtlasLabelCandidate.Kind, x: Double, y: Double, width: Double = 60,
                           place: Double) -> AtlasLabelCandidate {
        AtlasLabelCandidate(id: id, kind: kind, x: x, y: y, width: width, height: 14, placeWidth: place, placeHeight: place)
    }

    func testNamesFadeInAsTheirPlaceGrows() {
        let small = candidate("a", .unit, x: 100, y: 100, place: 40)
        let half = candidate("b", .unit, x: 100, y: 100, place: 63)
        let big = candidate("c", .unit, x: 100, y: 100, place: 120)
        XCTAssertEqual(AtlasLabelPlacer.alpha(small, viewWidth: 390), 0)
        let h = AtlasLabelPlacer.alpha(half, viewWidth: 390)
        XCTAssertTrue(h > 0 && h < 1)
        XCTAssertEqual(AtlasLabelPlacer.alpha(big, viewWidth: 390), 1)
        // a region far bigger than the view (zoomed into it) gives way to the units' names
        XCTAssertEqual(AtlasLabelPlacer.alpha(candidate("r", .region, x: 0, y: 0, place: 2_000), viewWidth: 390), 0)
        XCTAssertEqual(AtlasLabelPlacer.alpha(candidate("u", .unit, x: 0, y: 0, place: 2_000), viewWidth: 390), 1)
    }

    func testNamesNeverOverlapAndRegionsComeFirst() {
        let placed = AtlasLabelPlacer.place([
            candidate("unit", .unit, x: 110, y: 100, place: 200),
            candidate("region", .region, x: 100, y: 100, place: 300),
            candidate("far", .unit, x: 300, y: 300, place: 200),
            candidate("off", .unit, x: -200, y: 100, place: 200),
        ], viewWidth: 390, viewHeight: 640)
        XCTAssertEqual(placed.map(\.id), ["region", "far"])
    }

    // MARK: globe hand-over and the setting

    func testADeepPinchOnTheGlobeAsksForTheFlatMap() {
        let cam = AtlasGlobeCamera(distance: 2)
        XCTAssertFalse(cam.asksForFlatMap(pinchFrom: 2, scale: 1.2))
        XCTAssertTrue(cam.asksForFlatMap(pinchFrom: 2, scale: 2))
        // the globe itself stops where its texture is still sharp
        XCTAssertEqual(cam.pinched(from: 2, scale: 100).distance, AtlasGlobeCamera.minDistance)
        XCTAssertEqual(cam.distance(showing: AtlasGlobeCamera.closestDegrees), AtlasGlobeCamera.minDistance, accuracy: 0.01)
    }

    func testVisitedPlacesOnTheMapsAreAlwaysGreen() {
        for dark in [false, true] {
            for level in [0.25, 0.5, 0.75, 1.0] {
                let c = AtlasPalette.mapGreen(level: level, dark: dark)
                XCTAssertGreaterThan(c.g, c.r + 0.15, "green, never black or red")
                XCTAssertGreaterThan(c.g, c.b + 0.05)
                XCTAssertGreaterThan(c.luminance, 0.12, "never near black")
            }
        }
        // deeper with more days
        XCTAssertGreaterThan(AtlasPalette.mapGreen(level: 0.25, dark: false).luminance,
                             AtlasPalette.mapGreen(level: 1, dark: false).luminance)
    }

    func testMapStyleDefaultsToAppleMaps() {
        XCTAssertEqual(AtlasMapStyle.standard, .apple)
        XCTAssertEqual(AtlasMapStyle(rawValue: "nowfrog"), .nowfrog)
        XCTAssertEqual(AtlasMapStyle.allCases.map(\.title), ["Apple Maps", "nowfrog"])
    }
}

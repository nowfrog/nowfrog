import XCTest
@testable import NowfrogCore

/// Atlas (synthetic shapes only): polygons with holes for Apple Maps, the level of detail, the rules of the one world
/// map (v4).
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

    // MARK: the world map

    func testTheHeaderAndThePacksFollowTheZoom() {
        XCTAssertFalse(AtlasWorldMap.showsCountry(visibleLongitudes: 120))
        XCTAssertTrue(AtlasWorldMap.showsCountry(visibleLongitudes: 12))
        XCTAssertFalse(AtlasWorldMap.wantsPack(visibleLongitudes: 60))
        XCTAssertTrue(AtlasWorldMap.wantsPack(visibleLongitudes: 8))
        // a visited country is tinted far out, not once its units read on their own
        XCTAssertEqual(AtlasWorldMap.countryTint(screenWidth: 40), 0.35)
        XCTAssertEqual(AtlasWorldMap.countryTint(screenWidth: 1_000), 0)
        let mid = AtlasWorldMap.countryTint(screenWidth: 270)
        XCTAssertTrue(mid > 0 && mid < 0.35)
    }

    func testRingsAcrossTheAntimeridianStayInOnePiece() {
        // an island across 180°: 179.5 E … 179.5 W
        let ring = [AtlasPoint(lon: 179.5, lat: -16), AtlasPoint(lon: -179.5, lat: -16), AtlasPoint(lon: -179.5, lat: -17),
                    AtlasPoint(lon: 179.5, lat: -17)]
        let u = AtlasWorldMap.unwrapped(ring)
        XCTAssertEqual(u.ring.map(\.lon), [179.5, 180.5, 180.5, 179.5])
        XCTAssertEqual(u.shifts, [0, -360])
        // an ordinary ring is left alone and drawn once
        let plain = AtlasWorldMap.unwrapped(square(6, 36, 19, 47))
        XCTAssertEqual(plain.ring, square(6, 36, 19, 47))
        XCTAssertEqual(plain.shifts, [0])
    }
}

import XCTest
@testable import NowfrogCore

final class AtlasTests: XCTestCase {
    private let json = """
    {"version":1,"generated":"2026-12-25T00:00:00+00:00",
     "countries":[
      {"id":"ITA","iso2":"it","name":"Italy","unitLabel":"comuni","regionLabel":"regioni","totalUnits":7896,
       "totalRegions":20,"flagBox":[6.6,35.5,18.5,47.1],"sources":[{"name":"ISTAT","licence":"CC BY 4.0","url":"x"}]},
      {"id":"FRA","iso2":"fr","name":"France","unitLabel":"communes","totalUnits":35010,"totalRegions":13,
       "flagBox":[-5,41,9.6,51.1]},
      {"id":"VAT","iso2":"va","name":"Vatican","unitLabel":"country","totalUnits":1,"totalRegions":1,"flagBox":[12.44,41.9,12.46,41.91]}],
     "regions":[{"id":"ITA.R.19","name":"Sicilia","c":"ITA"},{"id":"ITA.R.12","name":"Lazio","c":"ITA"},
                {"id":"FRA.R.X","name":"Île-de-France","c":"FRA"}],
     "provinces":[{"id":"ITA.P.283","name":"Messina","c":"ITA","r":"ITA.R.19"}],
     "units":[
      {"id":"ITA.U.083097","name":"Taormina","c":"ITA","r":"ITA.R.19","p":"ITA.P.283","photos":["a","b","c"],
       "days":["2019-08-14","2024-05-01"]},
      {"id":"ITA.U.058091","name":"Roma","c":"ITA","r":"ITA.R.12","photos":["d"],"days":["2024-06-02"]},
      {"id":"FRA.U.75056","name":"Paris","c":"FRA","r":"FRA.R.X","photos":["e"],"days":["2019-03-01"]},
      {"id":"VAT.U.0","name":"Vatican","c":"VAT","photos":["f"],"days":[]}]}
    """

    private func file() throws -> AtlasFile { try AtlasFile.decode(Data(json.utf8)) }

    func testDecodesTheFile() throws {
        let f = try file()
        XCTAssertEqual(f.countries.map(\.id), ["ITA", "FRA", "VAT"])
        XCTAssertEqual(f.country("FRA")?.regionLabel, "regions")  // default
        XCTAssertEqual(f.country("ITA")?.sources.first?.licence, "CC BY 4.0")
        XCTAssertEqual(f.units.first?.p, "ITA.P.283")
        XCTAssertEqual(f.units.first?.years, [2019, 2024])
        XCTAssertEqual(try AtlasFile.decode(Data("{}".utf8)), AtlasFile())
    }

    func testCountsForEveryYear() throws {
        let s = AtlasStats.compute(try file())
        XCTAssertEqual(s.countryCount, 3)
        XCTAssertEqual(s.regions, 4)  // Sicilia, Lazio, Île-de-France, and the Vatican as its own region
        XCTAssertEqual(s.units, 4)
        XCTAssertEqual(s.summary, "3 countries · 4 regions · 4 places")
        let ita = try XCTUnwrap(s.countries.first)
        XCTAssertEqual(ita.id, "ITA")  // most units first
        XCTAssertEqual(ita.headline, "2 / 7,896 comuni")
        XCTAssertEqual(ita.firstDay, "2019-08-14")
        XCTAssertEqual(ita.photos, 4)
        XCTAssertEqual(s.firstDay, "2019-03-01")
    }

    func testYearFilter() throws {
        let f = try file()
        XCTAssertEqual(AtlasStats.years(f), [2024, 2019])
        let y24 = AtlasStats.compute(f, year: 2024)
        XCTAssertEqual(y24.countries.map(\.id), ["ITA"])
        XCTAssertEqual(y24.units, 2)
        XCTAssertEqual(y24.regions, 2)
        XCTAssertEqual(y24.countries[0].days, 2)
        let y19 = AtlasStats.compute(f, year: 2019)
        XCTAssertEqual(Set(y19.visitedUnits), ["ITA.U.083097", "FRA.U.75056"])
        XCTAssertEqual(y19.countries.first { $0.id == "ITA" }?.photos, 2)  // 3 photos over 2 days: half, rounded up
        XCTAssertTrue(AtlasStats.compute(f, year: 2001).countries.isEmpty)
        // undated photos count for "every year" only
        XCTAssertTrue(AtlasStats.compute(f).visitedUnits.contains("VAT.U.0"))
        XCTAssertFalse(y24.visitedUnits.contains("VAT.U.0"))
    }

    func testGreenGrowsStepByStepOnALogScale() {
        XCTAssertEqual(AtlasShade.level(days: 0), 0)
        XCTAssertEqual(AtlasShade.level(days: 1), 0.25, accuracy: 1e-9)
        XCTAssertEqual(AtlasShade.level(days: 0, photos: 3), 0.25, accuracy: 1e-9)  // undated: as one day
        XCTAssertEqual(AtlasShade.level(days: 20), 1, accuracy: 1e-9)
        XCTAssertEqual(AtlasShade.level(days: 200), 1, accuracy: 1e-9)  // capped
        let steps = [1, 2, 5, 10, 20].map { AtlasShade.level(days: $0) }
        XCTAssertEqual(steps, steps.sorted())
        XCTAssertGreaterThan(steps[1] - steps[0], steps[4] - steps[3])  // log: the first days count most
        XCTAssertEqual(AtlasShade.countryTint(share: 0), 0)
        XCTAssertLessThan(AtlasShade.countryTint(share: 0.01), AtlasShade.countryTint(share: 0.5))
        XCTAssertEqual(AtlasShade.countryTint(share: 1), 1, accuracy: 1e-9)
    }

    func testPaintGreenAndFlags() throws {
        let f = try file()
        let green = AtlasPaint(file: f, style: .green)
        guard case let .color(taormina)? = green.unitFill("ITA.U.083097"), case let .color(roma)? = green.unitFill("ITA.U.058091")
        else { return XCTFail("green fills") }
        XCTAssertLessThan(taormina.g, roma.g + 1e-9)  // two days: deeper (darker) green than one
        XCTAssertNil(green.unitFill("ITA.U.000000"))
        XCTAssertNotEqual(green.countryFill("ITA"), AtlasPalette.land(dark: false))
        XCTAssertEqual(green.countryFill("DEU"), AtlasPalette.land(dark: false))  // unexplored: plain grey
        XCTAssertTrue(green.flagsNeeded.isEmpty)
        let flags = AtlasPaint(file: f, style: .flags, dark: true)
        XCTAssertEqual(flags.unitFill("FRA.U.75056"), .flag(iso2: "fr", box: AtlasBox([-5, 41, 9.6, 51.1])))
        XCTAssertEqual(flags.flagsNeeded, ["fr", "it", "va"])
        XCTAssertEqual(flags.countryFill("ITA"), AtlasPalette.land(dark: true))
        XCTAssertNotEqual(green.cacheKey, flags.cacheKey)
        XCTAssertEqual(green.cacheKey, AtlasPaint(file: f, style: .green).cacheKey)
        XCTAssertNotEqual(green.cacheKey, AtlasPaint(file: f, year: 2024, style: .green).cacheKey)
    }

    func testPaletteSeaIsBlueAndNavyNotBlack() {
        for dark in [false, true] {
            let sea = AtlasPalette.oceanDeep(dark: dark), land = AtlasPalette.land(dark: dark)
            XCTAssertGreaterThan(sea.b, sea.r + 0.1)
            XCTAssertNotEqual(sea, land)
        }
        let navy = AtlasPalette.oceanDeep(dark: true)
        XCTAssertGreaterThan(navy.r + navy.g + navy.b, 0.2)
    }

    func testPolylineMatchesGoogleAndRoundTrips() {
        let pts = Polyline.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 5)
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts[0].lat, 38.5, accuracy: 1e-9)
        XCTAssertEqual(pts[0].lon, -120.2, accuracy: 1e-9)
        XCTAssertEqual(pts[2].lon, -126.453, accuracy: 1e-9)
        XCTAssertEqual(Polyline.encode(pts, precision: 5), "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        let ring = [AtlasPoint(lon: 12.4922, lat: 41.8902), AtlasPoint(lon: -0.0001, lat: 0), AtlasPoint(lon: 179.9999, lat: -89.5)]
        XCTAssertEqual(Polyline.decode(Polyline.encode(ring)), ring)
    }

    func testOutlinesHitTestEvenOdd() throws {
        let outer = [AtlasPoint(lon: 0, lat: 0), AtlasPoint(lon: 4, lat: 0), AtlasPoint(lon: 4, lat: 4), AtlasPoint(lon: 0, lat: 4)]
        let hole = [AtlasPoint(lon: 1, lat: 1), AtlasPoint(lon: 2, lat: 1), AtlasPoint(lon: 2, lat: 2), AtlasPoint(lon: 1, lat: 2)]
        let shapes = AtlasShapes(world: [AtlasShape(id: "AAA", b: [0, 0, 4, 4], r: [Polyline.encode(outer), Polyline.encode(hole)])],
                                 units: [AtlasShape(id: "U1", b: [1, 1, 2, 2], r: [Polyline.encode(hole)])])
        let data = try JSONEncoder().encode(shapes)
        let o = try AtlasShapes.decode(data).outlines()
        XCTAssertEqual(o.country(at: AtlasPoint(lon: 3, lat: 3)), "AAA")
        XCTAssertNil(o.country(at: AtlasPoint(lon: 1.5, lat: 1.5)))  // in the hole (San Marino in Italy)
        XCTAssertEqual(o.unit(at: AtlasPoint(lon: 1.5, lat: 1.5)), "U1")
        XCTAssertNil(o.country(at: AtlasPoint(lon: 5, lat: 3)))
    }

    func testProjectionAndAntimeridian() {
        let p = AtlasProjection.pixel(AtlasPoint(lon: 0, lat: 0), width: 4096, height: 2048)
        XCTAssertEqual(p, AtlasProjection.Pixel(x: 2048, y: 1024))
        XCTAssertEqual(AtlasProjection.point(u: 0.75, v: 0.25), AtlasPoint(lon: 90, lat: 45))
        let plain = AtlasProjection.pixelRings([AtlasPoint(lon: 10, lat: 10), AtlasPoint(lon: 11, lat: 10), AtlasPoint(lon: 11, lat: 11)],
                                               width: 360, height: 180)
        XCTAssertEqual(plain.count, 1)
        // A ring across 180°: unwrapped (no point jumps across the texture) and drawn on both sides.
        let fiji = [AtlasPoint(lon: 179, lat: -17), AtlasPoint(lon: -179, lat: -17), AtlasPoint(lon: -179, lat: -18),
                    AtlasPoint(lon: 179, lat: -18)]
        let rings = AtlasProjection.pixelRings(fiji, width: 360, height: 180)
        XCTAssertEqual(rings.count, 2)
        XCTAssertEqual(rings[0].map(\.x), [359, 361, 361, 359])
        XCTAssertEqual(rings[1].map(\.x), [-1, 1, 1, -1])
        let boxes = AtlasProjection.pixelBoxes(AtlasBox([172, 18, 295, 72]), width: 360, height: 180)
        XCTAssertEqual(boxes.count, 2)
        XCTAssertEqual(boxes[1].x, 352 - 360, accuracy: 1e-9)
    }

    func testBoxContainsPastTheAntimeridian() {
        let b = AtlasBox([172, 18, 295, 72])
        XCTAssertTrue(b.contains(AtlasPoint(lon: -100, lat: 40)))
        XCTAssertTrue(b.contains(AtlasPoint(lon: 175, lat: 52)))
        XCTAssertFalse(b.contains(AtlasPoint(lon: 12, lat: 42)))
    }
}

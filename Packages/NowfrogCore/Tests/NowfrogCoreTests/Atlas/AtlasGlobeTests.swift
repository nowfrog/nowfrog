import XCTest
@testable import NowfrogCore

/// Atlas v2 (synthetic data only): the globe's camera and hit test, the flat map, the world card, the travel numbers,
/// the one-time reset of what was seen and the order of the scratch queue.
final class AtlasGlobeTests: XCTestCase {
    // MARK: lat/lon ↔ texture

    func testTextureMappingRoundTrips() {
        for p in [AtlasPoint(lon: 0, lat: 0), AtlasPoint(lon: 12.5, lat: 42), AtlasPoint(lon: -179.5, lat: -60),
                  AtlasPoint(lon: 179.9, lat: 89)] {
            let uv = AtlasProjection.uv(p)
            XCTAssertTrue((0...1).contains(uv.u) && (0...1).contains(uv.v))
            let back = AtlasProjection.point(u: uv.u, v: uv.v)
            XCTAssertEqual(back.lon, p.lon, accuracy: 1e-9)
            XCTAssertEqual(back.lat, p.lat, accuracy: 1e-9)
        }
        XCTAssertEqual(AtlasProjection.uv(AtlasPoint(lon: 0, lat: 90)).v, 0)  // north at the top of the image
        XCTAssertEqual(AtlasProjection.uv(AtlasPoint(lon: -180, lat: 0)).u, 0)
        XCTAssertEqual(AtlasProjection.uv(AtlasPoint(lon: 190, lat: 0)).u, 10.0 / 360, accuracy: 1e-12)  // wrapped
    }

    func testSphereLocalCoordinatesMatchTheTexture() {
        // lon 0 faces +Z, lon 90 E faces +X, the North Pole is +Y
        let a = AtlasGlobeCamera.local(AtlasPoint(lon: 0, lat: 0))
        XCTAssertEqual(a.z, 1, accuracy: 1e-12)
        let e = AtlasGlobeCamera.local(AtlasPoint(lon: 90, lat: 0))
        XCTAssertEqual(e.x, 1, accuracy: 1e-12)
        XCTAssertEqual(AtlasGlobeCamera.local(AtlasPoint(lon: 33, lat: 90)).y, 1, accuracy: 1e-12)
        let p = AtlasPoint(lon: -71.3, lat: -33.4)
        let q = AtlasGlobeCamera.point(local: AtlasGlobeCamera.local(p))
        XCTAssertEqual(q.lon, p.lon, accuracy: 1e-9)
        XCTAssertEqual(q.lat, p.lat, accuracy: 1e-9)
    }

    // MARK: camera

    func testTheCentreFacesTheViewerAndNorthIsUp() {
        let cam = AtlasGlobeCamera(lon: 12.5, lat: 42, distance: 3, width: 400, height: 800)
        let c = cam.screen(cam.center)
        XCTAssertEqual(c.x, 200, accuracy: 1e-9)
        XCTAssertEqual(c.y, 400, accuracy: 1e-9)
        XCTAssertTrue(c.visible)
        let north = cam.screen(AtlasPoint(lon: 12.5, lat: 50))
        XCTAssertLessThan(north.y, 400)  // north up
        XCTAssertEqual(north.x, 200, accuracy: 1e-9)  // no roll
        let east = cam.screen(AtlasPoint(lon: 20, lat: 42))
        XCTAssertGreaterThan(east.x, 200)  // east to the right
        XCTAssertFalse(cam.screen(AtlasPoint(lon: -167.5, lat: -42)).visible)  // the far side
    }

    func testTapGivesTheSamePointBack() throws {
        let cam = AtlasGlobeCamera(lon: -40, lat: 25, distance: 2.2, width: 390, height: 760)
        for p in [AtlasPoint(lon: -40, lat: 25), AtlasPoint(lon: -20, lat: 40), AtlasPoint(lon: -60, lat: 5)] {
            let s = cam.screen(p)
            XCTAssertTrue(s.visible)
            let back = try XCTUnwrap(cam.point(atScreen: s.x, s.y))
            XCTAssertEqual(back.lon, p.lon, accuracy: 1e-6)
            XCTAssertEqual(back.lat, p.lat, accuracy: 1e-6)
        }
        // zoomed out, the corner of the view is off the globe
        XCTAssertNil(AtlasGlobeCamera(distance: 4.5, width: 390, height: 760).point(atScreen: 2, 2))
        let r = cam.discRadius
        XCTAssertNotNil(cam.point(atScreen: 195 + r * 0.98, 380))
        XCTAssertNil(cam.point(atScreen: 195 + r * 1.02, 380))
    }

    func testPitchIsClampedAndYawIsFree() {
        var cam = AtlasGlobeCamera(lon: 170, lat: 50, distance: 2)
        for _ in 0..<50 { cam = cam.dragged(dx: 0, dy: 40) }
        XCTAssertEqual(cam.lat, AtlasGlobeCamera.maxPitch)
        for _ in 0..<100 { cam = cam.dragged(dx: 0, dy: -40) }
        XCTAssertEqual(cam.lat, -AtlasGlobeCamera.maxPitch)
        let before = cam.lon
        cam = cam.dragged(dx: -60, dy: 0)  // dragging left turns east into view
        XCTAssertGreaterThan(AtlasGlobeCamera.wrap(cam.lon - before), 0)
        for _ in 0..<200 { cam = cam.dragged(dx: -80, dy: 0) }
        XCTAssertTrue((-180..<180).contains(cam.lon))  // wraps round for ever
        XCTAssertEqual(AtlasGlobeCamera(lat: 89).lat, 60)
    }

    func testDragFollowsTheFingerAtTheCentre() throws {
        let cam = AtlasGlobeCamera(lon: 0, lat: 0, distance: 2, width: 400, height: 800)
        let moved = cam.dragged(dx: 10, dy: 0)
        // the point that was under the centre is now 10 points to the right
        let s = moved.screen(AtlasPoint(lon: 0, lat: 0))
        XCTAssertEqual(s.x, 210, accuracy: 0.2)
    }

    func testPinchHasLimits() {
        let cam = AtlasGlobeCamera(distance: 3)
        XCTAssertEqual(cam.pinched(from: 3, scale: 2).distance, 2, accuracy: 1e-9)
        XCTAssertEqual(cam.pinched(from: 3, scale: 1000).distance, AtlasGlobeCamera.minDistance)
        XCTAssertEqual(cam.pinched(from: 3, scale: 0.01).distance, cam.farthest)
    }

    func testHomeShowsTheWholeGlobeWithSkyAround() {
        for (w, h) in [(390.0, 844.0), (844.0, 390.0), (390.0, 640.0)] {
            var cam = AtlasGlobeCamera(width: w, height: h)
            cam.distance = cam.wholeGlobeDistance()
            // the disc's radius on screen: 84 % of the narrower side across, sky left on both sides
            let r = cam.focal / (cam.distance * cam.distance - 1).squareRoot()
            XCTAssertEqual(2 * r / min(w, h), 0.84, accuracy: 1e-9)
            XCTAssertGreaterThan(cam.farthest, cam.distance)
            XCTAssertFalse(cam.wantsDetail)
            // the edge of the disc is where taps stop finding the globe
            XCTAssertNotNil(cam.point(atScreen: w / 2 + r * 0.98, h / 2))
            XCTAssertNil(cam.point(atScreen: w / 2 + r * 1.02, h / 2))
        }
    }

    func testFramingAPlaceFillsTheView() {
        let cam = AtlasGlobeCamera(width: 400, height: 800)
        let italy = AtlasBox(west: 6.6, south: 36.6, east: 18.5, north: 47.1)
        let f = cam.framing(italy)
        XCTAssertEqual(f.lon, 12.55, accuracy: 1e-9)
        XCTAssertEqual(f.lat, 41.85, accuracy: 1e-9)
        let a = f.screen(AtlasPoint(lon: 12.55, lat: 47.1)), b = f.screen(AtlasPoint(lon: 12.55, lat: 36.6))
        let tall = (b.y - a.y) / 800
        XCTAssertGreaterThan(tall, 0.3)
        XCTAssertLessThan(tall, 0.95)
        // a tiny place stops at the reveal's closest distance, not inside the globe
        let comune = AtlasBox(west: 15.27, south: 37.84, east: 15.30, north: 37.87)
        XCTAssertEqual(cam.framing(comune, minDistance: AtlasGlobeCamera.revealMinDistance).distance,
                       AtlasGlobeCamera.revealMinDistance)
        let far = AtlasGlobeCamera.interpolate(AtlasGlobeCamera(lon: 170, lat: 0, distance: 2),
                                               AtlasGlobeCamera(lon: -170, lat: 0, distance: 2), 0.5)
        XCTAssertEqual(abs(far.lon), 180, accuracy: 1e-9)  // the short way, across the antimeridian
    }

    func testDetailLevelPastTheThreshold() throws {
        let world = AtlasGlobeCamera(distance: 3.5, width: 390, height: 760)
        XCTAssertFalse(world.wantsDetail)
        let close = AtlasGlobeCamera(lon: 12.5, lat: 42, distance: 1.25, width: 390, height: 760)
        XCTAssertTrue(close.wantsDetail)
        let box = try XCTUnwrap(close.visibleBox())
        XCTAssertTrue(box.contains(close.center))
        XCTAssertLessThan(box.width, 60)
        let size = close.detailSize(box, pixelsPerPoint: 3)
        XCTAssertLessThanOrEqual(max(size.width, size.height), 2048)
        XCTAssertNil(AtlasGlobeCamera(lon: 179, lat: 0, distance: 1.25).visibleBox())  // across 180°: world texture
    }

    // MARK: point in country

    private func square(_ id: String, _ w: Double, _ s: Double, _ e: Double, _ n: Double,
                        holes: [[AtlasPoint]] = []) -> AtlasOutline {
        let ring = [AtlasPoint(lon: w, lat: s), AtlasPoint(lon: e, lat: s), AtlasPoint(lon: e, lat: n), AtlasPoint(lon: w, lat: n)]
        return AtlasOutline(id: id, box: AtlasBox(west: w, south: s, east: e, north: n), rings: [ring] + holes)
    }

    func testCountryLookupWithEnclavesAndTheAntimeridian() {
        let hole = [AtlasPoint(lon: 12, lat: 43), AtlasPoint(lon: 13, lat: 43), AtlasPoint(lon: 13, lat: 44),
                    AtlasPoint(lon: 12, lat: 44)]
        let big = square("AAA", 6, 36, 19, 47, holes: [hole])
        let enclave = square("BBB", 12, 43, 13, 44)
        let wide = AtlasOutline(id: "CCC", box: AtlasBox(west: 175, south: -20, east: 185, north: -15),
                                rings: [[AtlasPoint(lon: 175, lat: -20), AtlasPoint(lon: 180, lat: -20),
                                         AtlasPoint(lon: 180, lat: -15), AtlasPoint(lon: 175, lat: -15)],
                                        [AtlasPoint(lon: -180, lat: -20), AtlasPoint(lon: -175, lat: -20),
                                         AtlasPoint(lon: -175, lat: -15), AtlasPoint(lon: -180, lat: -15)]])
        let index = AtlasCountryIndex([big, enclave, wide])
        XCTAssertEqual(index.country(at: AtlasPoint(lon: 10, lat: 40))?.id, "AAA")
        XCTAssertEqual(index.country(at: AtlasPoint(lon: 12.5, lat: 43.5))?.id, "BBB")
        XCTAssertNil(index.country(at: AtlasPoint(lon: 30, lat: 40)))  // sea
        XCTAssertEqual(index.country(at: AtlasPoint(lon: 177, lat: -17))?.id, "CCC")
        XCTAssertEqual(index.country(at: AtlasPoint(lon: -177, lat: -17))?.id, "CCC")
        // the same answer as the plain scan
        let outlines = AtlasOutlines(world: [big, enclave, wide])
        for lon in stride(from: -180.0, to: 180, by: 7.3) {
            for lat in stride(from: -60.0, to: 60, by: 4.1) {
                let p = AtlasPoint(lon: lon, lat: lat)
                XCTAssertEqual(index.country(at: p)?.id, outlines.country(at: p))
            }
        }
    }

    func testMainBoxIgnoresFarIslands() {
        let main = [AtlasPoint(lon: 0, lat: 40), AtlasPoint(lon: 10, lat: 40), AtlasPoint(lon: 10, lat: 50),
                    AtlasPoint(lon: 0, lat: 50)]
        let island = [AtlasPoint(lon: 55, lat: -21), AtlasPoint(lon: 56, lat: -21), AtlasPoint(lon: 56, lat: -20)]
        let o = AtlasOutline(id: "FRX", box: AtlasBox(west: 0, south: -21, east: 56, north: 50), rings: [island, main])
        XCTAssertEqual(o.mainBox, AtlasBox(west: 0, south: 40, east: 10, north: 50))
        XCTAssertEqual(o.rings(near: o.mainBox, degrees: 3).count, 1)
        XCTAssertEqual(o.center, AtlasPoint(lon: 5, lat: 45))
    }

    func testLabelsSitOnLand() {
        // a "C" open to the east: the box centre is in the bay
        let c = [AtlasPoint(lon: 0, lat: 0), AtlasPoint(lon: 10, lat: 0), AtlasPoint(lon: 10, lat: 2), AtlasPoint(lon: 2, lat: 2),
                 AtlasPoint(lon: 2, lat: 8), AtlasPoint(lon: 10, lat: 8), AtlasPoint(lon: 10, lat: 10), AtlasPoint(lon: 0, lat: 10)]
        let o = AtlasOutline(id: "CCC", box: AtlasBox(west: 0, south: 0, east: 10, north: 10), rings: [c])
        XCTAssertFalse(o.contains(o.center))
        XCTAssertTrue(o.contains(o.labelPoint))
        XCTAssertEqual(square("SQR", 0, 0, 4, 4).labelPoint, AtlasPoint(lon: 2, lat: 2))
    }

    // MARK: flat map

    func testFlatMapRoundTripsAndZoomsAroundTheFinger() {
        let p = AtlasFlatProjection(box: AtlasBox(west: 6, south: 36, east: 19, north: 47), width: 300, height: 400)
        let c = p.view(AtlasPoint(lon: 12.5, lat: 41.5))
        XCTAssertEqual(c.x, 150, accuracy: 1e-9)
        XCTAssertEqual(c.y, 200, accuracy: 1e-9)
        let q = AtlasPoint(lon: 9, lat: 45)
        let v = p.view(q)
        XCTAssertLessThan(v.y, 200)  // north up
        let back = p.point(v.x, v.y)
        XCTAssertEqual(back.lon, 9, accuracy: 1e-9)
        XCTAssertEqual(back.lat, 45, accuracy: 1e-9)
        let z = p.zoomed(by: 4, at: v.x, v.y)
        let still = z.view(q)
        XCTAssertEqual(still.x, v.x, accuracy: 1e-6)
        XCTAssertEqual(still.y, v.y, accuracy: 1e-6)
        XCTAssertEqual(p.zoomed(by: 0.1, at: 0, 0).scale, 1)
    }

    // MARK: world card and the country sheet

    private func file() -> AtlasFile {
        AtlasFile(countries: [
            AtlasCountry(id: "ITA", iso2: "it", name: "Testland", unitLabel: "comuni", regionLabel: "regioni",
                         totalUnits: 100, totalRegions: 5),
            AtlasCountry(id: "FRA", iso2: "fr", name: "Otherland", unitLabel: "communes", totalUnits: 50, totalRegions: 3),
            AtlasCountry(id: "JPN", iso2: "jp", name: "Farland", totalUnits: 10, totalRegions: 2),
        ], regions: [AtlasRegion(id: "ITA.R.1", name: "North", c: "ITA"), AtlasRegion(id: "ITA.R.2", name: "South", c: "ITA"),
                     AtlasRegion(id: "FRA.R.1", name: "Coast", c: "FRA"), AtlasRegion(id: "JPN.R.1", name: "Isle", c: "JPN")],
        units: [
            AtlasUnit(id: "ITA.U.1", name: "Home", c: "ITA", r: "ITA.R.1", photos: ["a", "b", "c", "d"],
                      days: ["2020-01-01", "2020-03-01", "2021-01-02", "2022-05-05", "2022-05-10"]),
            AtlasUnit(id: "ITA.U.2", name: "Beach", c: "ITA", r: "ITA.R.2", photos: ["e"], days: ["2021-08-01"]),
            AtlasUnit(id: "FRA.U.1", name: "Port", c: "FRA", r: "FRA.R.1", photos: ["f", "g"],
                      days: ["2021-06-01", "2021-06-02", "2021-06-05"]),
            AtlasUnit(id: "JPN.U.1", name: "Temple", c: "JPN", r: "JPN.R.1", photos: ["h"],
                      days: ["2022-05-06", "2022-05-07", "2022-05-08"]),
        ])
    }

    func testWorldCardShowsTheWorldOnly() {
        let w = AtlasWorldStats.compute(AtlasStats.compute(file()))
        XCTAssertEqual(w.countries, 3)
        XCTAssertEqual(w.continents, [.asia, .europe])
        XCTAssertEqual(w.regions, 4)
        XCTAssertEqual(w.places, 4)
        XCTAssertEqual(w.firstDay, "2020-01-01")
        XCTAssertEqual(w.sharePercent, "2%")  // 3 / 195
        XCTAssertEqual(AtlasWorldStats.compute(AtlasStats.compute(AtlasFile())).sharePercent, "0%")
        XCTAssertEqual(AtlasContinent.of("ita"), .europe)
        XCTAssertEqual(AtlasContinent.of("BRA"), .southAmerica)
        XCTAssertNil(AtlasContinent.of("XXX"))
    }

    func testCountrySheetDetails() {
        let d = AtlasCountryDetail.make("ITA", file: file())
        XCTAssertEqual(d.flag, "🇮🇹")
        XCTAssertEqual(d.firstDay, "2020-01-01")
        XCTAssertEqual(d.lastDay, "2022-05-10")
        XCTAssertEqual(d.years, [2020, 2021, 2022])
        XCTAssertEqual(d.photos, 5)
        XCTAssertEqual(d.unitsHeadline, "2 / 100 comuni")
        XCTAssertEqual(d.regionsHeadline, "2 / 5 regioni")
        XCTAssertEqual(d.visitedUnits.map(\.id), ["ITA.U.1", "ITA.U.2"])  // most days first
        XCTAssertTrue(d.visited)
        let y = AtlasCountryDetail.make("ITA", file: file(), year: 2021)
        XCTAssertEqual(y.visitedUnits.count, 2)
        XCTAssertEqual(y.years, [2021])
        let none = AtlasCountryDetail.make("DEU", file: file(), country: AtlasCountry(id: "DEU", iso2: "de", name: "Plain"))
        XCTAssertFalse(none.visited)
        XCTAssertEqual(none.name, "Plain")
        XCTAssertEqual(AtlasCountryDetail.flagEmoji(""), "🏳️")
    }

    // MARK: travel numbers from the photo dates

    func testDaysAbroadTripsAndTheFarthestPlace() throws {
        let centers = ["ITA.U.1": AtlasPoint(lon: 12.5, lat: 41.9), "FRA.U.1": AtlasPoint(lon: 5.4, lat: 43.3),
                       "JPN.U.1": AtlasPoint(lon: 135.8, lat: 35.0)]
        let home = try XCTUnwrap(AtlasTravelStats.homeUnit(file()))
        XCTAssertEqual(home, "ITA.U.1")
        let t = AtlasTravelStats.compute(file(), centers: centers, homePoint: centers[home])
        XCTAssertEqual(t.daysAbroad, 6)
        // 1-2 June and 5 June: a gap of two days without photos is bridged; Japan, a year later, is another trip
        XCTAssertEqual(t.trips.map(\.start), ["2021-06-01", "2022-05-06"])
        XCTAssertEqual(t.trips[0].length, 5)
        XCTAssertEqual(t.trips[0].photoDays, 3)
        XCTAssertEqual(t.trips[1].countries, ["JPN"])
        XCTAssertEqual(t.longest?.start, "2021-06-01")
        XCTAssertEqual(t.tripOfYear(2022)?.start, "2022-05-06")
        XCTAssertNil(t.tripOfYear(2019))
        XCTAssertEqual(t.farthest?.id, "JPN.U.1")
        XCTAssertEqual(try XCTUnwrap(t.farthest?.kilometres), 9_900, accuracy: 300)
        XCTAssertTrue(t.missing.isEmpty)
    }

    func testTravelNumbersSaySoWhenTheDataLacksDates() {
        let f = AtlasFile(units: [AtlasUnit(id: "FRA.U.1", name: "P", c: "FRA", photos: ["x"])])
        let t = AtlasTravelStats.compute(f)
        XCTAssertEqual(t.daysAbroad, 0)
        XCTAssertNil(t.longest)
        XCTAssertNil(t.farthest)
        XCTAssertEqual(t.missing.count, 2)
    }

    func testDayNumbers() {
        XCTAssertEqual(AtlasTravelStats.dayNumber("1970-01-01"), 0)
        XCTAssertEqual(AtlasTravelStats.dayNumber("2024-03-01").map { $0 - AtlasTravelStats.dayNumber("2024-02-28")! }, 2)
        XCTAssertEqual(AtlasTravelStats.dayString(AtlasTravelStats.dayNumber("2026-12-26")!), "2026-12-26")
        XCTAssertNil(AtlasTravelStats.dayNumber("2026-13-01"))
    }

    // MARK: replay year by year

    func testReplayColoursTheGlobeYearByYear() {
        let f = file()
        XCTAssertEqual(AtlasReplay.years(f, now: 2023), [2020, 2021, 2022, 2023])
        XCTAssertEqual(AtlasReplay.years(AtlasFile(), now: 2023), [])
        let y2020 = f.through(year: 2020)
        XCTAssertEqual(y2020.units.map(\.id), ["ITA.U.1"])
        XCTAssertEqual(y2020.units[0].days, ["2020-01-01", "2020-03-01"])
        let y2021 = f.through(year: 2021)
        XCTAssertEqual(Set(y2021.units.map(\.id)), ["ITA.U.1", "ITA.U.2", "FRA.U.1"])
        XCTAssertEqual(AtlasStats.compute(f.through(year: 2022)).countries.count, 3)
        // cumulative: each year shows at least what the year before showed
        XCTAssertTrue(Set(y2020.units.map(\.id)).isSubset(of: Set(y2021.units.map(\.id))))
    }

    // MARK: one-time reset of the seen places

    func testSeenFromAnOlderVersionCountsAsNeverOpenedOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-seen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("atlas-seen.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // a file written by 1.2.0
        try Data(#"{"version":1,"countries":["ITA"],"units":["ITA.U.1"]}"#.utf8).write(to: url)
        guard case .loaded(let old) = AtlasSeen.load(from: url) else { return XCTFail("expected loaded") }
        XCTAssertEqual(old.version, 1)
        XCTAssertNil(AtlasSeen.current(old))  // everything is new
        let f = file()
        let plan = AtlasRevealPlan.make(file: f, stats: AtlasStats.compute(f), seen: AtlasSeen.current(old))
        XCTAssertEqual(plan.newCountries.count, 3)
        // the first place scratched saves the new version: the reset never happens again
        try plan.seen(afterSteps: 1, base: AtlasSeen.current(old)).save(to: url)
        guard case .loaded(let saved) = AtlasSeen.load(from: url) else { return XCTFail("expected loaded") }
        XCTAssertEqual(saved.version, AtlasSeen.currentVersion)
        XCTAssertNotNil(AtlasSeen.current(saved))
        let again = AtlasRevealPlan.make(file: f, stats: AtlasStats.compute(f), seen: AtlasSeen.current(saved))
        XCTAssertEqual(again.steps.count, plan.steps.count - 1)  // the rest is still to scratch, once
        let done = plan.seen(afterSteps: plan.steps.count, base: nil)
        XCTAssertTrue(AtlasRevealPlan.make(file: f, stats: AtlasStats.compute(f), seen: done).isEmpty)
        // the manual marks are another file: untouched by all this
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("atlas-marks.json").path))
    }

    // MARK: the scratch queue

    func testRevealQueueGoesInOrderOfFirstVisitOneAtATime() {
        let f = file()
        let seen = AtlasSeen(countries: ["ITA"], units: ["ITA.U.1"])
        let plan = AtlasRevealPlan.make(file: f, stats: AtlasStats.compute(f), seen: seen)
        // France first visited in June 2021, the new comune in August 2021, Japan in 2022
        XCTAssertEqual(plan.steps.map(\.id), ["FRA", "ITA.U.2", "JPN"])
        XCTAssertEqual(plan.steps.map(\.isCountry), [true, false, true])
        XCTAssertEqual(plan.steps[0].revealed, AtlasSeen(countries: ["FRA"], units: ["FRA.U.1"]))
        // before any scratch, the globe shows none of the new places; after each, one more
        let s0 = AtlasStats.compute(plan.file(f, afterSteps: 0))
        XCTAssertEqual(Set(s0.countries.map(\.id)), ["ITA"])
        XCTAssertEqual(s0.visitedUnits, ["ITA.U.1"])
        let s1 = AtlasStats.compute(plan.file(f, afterSteps: 1))
        XCTAssertEqual(Set(s1.countries.map(\.id)), ["ITA", "FRA"])
        let s2 = AtlasStats.compute(plan.file(f, afterSteps: 2))
        XCTAssertTrue(s2.visitedUnits.contains("ITA.U.2"))
        XCTAssertFalse(s2.visitedUnits.contains("JPN.U.1"))
        XCTAssertEqual(plan.file(f, afterSteps: 3), f)
        XCTAssertEqual(plan.seen(afterSteps: 1, base: seen).countries, ["ITA", "FRA"])
        // capped: the steps kept are the most recent; the rest is revealed with the last one
        let capped = AtlasRevealPlan.make(file: f, stats: AtlasStats.compute(f), seen: seen, maxSteps: 1)
        XCTAssertEqual(capped.steps.map(\.id), ["JPN"])
        XCTAssertEqual(Set(AtlasStats.compute(capped.file(f, afterSteps: 0)).countries.map(\.id)), ["ITA"])
        XCTAssertEqual(capped.file(f, afterSteps: 1), f)
    }

    func testPaletteFollowsTerrae() {
        for dark in [false, true] {
            let sea = AtlasPalette.oceanDeep(dark: dark), land = AtlasPalette.land(dark: dark)
            XCTAssertGreaterThan(sea.b, sea.r + 0.25)  // a real blue
            XCTAssertEqual(land.r, land.b, accuracy: 0.05)  // neutral grey
            let visited = AtlasPalette.visitedCountry(dark: dark)
            XCTAssertGreaterThan(visited.g, visited.r + 0.2)  // green
        }
        let f = file()
        let p = AtlasPaint(file: f)
        XCTAssertEqual(p.countryFill("JPN"), AtlasPalette.visitedCountry(dark: false))
        XCTAssertEqual(p.countryFill("DEU"), AtlasPalette.land(dark: false))
    }
}

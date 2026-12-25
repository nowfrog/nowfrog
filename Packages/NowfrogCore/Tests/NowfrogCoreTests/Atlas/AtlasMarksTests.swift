import XCTest
@testable import NowfrogCore

final class AtlasMarksTests: XCTestCase {
    private func file() -> AtlasFile {
        AtlasFile(
            countries: [AtlasCountry(id: "ITA", iso2: "it", name: "Italy", unitLabel: "comuni", regionLabel: "regioni",
                                     totalUnits: 7896, totalRegions: 20, flagBox: [6.6, 35.5, 18.5, 47.1])],
            regions: [AtlasRegion(id: "ITA.R.19", name: "Sicilia", c: "ITA")],
            units: [AtlasUnit(id: "ITA.U.083097", name: "Taormina", c: "ITA", r: "ITA.R.19", photos: ["a"],
                              days: ["2024-05-01"])])
    }

    private let japan = AtlasCountry(id: "JPN", iso2: "jp", name: "Japan", unitLabel: "municipalities",
                                     totalUnits: 1741, totalRegions: 47, flagBox: [122.9, 24, 146, 45.6])

    private func marks() -> AtlasMarks {
        var m = AtlasMarks()
        m.add(AtlasMark(id: "ITA.U.083048", level: .unit, name: "Messina", country: "ITA", region: "ITA.R.19",
                        marked: "2026-12-25"))
        m.add(AtlasMark(id: "ITA.U.083097", level: .unit, name: "Taormina", country: "ITA", region: "ITA.R.19",
                        marked: "2026-12-25"))
        m.add(AtlasMark(id: "ITA.R.12", level: .region, name: "Lazio", country: "ITA", marked: "2026-12-25"))
        m.add(AtlasMark(id: "JPN", level: .country, name: "Japan", country: "JPN", marked: "2026-12-25",
                        countryInfo: japan))
        return m
    }

    func testMarksMergeWithThePhotoPlaces() {
        let f = file().merging(marks())
        XCTAssertEqual(f.countries.map(\.id), ["ITA", "JPN"])
        XCTAssertEqual(f.country("JPN")?.unitLabel, "municipalities")
        XCTAssertEqual(f.units.map(\.id), ["ITA.U.083097", "ITA.U.083048"])
        XCTAssertEqual(f.units.map(\.manual), [true, true])
        XCTAssertEqual(f.units[0].photos, ["a"])  // photos kept
        XCTAssertEqual(f.region("ITA.R.12")?.name, "Lazio")
        XCTAssertEqual(f.markedRegions, ["ITA.R.12"])
        XCTAssertEqual(f.markedCountries, ["JPN"])
        XCTAssertEqual(file().merging(AtlasMarks()), file())
    }

    func testMarkedPlacesCountAsVisited() {
        let s = AtlasStats.compute(file().merging(marks()))
        XCTAssertEqual(s.summary, "2 countries · 2 regions · 2 places")
        XCTAssertEqual(s.visitedUnits, ["ITA.U.083097", "ITA.U.083048"])
        XCTAssertEqual(s.visitedRegions, ["ITA.R.19", "ITA.R.12"])
        let jpn = s.countries.first { $0.id == "JPN" }
        XCTAssertEqual(jpn?.marked, true)
        XCTAssertEqual(jpn?.headline, "0 / 1,741 municipalities")
        XCTAssertEqual(s.countries.first { $0.id == "ITA" }?.headline, "2 / 7,896 comuni")
        // marks are undated: a year shows only the photos of that year
        let y = AtlasStats.compute(file().merging(marks()), year: 2024)
        XCTAssertEqual(y.summary, "1 country · 1 region · 1 place")
    }

    func testUnmarkingKeepsPhotoVisits() {
        var m = marks()
        m.remove("ITA.U.083097")
        m.remove("ITA.U.083048")
        XCTAssertFalse(m.contains("ITA.U.083048"))
        let s = AtlasStats.compute(file().merging(m))
        XCTAssertEqual(s.visitedUnits, ["ITA.U.083097"])  // still photographed
    }

    func testManualPlacesAreGreenLikeOneDay() {
        XCTAssertEqual(AtlasShade.level(days: 0, photos: 0, manual: true), AtlasShade.level(days: 1))
        XCTAssertEqual(AtlasShade.level(days: 0), 0)
        let p = AtlasPaint(file: file().merging(marks()))
        XCTAssertEqual(p.unitFill("ITA.U.083048"), .color(AtlasPalette.green(level: 0.25, dark: false)))
        XCTAssertNotNil(p.regionFill("ITA.R.12", country: "ITA"))
        XCTAssertNil(p.regionFill("ITA.R.19", country: "ITA"))  // visited through units, not marked as a whole
        XCTAssertNotEqual(p.countryFill("JPN"), AtlasPalette.land(dark: false))  // marked country: a little green
        XCTAssertNil(p.countryFlag("JPN"))
        let flags = AtlasPaint(file: file().merging(marks()), style: .flags)
        XCTAssertEqual(flags.countryFlag("JPN"), .flag(iso2: "jp", box: AtlasBox([122.9, 24, 146, 45.6])))
        XCTAssertNotEqual(AtlasPaint(file: file()).cacheKey, p.cacheKey)
    }

    func testMarksSaveAndLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-marks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("atlas-marks.json")
        XCTAssertEqual(AtlasMarks.load(from: url), AtlasMarks())  // none yet: empty
        try marks().save(to: url)
        XCTAssertEqual(AtlasMarks.load(from: url), marks())
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(AtlasMarks.load(from: url), AtlasMarks())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))  // moved aside, not lost
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(aside.count, 1)
        XCTAssertTrue(aside[0].hasPrefix("atlas-marks.unreadable-"))
    }

    // MARK: - New since last seen

    private func bigFile() -> AtlasFile {
        AtlasFile(
            countries: [AtlasCountry(id: "ITA", name: "Italy", unitLabel: "comuni"),
                        AtlasCountry(id: "FRA", name: "France", unitLabel: "communes"),
                        AtlasCountry(id: "PRT", name: "Portugal", unitLabel: "parishes")],
            units: [AtlasUnit(id: "ITA.U.1", name: "A", c: "ITA", photos: ["1"], days: ["2020-01-01"]),
                    AtlasUnit(id: "ITA.U.2", name: "B", c: "ITA", photos: ["2"], days: ["2025-06-01"]),
                    AtlasUnit(id: "ITA.U.3", name: "C", c: "ITA", photos: ["3"], days: ["2025-07-01"]),
                    AtlasUnit(id: "ITA.U.4", name: "D", c: "ITA", photos: ["4"], days: ["2025-08-01"]),
                    AtlasUnit(id: "FRA.U.1", name: "P", c: "FRA", photos: ["5"], days: ["2025-07-15"]),
                    AtlasUnit(id: "PRT.U.1", name: "L", c: "PRT", photos: ["6"], days: ["2019-01-01"])])
    }

    func testRevealsOnlyWhatIsNewSinceTheLastLook() {
        let f = bigFile()
        let s = AtlasStats.compute(f)
        let seen = AtlasSeen(countries: ["ITA", "PRT"], units: ["ITA.U.1", "PRT.U.1"])
        let plan = AtlasRevealPlan.make(file: f, stats: s, seen: seen)
        XCTAssertEqual(plan.newCountries, ["FRA"])
        XCTAssertEqual(plan.newUnits, ["FRA.U.1", "ITA.U.2", "ITA.U.3", "ITA.U.4"])
        XCTAssertEqual(plan.steps, [.unit(id: "ITA.U.2", country: "ITA"), .unit(id: "ITA.U.3", country: "ITA"),
                                    .country(id: "FRA", units: ["FRA.U.1"]), .unit(id: "ITA.U.4", country: "ITA")])
        XCTAssertEqual(plan.summary, "+3 comuni, +1 commune, +1 country")
        XCTAssertTrue(plan.silent.isEmpty)
        // once played, nothing is left
        let after = AtlasRevealPlan.make(file: f, stats: s, seen: seen.union(.of(s)))
        XCTAssertTrue(after.isEmpty)
        XCTAssertEqual(after.summary, "")
    }

    func testFirstOpenRevealsEverythingCappedToTheMostRecent() {
        let f = bigFile()
        let plan = AtlasRevealPlan.make(file: f, stats: AtlasStats.compute(f), seen: nil, maxSteps: 2)
        XCTAssertEqual(plan.newCountries.sorted(), ["FRA", "ITA", "PRT"])
        // whole countries: PRT (2019), ITA (2020), FRA (2025); the 2 most recent are animated
        XCTAssertEqual(plan.steps.map(\.country), ["ITA", "FRA"])
        XCTAssertEqual(plan.silent, ["PRT.U.1"])
        XCTAssertEqual(plan.summary, "+4 comuni, +1 commune, +1 parish, +3 countries")
    }

    func testMarkedPlacesAreRevealedToo() {
        var m = AtlasMarks()
        m.add(AtlasMark(id: "ITA.U.9", level: .unit, name: "Z", country: "ITA", marked: "2026-12-25"))
        let f = bigFile().merging(m)
        let s = AtlasStats.compute(f)
        let plan = AtlasRevealPlan.make(file: f, stats: s, seen: .of(AtlasStats.compute(bigFile())))
        XCTAssertEqual(plan.steps, [.unit(id: "ITA.U.9", country: "ITA")])
        XCTAssertEqual(plan.summary, "+1 comune")
    }

    func testMarksThatCannotBeReadNowAreNotTakenAsEmpty() throws {
        // a path that exists but cannot be read as a file (like a locked, protected file): unavailable, not empty
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-locked-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("atlas-marks.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertNil(AtlasMarks.load(from: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))  // left alone
        guard case .unavailable = AtlasSeen.load(from: url) else { return XCTFail("expected unavailable") }
    }

    func testSeenSaveLoadAndMigrate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-seen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("Documents/Atlas/atlas-seen.json")
        let url = dir.appendingPathComponent("Support/nowfrog/atlas-seen.json")
        guard case .missing = AtlasSeen.load(from: url) else { return XCTFail("expected missing") }
        let seen = AtlasSeen(countries: ["ITA"], units: ["ITA.U.1"])
        try seen.save(to: old)
        AtlasJSONFile.migrate(from: old, to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        guard case .loaded(let back) = AtlasSeen.load(from: url) else { return XCTFail("expected loaded") }
        XCTAssertEqual(back, seen)
        // never over a newer file
        try AtlasSeen().save(to: old)
        AtlasJSONFile.migrate(from: old, to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
    }

    func testSingularLabels() {
        XCTAssertEqual(AtlasLabels.singular("comuni"), "comune")
        XCTAssertEqual(AtlasLabels.singular("counties"), "county")
        XCTAssertEqual(AtlasLabels.singular("communes"), "commune")
        XCTAssertEqual(AtlasLabels.singular("parishes"), "parish")
        XCTAssertEqual(AtlasLabels.singular("municipalities"), "municipality")
        XCTAssertEqual(AtlasLabels.singular("units"), "unit")
    }

    // MARK: - Scratch

    private typealias P = AtlasProjection.Pixel
    private let square: [[P]] = [[P(x: 0, y: 0), P(x: 100, y: 0), P(x: 100, y: 100), P(x: 0, y: 100)]]

    func testCoverageOfAScratchedHalf() {
        var m = AtlasScratchMask(rings: square, resolution: 50)
        XCTAssertEqual(m.insideCount, 2500)
        XCTAssertEqual(m.coverage, 0)
        for y in stride(from: 1.0, through: 99, by: 2) {
            m.scratch(from: P(x: 0, y: y), to: P(x: 49.9, y: y), radius: 1.2)
        }
        XCTAssertEqual(m.coverage, 0.5, accuracy: 0.03)
        XCTAssertFalse(m.isRevealed)
        for y in stride(from: 1.0, through: 99, by: 2) {
            m.scratch(from: P(x: 50, y: y), to: P(x: 70, y: y), radius: 1.2)
        }
        XCTAssertTrue(m.isRevealed)  // 70 % ≥ 60 %: the rest clears by itself
    }

    func testScratchingOutsideThePlaceDoesNotCount() {
        // a triangle: the box's other half is outside
        let tri: [[P]] = [[P(x: 0, y: 0), P(x: 100, y: 0), P(x: 0, y: 100)]]
        var m = AtlasScratchMask(rings: tri, resolution: 40)
        XCTAssertEqual(Double(m.insideCount), 800, accuracy: 30)
        m.scratch(at: P(x: 90, y: 90), radius: 12)  // the empty corner
        XCTAssertEqual(m.coverage, 0)
        XCTAssertTrue(m.isInside(P(x: 10, y: 10)))
        XCTAssertFalse(m.isInside(P(x: 90, y: 90)))
    }

    func testHolesAreNotPartOfThePlace() {
        let withHole: [[P]] = square + [[P(x: 25, y: 25), P(x: 75, y: 25), P(x: 75, y: 75), P(x: 25, y: 75)]]
        var m = AtlasScratchMask(rings: withHole, resolution: 40)
        XCTAssertEqual(Double(m.insideCount), 1600 * 0.75, accuracy: 10)
        m.scratch(at: P(x: 50, y: 50), radius: 20)  // inside the hole only
        XCTAssertEqual(m.coverage, 0)
    }

    func testATinyPlaceIsScratchedAtTheFirstTouch() {
        var m = AtlasScratchMask(rings: [[P(x: 0, y: 0), P(x: 0.001, y: 0), P(x: 0, y: 0.001)]], resolution: 4)
        m.scratch(at: P(x: 0.0003, y: 0.0003), radius: 5)
        XCTAssertTrue(m.isRevealed)
    }

    func testTheAutomaticZigZagScratchesTheWholePlace() {
        for (rings, brush) in [(square, 14.0),
                               ([[P(x: 0, y: 0), P(x: 400, y: 0), P(x: 400, y: 30), P(x: 0, y: 30)]], 9.0),
                               ([[P(x: 0, y: 0), P(x: 100, y: 0), P(x: 0, y: 100)]], 10.0)] {
            let xs = rings[0].map(\.x), ys = rings[0].map(\.y)
            let path = AtlasStrokes.zigzag(minX: xs.min()!, minY: ys.min()!, maxX: xs.max()!, maxY: ys.max()!,
                                           brush: brush, seed: 7)
            var m = AtlasScratchMask(rings: rings, resolution: 80)
            m.scratch(path: path, radius: brush / 2)
            XCTAssertGreaterThan(m.coverage, 0.97, "\(rings)")
        }
        // same seed, same strokes; another place, other strokes
        let a = AtlasStrokes.zigzag(minX: 0, minY: 0, maxX: 10, maxY: 10, brush: 2, seed: AtlasStrokes.seed("ITA.U.1"))
        XCTAssertEqual(a, AtlasStrokes.zigzag(minX: 0, minY: 0, maxX: 10, maxY: 10, brush: 2, seed: AtlasStrokes.seed("ITA.U.1")))
        XCTAssertNotEqual(a, AtlasStrokes.zigzag(minX: 0, minY: 0, maxX: 10, maxY: 10, brush: 2, seed: AtlasStrokes.seed("ITA.U.2")))
    }

    func testPointAlongAStroke() throws {
        let path = [P(x: 0, y: 0), P(x: 10, y: 0), P(x: 10, y: 10)]
        XCTAssertEqual(AtlasStrokes.length(path), 20)
        let mid = try XCTUnwrap(AtlasStrokes.point(along: path, fraction: 0.75))
        XCTAssertEqual(mid.point, P(x: 10, y: 5))
        XCTAssertEqual(mid.segment, 1)
        XCTAssertEqual(AtlasStrokes.point(along: path, fraction: 2)?.point, P(x: 10, y: 10))
        XCTAssertNil(AtlasStrokes.point(along: [], fraction: 0.5))
    }

    // MARK: - Country packs

    func testDecodesACountryPackAndWorldNames() throws {
        let json = """
        {"version":1,"build":"b1","country":{"id":"BBB","iso2":"bb","name":"Beeland","unitLabel":"towns",
         "totalUnits":2,"totalRegions":1,"flagBox":[2,0,4,2]},
         "regions":[{"id":"BBB.R.1","name":"North","c":"BBB"}],"provinces":[],
         "units":[{"id":"BBB.U.1","name":"One","c":"BBB","r":"BBB.R.1"},{"id":"BBB.U.2","name":"Two","c":"BBB"}]}
        """
        var pack = try AtlasCountryPack.decode(Data(json.utf8))
        XCTAssertEqual(pack.country.unitLabel, "towns")
        XCTAssertEqual(pack.units.map(\.id), ["BBB.U.1", "BBB.U.2"])
        XCTAssertTrue(pack.units.allSatisfy { $0.photos.isEmpty && !$0.manual })
        XCTAssertEqual(pack.shapes, AtlasShapes())
        let ring = [AtlasPoint(lon: 2, lat: 0), AtlasPoint(lon: 3, lat: 0), AtlasPoint(lon: 3, lat: 1)]
        pack.shapes = AtlasShapes(units: [AtlasShape(id: "BBB.U.1", b: [2, 0, 3, 1], r: [Polyline.encode(ring)])])
        let again = try AtlasCountryPack.decode(JSONEncoder().encode(pack))
        XCTAssertEqual(again, pack)
        let o = again.shapes.outlines()
        XCTAssertEqual(o.unit(at: AtlasPoint(lon: 2.9, lat: 0.2)), "BBB.U.1")
        XCTAssertEqual(AtlasOutlines(units: o.units).adding(o).units.count, 1)

        let world = try AtlasShapes.decode(Data(#"{"world":[{"id":"JPN","b":[0,0,1,1],"r":[],"n":"Japan","i2":"jp"}]}"#.utf8))
        XCTAssertEqual(world.outlines().world.first?.name, "Japan")
        XCTAssertEqual(world.outlines().world.first?.iso2, "jp")
    }
}

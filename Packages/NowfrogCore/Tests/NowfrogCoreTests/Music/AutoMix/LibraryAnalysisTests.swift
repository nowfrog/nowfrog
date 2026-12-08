import XCTest
@testable import NowfrogCore

// SF src/core/library/library.test.ts, "v8: cache dell'analisi dei brani (AutoMix)" (the v7 → v8 migration case does
// not apply: nowfrog's schema creates track_analysis with the music tables).
final class LibraryAnalysisTests: XCTestCase {
    private var lib: MusicLibrary!

    private let a = TrackAnalysis(version: 1, loudnessLufs: -9.4, peak: 0.99, startSec: 0.35, endSec: 201.2, introEnergy: 0.12,
                                  outroEnergy: 0.05, outroShape: .fade)

    private var v2: TrackAnalysis {
        var x = a
        x.version = 2
        x.rhythm = RhythmAnalysis(intro: BeatGrid(bpm: 124, downbeatSec: 0.5, confidence: 0.95, fromSec: 0.35, toSec: 90.35),
                                  outro: BeatGrid(bpm: 124, downbeatSec: 112.1, confidence: 0.9, fromSec: 111.2, toSec: 201.2),
                                  introPhrases: [0.5, 16, 31.5], outroPhrases: [127.6, 143.1])
        return x
    }

    private var v3: TrackAnalysis {
        var x = v2
        x.version = 3
        var s = AutoMixStructure.emptyStructure(startSec: 0.35, endSec: 201.2)
        s.bpm = 124
        s.key = KeyEstimate(tonic: 9, mode: .minor, confidence: 0.6)
        x.structure = s
        return x
    }

    override func setUp() async throws {
        lib = try await MusicLibrary.open(path: ":memory:", now: { 8_000 })
    }

    private func json(_ x: TrackAnalysis) -> String { AutoMixAnalysis.encode(x) }

    private func put(_ id: String, _ version: Int, _ data: String) async throws {
        try await lib.db.execute("INSERT INTO track_analysis (track_id, version, data, analyzed_at) VALUES (?, ?, ?, 1)",
                                 [.text(id), .int(Int64(version)), .text(data)])
    }

    private func rows() async throws -> [String] {
        try await lib.db.query("SELECT track_id, version, analyzed_at FROM track_analysis").map {
            "\($0["track_id"]?.string ?? "")|\($0["version"]?.int ?? -1)|\($0["analyzed_at"]?.int ?? -1)"
        }
    }

    func testWithoutCacheNil() async throws {
        let got = try await lib.analysis("x")
        XCTAssertNil(got)
    }

    func testSavesReadsAndReplaces() async throws {
        try await lib.saveAnalysis("v1", a)
        var got = try await lib.analysis("v1")
        XCTAssertEqual(got, a)
        var b = a
        b.loudnessLufs = -14
        b.outroShape = .cut
        try await lib.saveAnalysis("v1", b)
        got = try await lib.analysis("v1")
        XCTAssertEqual(got, b)
        let r = try await rows()
        XCTAssertEqual(r, ["v1|1|8000"])
    }

    func testACorruptRowOrAMismatchedVersionCountsAsMissing() async throws {
        try await put("a", 1, "{non json")
        try await put("b", 1, #"{"x":1}"#)
        try await put("c", 1, json(a).replacingOccurrences(of: #""outroShape":"fade""#, with: #""outroShape":"boh""#))
        try await put("d", 2, json(a))   // v2 row with v1 data: different versions
        var e = a
        e.version = 2
        try await put("e", 1, json(e))
        try await put("f", 1, "null")
        var g = v2
        g.version = 3
        try await put("g", 3, json(g))   // v3 without structure
        var j = v3
        j.version = 4
        try await put("j", 4, json(j))   // future version
        var h = v2
        h.rhythm?.intro?.bpm = 500
        try await put("h", 2, json(h))
        try await put("i", 2, json(e))   // v2 without rhythm
        for id in ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"] {
            let got = try await lib.analysis(id)
            XCTAssertNil(got, id)
        }
        try await lib.saveAnalysis("d", a)
        let got = try await lib.analysis("d")
        XCTAssertEqual(got, a)
    }

    func testAV1RowStaysValidWithoutRhythmAndAV2ReplacesIt() async throws {
        try await put("old", 1, json(a))
        let v1 = try await lib.analysis("old")
        XCTAssertEqual(v1, a)
        XCTAssertFalse(hasRhythm(v1))
        try await lib.saveAnalysis("old", v2)
        let now = try await lib.analysis("old")
        XCTAssertEqual(now, v2)
        XCTAssertTrue(hasRhythm(now))
        let r = try await rows()
        XCTAssertEqual(r, ["old|2|8000"])
    }

    func testAV2InCacheStaysReadableWithV3() async throws {
        try await put("old", 2, json(v2))
        let a2 = try await lib.analysis("old")
        XCTAssertEqual(a2, v2)
        XCTAssertTrue(hasRhythm(a2))
        XCTAssertFalse(hasStructure(a2))
    }

    func testV3SavedAndReadReplacesV2() async throws {
        try await lib.saveAnalysis("t", v2)
        try await lib.saveAnalysis("t", v3)
        let a3 = try await lib.analysis("t")
        XCTAssertEqual(a3, v3)
        XCTAssertTrue(hasStructure(a3))
        let r = try await rows()
        XCTAssertEqual(r, ["t|3|8000"])
    }

    func testRowVersion3WithVersion2DataIsNil() async throws {
        try await put("mixed", 3, json(v2))
        let got = try await lib.analysis("mixed")
        XCTAssertNil(got)
    }
}

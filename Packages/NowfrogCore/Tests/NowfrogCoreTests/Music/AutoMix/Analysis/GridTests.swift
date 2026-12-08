import XCTest
@testable import NowfrogCore

// SF src/core/automix/grid.test.ts (11 cases). The two step-wise cases ("a passi = tutto insieme", "cede almeno una
// volta ogni GRID_BEATS_PER_STEP battute") have no yields to count in Swift (songGrid runs in one go): they keep their
// signals and every assertion that does not count yields.
final class GridTests: XCTestCase {
    private typealias S = TestSignals
    private let sr = 11025.0
    private typealias Bounds = (startSec: Double, endSec: Double)

    private func empty(_ sec: Double) -> [Float] { [Float](repeating: 0, count: Int(JSMath.round(sec * 11025))) }

    /// Energies, bounds and edge grids of the signal, as the analysis computes them (beats).
    private func prepare(_ signal: [Float], _ bounds: Bounds? = nil) throws
        -> (bands: AutoMixBeats.BandEnergies, bounds: Bounds, edges: RhythmAnalysis) {
        let b = bounds ?? (0, Double(signal.count) / sr)
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: sr, durationSec: Double(signal.count) / sr)
        try a.push(signal)
        let edges = try a.finish(startSec: b.startSec, endSec: b.endSec)
        return (try a.bands(), b, edges)
    }

    private func songGrid(_ p: (bands: AutoMixBeats.BandEnergies, bounds: Bounds, edges: RhythmAnalysis)) throws -> SongGrid? {
        try AutoMixGrid.songGrid(p.bands, startSec: p.bounds.startSec, endSec: p.bounds.endSec, edges: p.edges)
    }

    private func gridOf(_ signal: [Float], _ bounds: Bounds? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> SongGrid {
        try XCTUnwrap(try songGrid(try prepare(signal, bounds)), file: file, line: line)
    }

    /// Accented clicks: the downbeat (index multiple of 4) louder; returns the downbeat instants.
    @discardableResult
    private func accentedClicks(_ out: inout [Float], _ times: [Double]) -> [Double] {
        let strong = times.enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        S.addHits(&out, sr, strong, S.clickSound(sr), 0.75)
        S.addHits(&out, sr, times.enumerated().filter { $0.offset % 4 != 0 }.map(\.element), S.clickSound(sr), 0.25)
        return strong
    }

    private func distance(_ times: [Double], _ t: Double) -> Double { times.map { abs($0 - t) }.min() ?? .infinity }

    /// One window (10 ms): the first bar may start that much before startSec.
    private let windowSec = 0.01

    private func expectIncreasing(_ g: SongGrid, _ bounds: Bounds, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(g.barConfidence.count, g.bars.count, file: file, line: line)
        for i in g.bars.indices {
            XCTAssertGreaterThanOrEqual(g.bars[i], max(0, bounds.startSec - windowSec - 1e-9), file: file, line: line)
            XCTAssertLessThan(g.bars[i], bounds.endSec, file: file, line: line)
            if i > 0 { XCTAssertGreaterThan(g.bars[i], g.bars[i - 1], file: file, line: line) }
            XCTAssertGreaterThanOrEqual(g.barConfidence[i], 0, file: file, line: line)
            XCTAssertLessThanOrEqual(g.barConfidence[i], 1, file: file, line: line)
        }
        let mean = g.barConfidence.reduce(0, +) / Double(g.bars.count)
        XCTAssertEqual(g.confidence, mean, accuracy: 0.5e-12, file: file, line: line)
    }

    func testAccentedClicksAt120BpmFor180s() throws {
        let sec = 180.0
        var out = empty(sec)
        let strong = accentedClicks(&out, S.beatTimes(120, 0, sec, 0.1))
        let g = try gridOf(out)
        expectIncreasing(g, (0, sec))
        XCTAssertLessThan(abs(g.bpm - 120), 0.05)
        XCTAssertGreaterThanOrEqual(g.bars.count, 89)
        for i in g.bars.indices.dropFirst() { XCTAssertLessThanOrEqual(abs(g.bars[i] - g.bars[i - 1] - 2), 0.005) }
        for t in g.bars { XCTAssertLessThanOrEqual(distance(strong, t), 0.01) }
        for i in 1..<(g.bars.count - 1) { XCTAssertGreaterThanOrEqual(g.barConfidence[i], 0.9) }
    }

    func testSlowDrift120To123BpmIn180s() throws {
        let sec = 180.0
        var times: [Double] = []
        var t = 0.1
        while t < sec {
            times.append(t)
            t += 60 / (120 + (3 * t) / sec)
        }
        var out = empty(sec)
        let strong = accentedClicks(&out, times)
        let g = try gridOf(out)
        expectIncreasing(g, (0, sec))
        XCTAssertGreaterThanOrEqual(g.bars.count, strong.count - 1)
        for t in g.bars { XCTAssertLessThanOrEqual(distance(strong, t), 0.015) }
        for c in g.barConfidence { XCTAssertGreaterThanOrEqual(c, AutoMixBeats.reliableConfidence) }
    }

    func testDifferentTempoAtStartAndEnd() throws {
        var out = empty(120)
        accentedClicks(&out, S.beatTimes(120, 0, 60, 0.1) + S.beatTimes(124, 60, 120, 0.1))
        let g = try gridOf(out)
        expectIncreasing(g, (0, 120))
        var early = 0, late = 0
        for i in g.bars.indices.dropFirst() {
            let step = g.bars[i] - g.bars[i - 1]
            if g.bars[i] < 40 {
                XCTAssertLessThanOrEqual(abs(step - 2), 0.01)
                early += 1
            } else if g.bars[i - 1] > 80 {
                XCTAssertLessThanOrEqual(abs(step - (4 * 60) / 124.0), 0.01)
                late += 1
            }
        }
        XCTAssertGreaterThan(early, 15)
        XCTAssertGreaterThan(late, 15)
    }

    func testThirtySecondDrumBreakInTheMiddleOverAHeldChord() throws {
        let sec = 150.0
        var out = S.heldChord(Int(sec * sr), sr, 0.1, 0.3)
        let all = S.beatTimes(120, 0, sec, 0.1)
        let strongAll = all.enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        let playing = { (t: Double) in t < 60 || t >= 90 }
        S.addHits(&out, sr, strongAll.filter(playing), S.clickSound(sr), 0.75)
        S.addHits(&out, sr, all.enumerated().filter { $0.offset % 4 != 0 && playing($0.element) }.map(\.element),
                  S.clickSound(sr), 0.25)
        let g = try gridOf(out)
        expectIncreasing(g, (0, sec))
        var inPause = 0
        for i in g.bars.indices {
            let t = g.bars[i]
            if i > 0 { XCTAssertLessThanOrEqual(abs(t - g.bars[i - 1] - 2), 0.02) }
            if t >= 61.5 && t <= 86.5 {
                XCTAssertLessThan(g.barConfidence[i], 0.3)
                inPause += 1
            }
            if t >= 89.5 { XCTAssertLessThanOrEqual(distance(strongAll, t), 0.01) }
        }
        XCTAssertGreaterThanOrEqual(inPause, 12)
    }

    func testConsistentWithTheEdges() throws {
        let sec = 150.0
        var accent = empty(sec)
        let beats128 = S.beatTimes(128, 0, sec, 0.31)
        S.addHits(&accent, sr, beats128.enumerated().filter { $0.offset % 4 == 2 }.map(\.element), S.kickSound(sr), 0.9)
        S.addHits(&accent, sr, beats128.enumerated().filter { $0.offset % 4 != 2 }.map(\.element), S.kickSound(sr), 0.5)
        var flat = empty(sec)
        S.addHits(&flat, sr, S.beatTimes(120, 0, sec, 0.3), S.kickSound(sr), 0.8)
        let blockSec = Double(AutoMixBeats.phraseBars * 4 * 60) / 120
        let hats = S.beatTimes(240, 0, sec, 0.3).filter { Int((($0 - 0.3) / blockSec + 1e-9).rounded(.down)) % 2 == 0 }
        S.addHits(&flat, sr, hats, S.hatSound(sr), 0.3)
        for signal in [accent, flat] {
            let p = try prepare(signal)
            let g = try XCTUnwrap(try songGrid(p))
            for edge in [p.edges.intro, p.edges.outro] {
                let e = try XCTUnwrap(edge)
                XCTAssertGreaterThanOrEqual(e.confidence, AutoMixBeats.reliableConfidence)
                XCTAssertLessThanOrEqual(distance(g.bars, e.downbeatSec), 0.01)
            }
        }
    }

    func testBoundsBarsOnlyInsideStartEndFirstDownbeatFromStartIncluded() throws {
        var out = empty(60)
        let strong = accentedClicks(&out, S.beatTimes(120, 0, 60, 0.1))
        let bounds: Bounds = (2.5, 57.3)
        let g = try gridOf(out, bounds)
        expectIncreasing(g, bounds)
        XCTAssertLessThanOrEqual(abs(g.bars[0] - 4.1), 0.01)
        XCTAssertLessThanOrEqual(abs(g.bars[g.bars.count - 1] - 56.1), 0.01)
        for t in g.bars { XCTAssertLessThanOrEqual(distance(strong, t), 0.01) }
    }

    func testBoundsADownbeatRightOnTheEffectiveStartIsNotLost() throws {
        var out = empty(60)
        accentedClicks(&out, S.beatTimes(120, 0, 60, 0.1))
        for startSec in [0.1, 2.1] {
            let bounds: Bounds = (startSec, 57.3)
            let g = try gridOf(out, bounds)
            expectIncreasing(g, bounds)
            XCTAssertLessThanOrEqual(abs(g.bars[0] - startSec), 0.01)
        }
    }

    func testInvalidBoundsThrow() throws {
        let p = try prepare(empty(10))
        XCTAssertThrowsError(try AutoMixGrid.songGrid(p.bands, startSec: 5, endSec: 2, edges: p.edges))
        XCTAssertThrowsError(try AutoMixGrid.songGrid(p.bands, startSec: .nan, endSec: 2, edges: p.edges))
    }

    func testSilenceIsNilPinkNoiseIsNilOrNotReliable() throws {
        XCTAssertNil(try songGrid(try prepare(empty(60))))
        let g = try songGrid(try prepare(S.pinkNoise(Int(60 * sr), 0.3)))
        XCTAssertTrue(g == nil || g!.confidence < AutoMixBeats.reliableConfidence)
    }

    // SF "a passi = tutto insieme": no steps in Swift; two runs on the same energies give the same grid.
    func testRepeatedRunsGiveTheSameGrid() throws {
        var out = empty(180)
        accentedClicks(&out, S.beatTimes(120, 0, 180, 0.1))
        let p = try prepare(out)
        let grid = try songGrid(p)
        XCTAssertNotNil(grid)
        XCTAssertEqual(grid, try songGrid(p))
    }

    // SF "cede almeno una volta ogni GRID_BEATS_PER_STEP battute": the yield count has no counterpart; the tempo
    // assertions on the same signals (360 s at 70 and 140 BPM) stay.
    func testLongTracksAt70And140Bpm() throws {
        let sec = 360.0
        for bpm in [70.0, 140.0] {
            var out = empty(sec)
            S.addHits(&out, sr, S.beatTimes(bpm, 0, sec, 0.1), S.clickSound(sr), 0.5)
            let g = try XCTUnwrap(try songGrid(try prepare(out)))
            XCTAssertLessThan(abs(g.bpm - bpm), 0.5)
        }
    }
}

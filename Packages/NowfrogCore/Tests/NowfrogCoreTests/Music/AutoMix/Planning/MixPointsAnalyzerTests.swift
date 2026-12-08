#if AUTOMIX_ANALYZER
import XCTest
@testable import NowfrogCore

// SF src/core/automix/mixPoints.test.ts, describe "dall'analisi vera ai punti d'ingresso (songWithSections)" (2 cases).
// Needs the analyzer (AutoMixAnalysis.createAnalyzer) and the analysis agent's signal fixtures
// (TestSignals.songWithSections(_ sampleRate:, _ plan: = TestSignals.songSections, _ pickupBeats: = 0) -> [Float]).
final class MixPointsAnalyzerTests: XCTestCase {
    typealias MP = AutoMixMixPoints
    private static let sr: Double = 11025

    /// Full analysis (createAnalyzer, in chunks as in the app) of a signal; it must have the structure (v3).
    private static func analyzeSong(_ song: [Float]) throws -> (a: TrackAnalysis, len: Double) {
        let analyzer = try AutoMixAnalysis.createAnalyzer(sampleRate: sr, durationSec: Double(song.count) / sr)
        var i = 0
        while i < song.count {
            analyzer.push(Array(song[i..<min(song.count, i + 4096)]), nil)
            i += 4096
        }
        let a = try analyzer.finish()
        guard hasStructure(a) else { throw XCTSkip("analysis without structure") }
        return (a, Double(song.count) / sr)
    }

    // First downbeat at 0.1 s, right at the effective start.
    private static let onStart = Result { try analyzeSong(TestSignals.songWithSections(sr)) }
    // Three pickup beats (0.1, 0.6, 1.1 s) before the first downbeat at 1.6 s.
    private static let pickup = Result { try analyzeSong(TestSignals.songWithSections(sr, TestSignals.songSections, 3)) }

    func testDownbeatOnTheEffectiveStartStartOnTheFirstBarSkippingNothing() throws {
        let (a, len) = try Self.onStart.get()
        XCTAssertEqual(a.startSec, 0.1, accuracy: 0.05)
        XCTAssertLessThan(abs(a.structure!.bars[0] - a.startSec), 0.02)
        for upNext in [true, false] {
            let start = MP.entryPoints(a, len, upNext)[0]
            XCTAssertEqual(start.kind, .start)
            XCTAssertLessThan(start.skippedSec, 0.1)
            XCTAssertEqual(start.bar, 0)
        }
    }

    func testThreeBeatPickupUpNextFromTheEffectiveStartOthersAlsoFromTheFirstBar() throws {
        let (a, len) = try Self.pickup.get()
        XCTAssertEqual(a.startSec, 0.1, accuracy: 0.05)
        XCTAssertLessThan(abs(a.structure!.bars[0] - 1.6), 0.02)
        let up = MP.entryPoints(a, len, true)
        XCTAssertEqual(up[0].kind, .start)
        XCTAssertEqual(up[0].sec, a.startSec)
        XCTAssertNil(up[0].bar)
        XCTAssertEqual(up[0].skippedSec, 0)
        XCTAssertEqual(up.map(\.kind), [.start])
        let free = MP.entryPoints(a, len, false)
        XCTAssertEqual(free[0].kind, .start)
        XCTAssertEqual(free[0].sec, a.startSec)
        XCTAssertNil(free[0].bar)
        XCTAssertEqual(free[0].skippedSec, 0)
        XCTAssertEqual(free[1].bar, 0)
        XCTAssertEqual(free[1].sec, a.structure!.bars[0])
        XCTAssertTrue([.phrase, .section].contains(free[1].kind))
    }
}
#endif

import XCTest
@testable import NowfrogCore

// SF src/core/automix/mixPoints.test.ts (24 cases): 22 here, the 2 that need the real analyzer in
// MixPointsAnalyzerTests.swift (behind AUTOMIX_ANALYZER).
final class MixPointsTests: XCTestCase {
    typealias MP = AutoMixMixPoints
    typealias O = TestAnalyses.Options
    typealias Sec = TestAnalyses.SectionSpec

    func smart(_ o: O = O()) -> TrackAnalysis {
        let a = TestAnalyses.smartAnalysis(o)
        precondition(hasStructure(a), "fixture without structure")
        return a
    }

    /// Intro of 16 bars, verse of 32, chorus at bar 48 and other sections: 112 bars (224 s at 120 BPM).
    static let song: [Sec] = [
        Sec(bars: 16, label: .intro, energy: .low),
        Sec(bars: 32, label: .verse, energy: .mid),
        Sec(bars: 16, label: .chorus, energy: .high),
        Sec(bars: 16, label: .verse, energy: .mid),
        Sec(bars: 16, label: .chorus, energy: .high),
        Sec(bars: 16, label: .outro, energy: .low),
    ]
    private var song: [Sec] { Self.song }

    private func assertExit(_ p: MP.ExitPoint, kind: MP.ExitPoint.Kind, sec: Double? = nil, bar: Int?, confidence: Double? = nil,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(p.kind, kind, file: file, line: line)
        if let sec { XCTAssertEqual(p.sec, sec, file: file, line: line) }
        XCTAssertEqual(p.bar, bar, file: file, line: line)
        if let confidence { XCTAssertEqual(p.confidence, confidence, file: file, line: line) }
    }

    private func assertEntry(_ p: MP.EntryPoint, kind: MP.EntryPoint.Kind? = nil, sec: Double? = nil, bar: Int??,
                             confidence: Double? = nil, skippedSec: Double? = nil,
                             file: StaticString = #filePath, line: UInt = #line) {
        if let kind { XCTAssertEqual(p.kind, kind, file: file, line: line) }
        if let sec { XCTAssertEqual(p.sec, sec, file: file, line: line) }
        if let bar { XCTAssertEqual(p.bar, bar, file: file, line: line) }
        if let confidence { XCTAssertEqual(p.confidence, confidence, file: file, line: line) }
        if let skippedSec { XCTAssertEqual(p.skippedSec, skippedSec, file: file, line: line) }
    }

    // testAnalyses
    func testStructuresAlwaysValid() {
        let options: [O] = [
            O(),
            O(bpm: 128, startSec: 0.4, endSec: 238),
            O(sections: song),
            O(sections: [Sec(bars: 12, label: .intro, energy: .low), Sec(bars: 30, label: .chorus, energy: .high)]),
            O(sections: song, noGrid: true),
            O(confidence: 0.3),
            O(key: nil, outroShape: .fade),
        ]
        for o in options {
            XCTAssertTrue(AutoMixStructure.isStructure(TestAnalyses.testStructure(o)))
            XCTAssertTrue(AutoMixStructure.isStructure(TestAnalyses.smartAnalysis(o).structure!))
        }
    }

    func testDefaults200SecondsAt120BpmTwoSecondBarsPhrasesEvery8() {
        let s = TestAnalyses.testStructure()
        XCTAssertEqual(s.bpm, 120)
        XCTAssertEqual(s.bars.count, 100)
        XCTAssertEqual(s.bars[1] - s.bars[0], 2)
        XCTAssertEqual(Array(s.phrases.prefix(3)), [0, 8, 16])
        XCTAssertEqual(s.sections.count, 1)
        let a = TestAnalyses.smartAnalysis()
        XCTAssertEqual(a.version, 3)
        XCTAssertEqual(a.endSec, 200)
    }

    func testSectionStartsOffTheEightStepArePhrases() {
        let s = TestAnalyses.testStructure(O(sections: [Sec(bars: 12, label: .intro, energy: .low),
                                                        Sec(bars: 30, label: .chorus, energy: .high)]))
        XCTAssertEqual(s.phrases, [0, 8, 12, 16, 24, 32, 40])
        XCTAssertEqual(TestAnalyses.testStructure(O(confidence: 0.3)).phrases, [])
    }

    func testEdgeRhythmConsistentWithTheBars() throws {
        let a = smart(O(bpm: 128, startSec: 0.4, sections: song))
        let bars = a.structure!.bars
        let rhythm = a.rhythm!
        let intro = try XCTUnwrap(rhythm.intro)
        let outro = try XCTUnwrap(rhythm.outro)
        for grid in [intro, outro] {
            XCTAssertEqual(grid.bpm, 128)
            for n in 0..<8 {
                let t = AutoMixBeats.beatTimeAt(grid, Double(4 * n))
                let k = bars.firstIndex { abs($0 - t) < 1e-6 } ?? -1
                XCTAssertGreaterThanOrEqual(k, 0)
            }
        }
        XCTAssertEqual(intro.fromSec, a.startSec)
        XCTAssertEqual(outro.toSec, a.endSec)
        for t in rhythm.introPhrases + rhythm.outroPhrases {
            let k = bars.firstIndex { abs($0 - t) < 1e-6 } ?? -1
            XCTAssertEqual(k % 8, 0)
            XCTAssertTrue(a.structure!.phrases.contains(k))
        }
        XCTAssertTrue(rhythm.introPhrases.allSatisfy { $0 >= intro.fromSec && $0 <= intro.toSec })
        XCTAssertTrue(rhythm.outroPhrases.allSatisfy { $0 >= outro.fromSec && $0 <= outro.toSec })
        XCTAssertGreaterThan(rhythm.outroPhrases.count, 0)
    }

    func testWithoutGridNoEdgeRhythm() {
        let a = smart(O(noGrid: true))
        XCTAssertEqual(a.rhythm, RhythmAnalysis(intro: nil, outro: nil, introPhrases: [], outroPhrases: []))
        XCTAssertNil(a.structure!.bpm)
    }

    // exitPoints
    func testExitsInTheLast45Seconds() {
        let a = smart(O(bpm: 120, endSec: 200))
        let endEff = min(a.endSec, 200)
        let points = MP.exitPoints(a, 200, 0)
        XCTAssertGreaterThan(points.count, 0)
        for p in points {
            XCTAssertGreaterThanOrEqual(p.sec, endEff - MP.maxExitBeforeEndSec)
            XCTAssertLessThanOrEqual(p.sec, endEff - MP.minExitLeadSec)
            XCTAssertNotNil(p.bar)
            XCTAssertTrue([.phrase, .section].contains(p.kind))
            XCTAssertEqual(p.sec, a.structure!.bars[p.bar!])
            XCTAssertEqual(p.confidence, 0.95)
        }
        XCTAssertEqual(points.map(\.bar), [80, 88, 96])
    }

    func testNotBeforeSecPastThePhrasesOnlyTheEnd() {
        let a = smart()
        let endEff = min(a.endSec, 200)
        let points = MP.exitPoints(a, 200, endEff - 3)
        XCTAssertEqual(points.count, 1)
        assertExit(points[0], kind: .end, sec: endEff, bar: nil, confidence: 0)
    }

    func testNotBeforeSecMidWindowOnlyTheExitsFromThere() {
        let a = smart()
        let points = MP.exitPoints(a, 200, 190)
        XCTAssertEqual(points.map(\.bar), [96])
        XCTAssertEqual(points.map(\.kind), [.phrase])
        XCTAssertEqual(points[0].sec, 192)
    }

    func testEffectiveEndNotPastTheBuffer() {
        let a = smart(O(endSec: 200))
        let points = MP.exitPoints(a, 190, 0)
        XCTAssertLessThanOrEqual(points.map(\.sec).max()!, 190 - MP.minExitLeadSec)
        XCTAssertGreaterThanOrEqual(points.map(\.sec).min()!, 190 - MP.maxExitBeforeEndSec)
    }

    func testWithoutGridOnlyTheEnd() {
        let a = smart(O(sections: song, noGrid: true))
        let points = MP.exitPoints(a, a.endSec, 0)
        XCTAssertEqual(points.count, 1)
        assertExit(points[0], kind: .end, sec: a.endSec, bar: nil)
    }

    func testUnreliableGridOnlyTheEnd() {
        let a = smart(O(confidence: 0.3, sections: song))
        XCTAssertEqual(MP.exitPoints(a, a.endSec, 0).map(\.kind), [.end])
    }

    func testFadingOutroAlsoTheEnd() {
        let a = smart(O(outroShape: .fade))
        let points = MP.exitPoints(a, 200, 0)
        XCTAssertEqual(points.map(\.kind), [.phrase, .phrase, .phrase, .end])
        let end = points[points.count - 1]
        XCTAssertEqual(end.sec, 200)
        XCTAssertNil(end.bar)
    }

    func testPhraseThatIsAlsoASectionStartIsSectionInOrderWithoutDuplicates() {
        let a = smart(O(sections: song))
        let points = MP.exitPoints(a, a.endSec, 0)
        XCTAssertEqual(points.map(\.bar), [96, 104])
        XCTAssertEqual(points.map(\.kind), [.section, .phrase])
        XCTAssertEqual(points[0].section.label, .outro)
        XCTAssertEqual(points[0].energy, 0.2, accuracy: 0.005)
        XCTAssertEqual(points[0].vocal, 0.1, accuracy: 0.005)
    }

    // entryPoints
    func testFreeEntries() {
        let a = smart(O(sections: song))
        let len = a.endSec
        let points = MP.entryPoints(a, len, false)
        assertEntry(points[0], kind: .start, sec: a.startSec, bar: .some(0), skippedSec: 0)
        XCTAssertTrue(points.contains { ($0.kind == .start || $0.kind == .phrase) && ($0.bar == 0 || $0.bar == 8) })
        let chorus = points.first { $0.bar == 48 }
        XCTAssertNotNil(chorus)
        if let chorus { assertEntry(chorus, kind: .section, sec: 96, bar: .none, skippedSec: 96) }
        XCTAssertEqual(chorus?.section.label, .chorus)
        XCTAssertEqual(chorus!.energy, 0.85, accuracy: 0.005)
        for p in points { XCTAssertLessThan(p.sec, AutoMixPlan.maxInOffsetFraction * len) }
        let secs = points.map(\.sec)
        XCTAssertEqual(secs, Array(Set(secs)).sorted())
        XCTAssertEqual(points.map(\.bar), [0, 16, 48])
    }

    func testOffGridStartStartAtTheEffectiveStartFirstPhraseAfter() {
        let s = TestAnalyses.testStructure(O(startSec: 0.5, sections: song))
        var structure = s
        structure.barConfidence = s.barConfidence.enumerated().map { k, c in k < 4 ? 0.2 : c }
        structure.phrases = s.phrases.filter { $0 >= 4 }
        XCTAssertTrue(AutoMixStructure.isStructure(structure))
        var a = smart(O(startSec: 0.5, sections: song))
        a.structure = structure
        let points = MP.entryPoints(a, a.endSec, false)
        assertEntry(points[0], kind: .start, sec: 0.5, bar: .some(nil), confidence: 0, skippedSec: 0)
        assertEntry(points[1], kind: .phrase, sec: 16.5, bar: .some(8))
    }

    func testStartOnTheBarWithinAQuarterBarOfTheEffectiveStartEvenBefore() {
        let base = smart(O(startSec: 1, sections: song))
        var early = base
        early.startSec = 1.1
        for upNext in [false, true] {
            let points = MP.entryPoints(early, early.endSec, upNext)
            assertEntry(points[0], kind: .start, sec: 1, bar: .some(0), skippedSec: 0)
            XCTAssertLessThan(points[0].sec, early.startSec)
            XCTAssertEqual(points.filter { $0.bar == 0 }.count, 1)
            XCTAssertFalse(points.contains { $0.bar == 8 })
        }
        var late = base
        late.startSec = 1.9
        let free = MP.entryPoints(late, late.endSec, false)
        assertEntry(free[0], kind: .start, sec: 1.9, bar: .some(nil), confidence: 0, skippedSec: 0)
        assertEntry(free[1], kind: .phrase, sec: 3, bar: .some(1))
        XCTAssertEqual(free[1].skippedSec, 1.1, accuracy: 0.005)
        let upNext = MP.entryPoints(late, late.endSec, true)
        XCTAssertEqual(upNext.count, 1)
        assertEntry(upNext[0], kind: .start, sec: 1.9, bar: .some(nil))
    }

    func testOffGridStartLevelsFromTheBarContainingTheEffectiveStart() {
        let base = smart(O(startSec: 1, sections: song))
        var structure = base.structure!
        structure.barEnergy = structure.barEnergy.indices.map { $0 == 0 ? 1 : 0 }
        structure.barVocal = structure.barVocal.indices.map { $0 == 0 ? 1 : 0 }
        var late = base
        late.startSec = 1.9
        late.structure = structure
        let start = MP.entryPoints(late, late.endSec, false)[0]
        assertEntry(start, kind: .start, sec: 1.9, bar: .some(nil))
        XCTAssertEqual(start.energy, 0.25, accuracy: 0.005)
        XCTAssertEqual(start.vocal, 0.25, accuracy: 0.005)
        XCTAssertEqual(start.section.label, .intro)
    }

    func testStartNeverBeforeZeroSeconds() {
        let a = smart(O(startSec: 1, sections: song))
        var shifted = a
        shifted.startSec = 0.05
        shifted.structure!.bars = a.structure!.bars.map { $0 - 1.05 }
        let points = MP.entryPoints(shifted, shifted.endSec, false)
        assertEntry(points[0], kind: .start, sec: 0.05, bar: .some(nil), skippedSec: 0)
        assertEntry(points[1], kind: .phrase, bar: .some(1))
        XCTAssertFalse(points.contains { $0.bar == 0 })
    }

    func testUpNextOnlyStartAndEmptyIntro() {
        let a = smart(O(sections: song))
        for p in MP.entryPoints(a, a.endSec, true) {
            XCTAssertTrue([.start, .introSkip].contains(p.kind))
            XCTAssertLessThanOrEqual(p.sec, a.startSec + MP.upNextMaxIntroSkipSec)
        }
        let sung = [Sec(bars: 16, label: .intro, energy: .low, vocal: 0.8)] + song.dropFirst()
        let b = smart(O(sections: sung))
        XCTAssertEqual(MP.entryPoints(b, b.endSec, true).map(\.kind), [.start])
    }

    func testUpNextAFewSecondsOfEmptyIntroSkippedToTheFirstPhrase() {
        /// The same analysis with the phrases moved by 3 bars (6 s): the first phrase after the start falls at 6 s.
        func shifted(_ sections: [Sec]) -> TrackAnalysis {
            var a = smart(O(sections: sections))
            let s = a.structure!
            a.structure!.phrases = s.bars.indices.filter { $0 % 8 == 3 }
            return a
        }
        let empty = shifted([Sec(bars: 16, label: .intro, energy: .low)] + song.dropFirst())
        XCTAssertLessThanOrEqual(empty.structure!.barVocal[0], MP.emptyIntroMaxVocal)
        XCTAssertLessThanOrEqual(empty.structure!.barEnergy[0], MP.emptyIntroMaxEnergy)
        let points = MP.entryPoints(empty, empty.endSec, true)
        XCTAssertEqual(points.map(\.kind), [.start, .introSkip])
        assertEntry(points[1], sec: 6, bar: .some(3), skippedSec: 6)

        let sung = shifted([Sec(bars: 16, label: .intro, energy: .low, vocal: 0.8)] + song.dropFirst())
        XCTAssertEqual(MP.entryPoints(sung, sung.endSec, true).map(\.kind), [.start])
        let loud = shifted([Sec(bars: 16, label: .intro, energy: .mid)] + song.dropFirst())
        XCTAssertEqual(MP.entryPoints(loud, loud.endSec, true).map(\.kind), [.start])
    }

    func testUpNextMusicBeforeTheFirstBarNoIntroSkipEvenIfEmpty() {
        let sung = [Sec(bars: 16, label: .intro, energy: .high, vocal: 1)] + song.dropFirst()
        let empty = [Sec(bars: 16, label: .intro, energy: .low)] + song.dropFirst()
        for sections in [sung, empty] {
            var a = smart(O(startSec: 1, sections: sections))
            a.startSec = 0.1
            let up = MP.entryPoints(a, a.endSec, true)
            XCTAssertEqual(up.count, 1)
            assertEntry(up[0], kind: .start, sec: 0.1, bar: .some(nil))
            assertEntry(MP.entryPoints(a, a.endSec, false)[1], sec: 1, bar: .some(0))
        }
    }

    func testUpNextFirstPhrasePastTheMaxIntroSkipIsNotSkipped() {
        let a = smart(O(bpm: 60, endSec: 500, sections: song))
        var late = a
        late.structure!.phrases = a.structure!.phrases.filter { $0 > 0 }
        XCTAssertEqual(MP.entryPoints(late, late.endSec, true).map(\.kind), [.start])
    }
}

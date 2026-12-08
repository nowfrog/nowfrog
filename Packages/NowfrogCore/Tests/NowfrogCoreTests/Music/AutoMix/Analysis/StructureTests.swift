import XCTest
@testable import NowfrogCore

/// Structure input as the analysis prepares it: energies, grid, chromagram and key (SF structure.test.ts `prepare`).
enum StructureTestSupport {
    static let sr = 11025.0

    static func prepare(_ signal: [Float], withGrid: Bool = true) throws -> AutoMixStructure.StructureInput {
        final class Box { var chroma: AutoMixChroma.ChromaAnalyzer? }
        let box = Box()
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: sr, durationSec: Double(signal.count) / sr) { chunk, rate in
            if box.chroma == nil { box.chroma = try? AutoMixChroma.createChromaAnalyzer(reducedRate: rate) }
            try? box.chroma?.push(chunk)
        }
        try signal.withUnsafeBufferPointer { s in
            var i = 0
            while i < s.count {
                try a.push(UnsafeBufferPointer(rebasing: s[i..<min(s.count, i + 4096)]), nil)
                i += 4096
            }
        }
        let endSec = Double(signal.count) / sr
        let edges = try a.finish(startSec: 0, endSec: endSec)
        let bands = try a.bands()
        guard let frames = box.chroma?.finish() else { throw AutoMixAnalysisError("no chromagram") }
        let grid = withGrid ? try AutoMixGrid.songGrid(bands, startSec: 0, endSec: endSec, edges: edges) : nil
        if withGrid && grid == nil { throw AutoMixAnalysisError("no grid") }
        return AutoMixStructure.StructureInput(bands: bands, grid: grid, chroma: frames,
                                               key: AutoMixKey.estimateKey(frames, 0, endSec), startSec: 0, endSec: endSec)
    }

    /// At most `digits` decimals (up to floating-point error).
    static func hasDecimals(_ x: Double, _ digits: Int) -> Bool {
        let scale = pow(10, Double(digits))
        return abs(x * scale - JSMath.round(x * scale)) < 1e-6
    }

    static func expectCompactAndValid(_ s: TrackStructure, file: StaticString = #filePath, line: UInt = #line) {
        let n = s.bars.count
        XCTAssertGreaterThan(n, 0, file: file, line: line)
        for arr in [s.barConfidence, s.barEnergy, s.barVocal] {
            XCTAssertEqual(arr.count, n, file: file, line: line)
            for v in arr {
                XCTAssertGreaterThanOrEqual(v, 0, file: file, line: line)
                XCTAssertLessThanOrEqual(v, 1, file: file, line: line)
                XCTAssertTrue(hasDecimals(v, 2), "\(v)", file: file, line: line)
            }
        }
        for t in s.bars { XCTAssertTrue(hasDecimals(t, 3), "\(t)", file: file, line: line) }
        for sec in s.sections { XCTAssertTrue(hasDecimals(sec.density, 2), file: file, line: line) }
        XCTAssertTrue(hasDecimals(s.gridConfidence, 2), file: file, line: line)
        if let bpm = s.bpm { XCTAssertTrue(hasDecimals(bpm, 2), file: file, line: line) }
        if let key = s.key { XCTAssertTrue(hasDecimals(key.confidence, 2), file: file, line: line) }
        XCTAssertTrue(AutoMixStructure.isStructure(s), file: file, line: line)
        let json = try? JSONEncoder().encode(s)
        XCTAssertNotNil(json.flatMap { AutoMixStructure.parseStructure(json: $0) }, file: file, line: line)
    }
}

// SF src/core/automix/structure.test.ts (10 cases). Song with sections: intro, verse, chorus, outro at 120 BPM.
final class StructureTests: XCTestCase {
    private typealias T = StructureTestSupport

    /// SF `beforeAll`: the song's input and structure, computed once for the class.
    private static let shared: (input: AutoMixStructure.StructureInput, s: TrackStructure) = {
        let input = try! T.prepare(TestSignals.songWithSections(T.sr))
        return (input, try! AutoMixStructure.buildStructure(input))
    }()

    private var s: TrackStructure { Self.shared.s }

    private func mean(_ v: ArraySlice<Double>) -> Double { v.reduce(0, +) / Double(v.count) }

    func testSectionsBoundaries0_16_48_80LabelledIntroVerseChorusOutro() {
        XCTAssertEqual(s.bars.count, 96)
        XCTAssertEqual(s.sections.map(\.startBar), [0, 16, 48, 80])
        XCTAssertEqual(s.sections.map(\.label), [.intro, .verse, .chorus, .outro])
        XCTAssertEqual(s.sections[0].energy, .low)
        XCTAssertEqual(s.sections[2].energy, .high)
    }

    func testPhrasesEvery8BarsFrom0To88OnlyOnReliableBars() {
        for k in stride(from: 0, through: 88, by: 8) { XCTAssertTrue(s.phrases.contains(k), "\(k)") }
        for p in s.phrases { XCTAssertGreaterThanOrEqual(s.barConfidence[p], AutoMixStructure.phraseMinConfidence) }
        for i in s.phrases.indices.dropFirst() { XCTAssertGreaterThan(s.phrases[i], s.phrases[i - 1]) }
    }

    func testVocalHighInBars16To79LowInTheIntro() {
        XCTAssertGreaterThanOrEqual(mean(s.barVocal[16..<80]), 0.6)
        XCTAssertLessThanOrEqual(mean(s.barVocal[0..<16]), 0.3)
    }

    func testLengthsAndRounding() {
        T.expectCompactAndValid(s)
        XCTAssertNotNil(s.bpm)
        XCTAssertGreaterThan(s.gridConfidence, 0.9)
    }

    func testHelpersBarAtLocalBpmMeanOfSectionOf() {
        typealias St = AutoMixStructure
        XCTAssertEqual(St.barAt(s, 0), -1)
        XCTAssertEqual(St.barAt(s, s.bars[0]), 0)
        XCTAssertEqual(St.barAt(s, s.bars[10]), 10)
        XCTAssertEqual(St.barAt(s, s.bars[10] - 0.01), 9)
        XCTAssertEqual(St.barAt(s, s.bars[95] + 1.5), 95)
        XCTAssertEqual(St.barAt(s, 1e6), 95)
        XCTAssertLessThanOrEqual(abs((St.localBpm(s, 16, 32) ?? 0) - 120), 0.1)
        XCTAssertLessThanOrEqual(abs((St.localBpm(s, 94, 8) ?? 0) - 120), 0.5) // past the end: the bars there are
        XCTAssertEqual(St.sectionOf(s, 50).label, .chorus)
        XCTAssertEqual(St.sectionOf(s, 0).label, .intro)
        XCTAssertEqual(St.sectionOf(s, 95).label, .outro)
        XCTAssertEqual(St.sectionOf(s, -3).label, .intro)
        XCTAssertEqual(St.meanOf([0.2, 0.4, 0.6], 1, 5), 0.5, accuracy: 0.5e-12)
        XCTAssertEqual(St.meanOf([0.2, 0.4, 0.6], -1, 2), 0.2, accuracy: 0.5e-12)
        XCTAssertEqual(St.meanOf([0.2, 0.4, 0.6], 3, 2), 0)
    }

    // SF "a passi = tutto insieme, con molte cessioni": no steps in Swift (no yields to count); a second build on the
    // same input gives the same structure.
    func testRebuildingGivesTheSameStructure() throws {
        XCTAssertEqual(try AutoMixStructure.buildStructure(Self.shared.input), s)
    }

    func testIsStructureRejectsBrokenStructures() throws {
        let broken: [(String, (inout TrackStructure) -> Void)] = [
            ("barVocal.pop", { _ = $0.barVocal.popLast() }),
            ("bars[3] = bars[2]", { $0.bars[3] = $0.bars[2] }),
            ("barEnergy[0] = 1.2", { $0.barEnergy[0] = 1.2 }),
            ("barConfidence[5] = -0.1", { $0.barConfidence[5] = -0.1 }),
            ("phrases.push(n)", { $0.phrases.append($0.bars.count) }),
            ("phrases[1] = phrases[0]", { $0.phrases[1] = $0.phrases[0] }),
            ("sections[0].startBar = 1", { $0.sections[0].startBar = 1 }),
            ("sections = []", { $0.sections = [] }),
            ("key.tonic = 12", { $0.key = KeyEstimate(tonic: 12, mode: .major, confidence: 0.5) }),
            ("bpm = -1", { $0.bpm = -1 }),
            ("gridConfidence = 2", { $0.gridConfidence = 2 }),
        ]
        for (name, breakIt) in broken {
            var x = s
            breakIt(&x)
            XCTAssertFalse(AutoMixStructure.isStructure(x), name)
            XCTAssertNil(AutoMixStructure.parseStructure(json: try JSONEncoder().encode(x)), name)
        }
        // what only JSON can carry: unknown labels and energies, non-objects
        let good = try JSONEncoder().encode(s)
        XCTAssertNotNil(AutoMixStructure.parseStructure(json: good))
        for (field, value) in [("label", "bridge"), ("energy", "loud")] {
            var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: good) as? [String: Any])
            var sections = try XCTUnwrap(obj["sections"] as? [[String: Any]])
            sections[1][field] = value
            obj["sections"] = sections
            XCTAssertNil(AutoMixStructure.parseStructure(json: try JSONSerialization.data(withJSONObject: obj)), field)
        }
        for text in ["null", "42", "{}"] { XCTAssertNil(AutoMixStructure.parseStructure(json: Data(text.utf8)), text) }
    }

    // etichette
    func testBreakALowSectionBetweenTwoChoruses() throws {
        let chorus = TestSignals.SongSection(bars: 32, kick: 1, hat: 1, chord: 1.5, vocal: 2)
        let s = try AutoMixStructure.buildStructure(try T.prepare(TestSignals.songWithSections(T.sr, [
            TestSignals.SongSection(bars: 16, kick: 0, hat: 1, chord: 0, vocal: 0),
            chorus,
            TestSignals.SongSection(bars: 16, kick: 0, hat: 1, chord: 0.3, vocal: 0),
            chorus,
            TestSignals.SongSection(bars: 16, kick: 0.6, hat: 0, chord: 0.3, vocal: 0),
        ])))
        XCTAssertEqual(s.sections.map(\.startBar), [0, 16, 48, 64, 96])
        XCTAssertEqual(s.sections.map(\.label), [.intro, .chorus, .break, .chorus, .outro])
    }

    // struttura senza griglia
    func testHeldChordWithoutGridPseudoBarsNoPhrasesNoBpm() throws {
        let s = try AutoMixStructure.buildStructure(try T.prepare(TestSignals.heldChord(Int(60 * T.sr), T.sr, 0.4, 0.3),
                                                                  withGrid: false))
        XCTAssertNil(s.bpm)
        XCTAssertEqual(s.gridConfidence, 0)
        XCTAssertEqual(s.phrases, [])
        XCTAssertEqual(s.bars.count, 30)
        for (i, t) in s.bars.enumerated() {
            XCTAssertEqual(t, Double(i) * AutoMixStructure.pseudoBarSec, accuracy: 0.5e-9)
        }
        for c in s.barConfidence { XCTAssertEqual(c, 0) }
        XCTAssertEqual(s.sections[0].startBar, 0)
        XCTAssertNil(AutoMixStructure.localBpm(s, 0, 8))
        T.expectCompactAndValid(s)
    }

    func testEmptyStructurePseudoBarsOneVerseSectionValid() {
        let s = AutoMixStructure.emptyStructure(startSec: 1, endSec: 10)
        XCTAssertEqual(s.bars, [1, 3, 5, 7, 9])
        XCTAssertEqual(s.sections, [StructureSection(startBar: 0, label: .verse, energy: .mid, density: 0.5)])
        XCTAssertEqual(s.phrases, [])
        XCTAssertNil(s.bpm)
        XCTAssertNil(s.key)
        T.expectCompactAndValid(s)
        XCTAssertEqual(AutoMixStructure.emptyStructure(startSec: 5, endSec: 5).bars, [5]) // empty track: one bar
    }
}

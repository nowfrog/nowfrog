import XCTest
@testable import NowfrogCore

// SF src/core/automix/key.test.ts (9 cases).
final class KeyTests: XCTestCase {
    private typealias S = TestSignals
    private let sr = 11025.0

    private func analyze(_ signal: [Float]) throws -> AutoMixChroma.ChromaFrames {
        let a = try AutoMixChroma.createChromaAnalyzer(reducedRate: sr)
        var i = 0
        while i < signal.count {
            try a.push(Array(signal[i..<min(signal.count, i + 2048)]))
            i += 2048
        }
        return a.finish()
    }

    private func key(_ tonic: Int, _ mode: KeyMode, _ confidence: Double = 0.8) -> KeyEstimate {
        KeyEstimate(tonic: tonic, mode: mode, confidence: confidence)
    }

    private func cell(_ k: KeyEstimate) -> String {
        let c = AutoMixKey.camelotOf(tonic: k.tonic, mode: k.mode)
        return "\(c.number)\(c.letter)"
    }

    // estimateKey
    func testIIVVIInCMajorIsCMajorWithConfidenceAtLeast0_3() throws {
        let c = try analyze(S.chordSequence([[60, 64, 67], [65, 69, 72], [67, 71, 74], [60, 64, 67]], 2, sr))
        let k = try XCTUnwrap(AutoMixKey.estimateKey(c, 0, 8))
        XCTAssertEqual(k.tonic, 0)
        XCTAssertEqual(k.mode, .major)
        XCTAssertGreaterThanOrEqual(k.confidence, 0.3)
        XCTAssertLessThanOrEqual(k.confidence, 1)
    }

    func testIIvVIInAMinorIsAMinor() throws {
        let c = try analyze(S.chordSequence([[57, 60, 64], [62, 65, 69], [64, 67, 71], [57, 60, 64]], 2, sr))
        let k = AutoMixKey.estimateKey(c, 0, 8)
        XCTAssertEqual(k?.tonic, 9)
        XCTAssertEqual(k?.mode, .minor)
    }

    func testPinkNoiseIsNilOrBelowKeyMinConfidence() throws {
        let c = try analyze(S.pinkNoise(Int(30 * sr), 0.5))
        if let k = AutoMixKey.estimateKey(c, 0, 30) { XCTAssertLessThan(k.confidence, AutoMixKey.keyMinConfidence) }
    }

    func testEmptyChromagramIsNil() throws {
        XCTAssertNil(AutoMixKey.estimateKey(try analyze([Float](repeating: 0, count: Int(4 * sr))), 0, 4))
        let c = try analyze(S.chordSequence([[60, 64, 67]], 4, sr))
        XCTAssertNil(AutoMixKey.estimateKey(c, 10, 20))
    }

    // camelotOf
    func testCamelotCellsOfKnownKeys() {
        XCTAssertEqual(cell(key(0, .major)), "8B")
        XCTAssertEqual(cell(key(9, .minor)), "8A")
        XCTAssertEqual(cell(key(7, .major)), "9B")
        XCTAssertEqual(cell(key(4, .minor)), "9A")
        XCTAssertEqual(cell(key(6, .major)), "2B")
        XCTAssertEqual(cell(key(5, .major)), "7B")
    }

    func testThe24KeysFillThe24Cells() {
        var cells = Set<String>()
        for t in 0..<12 {
            for mode in [KeyMode.major, .minor] {
                let c = AutoMixKey.camelotOf(tonic: t, mode: mode)
                XCTAssertGreaterThanOrEqual(c.number, 1)
                XCTAssertLessThanOrEqual(c.number, 12)
                cells.insert("\(c.number)\(c.letter)")
            }
        }
        XCTAssertEqual(cells.count, 24)
    }

    // keyCompatibility
    private var c8B: KeyEstimate { key(0, .major) }
    private var c9B: KeyEstimate { key(7, .major) }
    private var c12B: KeyEstimate { key(4, .major) }
    private var c1B: KeyEstimate { key(11, .major) }
    private var c8A: KeyEstimate { key(9, .minor) }
    private var c3A: KeyEstimate { key(10, .minor) }

    func testTestKeysSitWhereExpectedOnTheWheel() {
        XCTAssertEqual(cell(c12B), "12B")
        XCTAssertEqual(cell(c1B), "1B")
        XCTAssertEqual(cell(c3A), "3A")
    }

    func testSameAdjacentRelativeClash() {
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8B, key(0, .major, 0.5)), .same)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8B, c9B), .adjacent)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c9B, c8B), .adjacent)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c12B, c1B), .adjacent)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c1B, c12B), .adjacent)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8B, c8A), .relative)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8A, c8B), .relative)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8B, c3A), .clash)
    }

    func testNilOrConfidence0_1IsUnknown() {
        XCTAssertEqual(AutoMixKey.keyCompatibility(nil, c8B), .unknown)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8B, nil), .unknown)
        XCTAssertEqual(AutoMixKey.keyCompatibility(nil, nil), .unknown)
        XCTAssertEqual(AutoMixKey.keyCompatibility(key(0, .major, 0.1), c8B), .unknown)
        XCTAssertEqual(AutoMixKey.keyCompatibility(c8B, key(0, .major, 0.1)), .unknown)
    }
}

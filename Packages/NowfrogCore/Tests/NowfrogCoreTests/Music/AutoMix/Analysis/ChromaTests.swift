import XCTest
@testable import NowfrogCore

// SF src/core/automix/chroma.test.ts (11 cases).
final class ChromaTests: XCTestCase {
    private typealias S = TestSignals
    private typealias C = AutoMixChroma
    private let sr = 11025.0

    /// Analyzes `signal` in chunks of `chunk` samples, in a reused buffer as the beat analyzer does (onReduced).
    private func analyze(_ signal: [Float], _ chunk: Int = 2048, _ rate: Double = 11025) throws -> C.ChromaFrames {
        let a = try C.createChromaAnalyzer(reducedRate: rate)
        var buf = [Float](repeating: 0, count: chunk)
        var i = 0
        while i < signal.count {
            let n = min(chunk, signal.count - i)
            for j in 0..<n { buf[j] = signal[i + j] }
            try buf.withUnsafeBufferPointer { try a.push(UnsafeBufferPointer(rebasing: $0[0..<n])) }
            for j in buf.indices { buf[j] = 99 } // the receiver must not keep the chunk
            i += chunk
        }
        return a.finish()
    }

    private func sine(_ hz: Double, _ sec: Double, _ amp: Double = 0.3, _ rate: Double = 11025) -> [Float] {
        (0..<Int(JSMath.round(sec * rate))).map { Float(amp * sin((2 * Double.pi * hz * Double($0)) / rate)) }
    }

    /// Classes by decreasing share (stable, as JS sort).
    private func ranked(_ v: [Double]) -> [Int] {
        v.indices.sorted { v[$0] > v[$1] || (v[$0] == v[$1] && $0 < $1) }
    }

    private func sum(_ v: [Double]) -> Double { v.reduce(0, +) }

    func testHeldA440IsClass9WithAtLeast60Percent() throws {
        let c = try analyze(sine(440, 10))
        let v = C.chromaOver(c, 0, 10)
        XCTAssertEqual(ranked(v)[0], 9)
        XCTAssertGreaterThanOrEqual(v[9], 0.6)
        XCTAssertEqual(sum(v), 1, accuracy: 0.5e-6)
    }

    func testEveryNoteFromE2ToD6FallsInItsClass() throws {
        for midi in 40...86 {
            let v = C.chromaOver(try analyze(sine(S.midiHz(Double(midi)), 3)), 0, 3)
            XCTAssertEqual(ranked(v)[0], midi % 12, "note \(midi)")
            XCTAssertGreaterThan(v[midi % 12], 0.5, "note \(midi)")
        }
    }

    func testCMajorChordWithHarmonicsTopThreeClassesAreCEG() throws {
        let c = try analyze(S.chordSequence([[60, 64, 67]], 8, sr))
        let top = ranked(C.chromaOver(c, 0, 8)).prefix(3)
        XCTAssertEqual(Set(top), [0, 4, 7])
    }

    func testPinkNoiseFavoursNoClass() throws {
        for seed: UInt32 in [3, 11] {
            let v = C.chromaOver(try analyze(S.pinkNoise(Int(30 * sr), 0.5, seed: seed)), 0, 30)
            let mx = v.max()!, mn = v.min()!
            XCTAssertLessThanOrEqual(mx / mn, 1.15, "seed \(seed): \(v)")
        }
    }

    func testChunkedEqualsWholeWith2048And777SampleChunks() throws {
        var signal = S.chordSequence([[60, 64, 67], [65, 69, 72], [67, 71, 74]], 2, sr)
        let noise = S.pinkNoise(signal.count, 0.05)
        for i in signal.indices { signal[i] = Float(Double(signal[i]) + Double(noise[i])) }
        let a = try analyze(signal, 2048)
        let b = try analyze(signal, 777)
        XCTAssertEqual(b.frames, a.frames)
        XCTAssertEqual(b.data, a.data)
        XCTAssertEqual(b.energy, a.energy)
    }

    func testOneFramePerHopTwelveValuesEachSummingTo1() throws {
        let c = try analyze(sine(440, 10))
        XCTAssertEqual(c.hopSec, C.chromaHopSec)
        XCTAssertEqual(c.frames, Int(JSMath.round(10 / C.chromaHopSec)))
        XCTAssertEqual(c.data.count, 12 * c.frames)
        XCTAssertEqual(c.energy.count, c.frames)
        for k in 0..<c.frames {
            var s = 0.0
            for p in 0..<12 { s += Double(c.data[k * 12 + p]) }
            XCTAssertEqual(s, 1, accuracy: 0.5e-4)
            XCTAssertGreaterThan(c.energy[k], 0)
        }
    }

    func testFramesSitAtTheirTimeA440ThenC523() throws {
        let c = try analyze(sine(440, 5) + sine(523.25, 5))
        XCTAssertEqual(ranked(C.chromaOver(c, 0, 4.5))[0], 9)
        XCTAssertEqual(ranked(C.chromaOver(c, 5.5, 10))[0], 0)
        let mid = C.chromaOver(c, 4, 6)
        XCTAssertGreaterThan(mid[9], 0.3)
        XCTAssertGreaterThan(mid[0], 0.3)
    }

    func testSilenceEmptyIntervalOrOutsideTheTrackGiveZeros() throws {
        let quiet = try analyze([Float](repeating: 0, count: Int(5 * sr)))
        XCTAssertEqual(quiet.frames, 10)
        XCTAssertTrue(quiet.energy.allSatisfy { $0 == 0 })
        XCTAssertEqual(sum(C.chromaOver(quiet, 0, 5)), 0)
        let c = try analyze(sine(440, 5))
        XCTAssertEqual(sum(C.chromaOver(c, 3, 3)), 0)
        XCTAssertEqual(sum(C.chromaOver(c, 20, 30)), 0)
        XCTAssertEqual(sum(C.chromaOver(c, 4, 2)), 0)
    }

    func testNoSamplesNoFrames() throws {
        let c = try C.createChromaAnalyzer(reducedRate: sr).finish()
        XCTAssertEqual(c.frames, 0)
        XCTAssertEqual(sum(C.chromaOver(c, 0, 10)), 0)
    }

    func testReducedRateOtherThan11025SameNote() throws {
        let rate = 12000.0
        let c = try analyze(sine(440, 8, 0.3, rate), 2048, rate)
        XCTAssertEqual(ranked(C.chromaOver(c, 0, 8))[0], 9)
    }

    func testPushAfterFinishThrows() throws {
        let a = try C.createChromaAnalyzer(reducedRate: sr)
        _ = a.finish()
        XCTAssertThrowsError(try a.push([Float](repeating: 0, count: 10)))
    }
}

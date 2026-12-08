import XCTest
@testable import NowfrogCore

// SF src/core/automix/beats.test.ts (27 cases).
final class BeatsTests: XCTestCase {
    private typealias S = TestSignals
    private let sr = 11025.0

    private func empty(_ sec: Double, _ rate: Double = 11025) -> [Float] {
        [Float](repeating: 0, count: Int(JSMath.round(sec * rate)))
    }

    private func analyze(_ left: [Float], sr rate: Double = 11025, right: [Float]? = nil,
                         bounds: (Double, Double)? = nil) throws -> RhythmAnalysis {
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: rate, durationSec: Double(left.count) / rate)
        try a.push(left, right)
        let b = bounds ?? (0, Double(left.count) / rate)
        return try a.finish(startSec: b.0, endSec: b.1)
    }

    private func analyzeInChunks(_ left: [Float], _ size: Int) throws -> RhythmAnalysis {
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: sr, durationSec: Double(left.count) / sr)
        var i = 0
        while i < left.count {
            try a.push(Array(left[i..<min(left.count, i + size)]))
            i += size
        }
        return try a.finish(startSec: 0, endSec: Double(left.count) / sr)
    }

    /// Distance (s) from the nearest instant in times.
    private func distance(_ times: [Double], _ t: Double) -> Double { times.map { abs($0 - t) }.min() ?? .infinity }

    /// Distance (s) of t from the grid origin + k × step.
    private func gridDistance(_ t: Double, _ origin: Double, _ step: Double) -> Double {
        let r = ((t - origin).truncatingRemainder(dividingBy: step) + step).truncatingRemainder(dividingBy: step)
        return min(r, step - r)
    }

    private func grid(_ g: BeatGrid?, file: StaticString = #filePath, line: UInt = #line) throws -> BeatGrid {
        try XCTUnwrap(g, file: file, line: line)
    }

    /// Clicks at bpm for sec seconds, the first at offsetSec.
    private func clicks(_ bpm: Double, _ sec: Double, _ offsetSec: Double = 0, _ rate: Double = 11025) -> (out: [Float], times: [Double]) {
        var out = empty(sec, rate)
        let times = S.beatTimes(bpm, 0, sec, offsetSec)
        S.addHits(&out, rate, times, S.clickSound(rate), 0.5)
        return (out, times)
    }

    private func notReliable(_ r: RhythmAnalysis, file: StaticString = #filePath, line: UInt = #line) {
        for g in [r.intro, r.outro] {
            XCTAssertTrue(g == nil || g!.confidence < AutoMixBeats.reliableConfidence, file: file, line: line)
        }
    }

    // beatTimeAt
    func testBeatTimeAtIsDownbeatPlusNTimes60OverBpm() {
        let g = BeatGrid(bpm: 120, downbeatSec: 1.25, confidence: 1, fromSec: 0, toSec: 90)
        XCTAssertEqual(AutoMixBeats.beatTimeAt(g, 0), 1.25)
        XCTAssertEqual(AutoMixBeats.beatTimeAt(g, 4), 3.25, accuracy: 0.5e-12)
        XCTAssertEqual(AutoMixBeats.beatTimeAt(g, -2), 0.25, accuracy: 0.5e-12)
    }

    // createBeatAnalyzer
    func testClicksAt120Bpm() throws {
        let (out, times) = clicks(120, 60, 0.237)
        let r = try analyze(out)
        let g = try grid(r.intro)
        XCTAssertLessThan(abs(g.bpm - 120), 0.05)
        XCTAssertGreaterThanOrEqual(g.confidence, 0.9)
        let period = 60 / g.bpm
        let first = Int(((g.fromSec - g.downbeatSec) / period).rounded(.up))
        let last = Int(((g.toSec - 0.3 - g.downbeatSec) / period).rounded(.down))
        XCTAssertGreaterThan(last - first, 100)
        for n in first...last { XCTAssertLessThanOrEqual(distance(times, AutoMixBeats.beatTimeAt(g, Double(n))), 0.01) }
        let o = try grid(r.outro)
        XCTAssertLessThan(abs(o.bpm - 120), 0.05)
    }

    func testPrecisionClicksAt123_4BpmFor90s() throws {
        let (out, _) = clicks(123.4, 90, 0.11)
        let g = try grid(try analyze(out).intro)
        XCTAssertLessThan(abs(g.bpm - 123.4), 0.02)
    }

    func testDownbeatAccentedEvery4At128Bpm() throws {
        let sec = 60.0
        var out = empty(sec)
        let times = S.beatTimes(128, 0, sec, 0.31)
        let accented = times.enumerated().filter { $0.offset % 4 == 2 }.map(\.element)
        let normal = times.enumerated().filter { $0.offset % 4 != 2 }.map(\.element)
        S.addHits(&out, sr, normal, S.clickSound(sr), 0.25)
        S.addHits(&out, sr, accented, S.clickSound(sr), 0.75)
        let r = try analyze(out)
        let bar = (4 * 60) / 128.0
        for g in [try grid(r.intro), try grid(r.outro)] {
            XCTAssertLessThanOrEqual(gridDistance(g.downbeatSec, accented[0], bar), 0.01)
        }
    }

    func testSwingKickOnQuartersAt100BpmHatOnSwungEighths() throws {
        let sec = 60.0
        var out = empty(sec)
        let quarters = S.beatTimes(100, 0, sec, 0.05)
        S.addHits(&out, sr, quarters, S.kickSound(sr), 0.8)
        let swung = quarters.flatMap { [$0, $0 + (2.0 / 3) * (60.0 / 100)] }
        S.addHits(&out, sr, swung, S.hatSound(sr), 0.3)
        let g = try grid(try analyze(out).intro)
        XCTAssertLessThan(abs(g.bpm - 100), 0.5)
        XCTAssertGreaterThanOrEqual(g.confidence, AutoMixBeats.reliableConfidence)
    }

    func testDoubleHalfBpmKickAt70WithEighthsKickAt140() throws {
        let sec = 60.0
        var slow = empty(sec)
        S.addHits(&slow, sr, S.beatTimes(70, 0, sec, 0.12), S.kickSound(sr), 0.8)
        S.addHits(&slow, sr, S.beatTimes(140, 0, sec, 0.12), S.hatSound(sr), 0.3)
        let g = try grid(try analyze(slow).intro)
        let near = { (target: Double) in abs(g.bpm - target) / target < 0.005 }
        XCTAssertTrue(near(70) || near(140))
        XCTAssertGreaterThanOrEqual(g.confidence, 0.7)

        var fast = empty(sec)
        S.addHits(&fast, sr, S.beatTimes(140, 0, sec, 0.2), S.kickSound(sr), 0.8)
        let f = try grid(try analyze(fast).intro)
        XCTAssertLessThan(abs(f.bpm - 140) / 140, 0.005)
    }

    func testSilenceGivesNullGridsAndNoPhrases() throws {
        let r = try analyze(empty(30))
        XCTAssertEqual(r, RhythmAnalysis(intro: nil, outro: nil, introPhrases: [], outroPhrases: []))
    }

    func testNoRhythmPinkNoiseAndHeldChordWithSlowTremolo() throws {
        let n = Int(JSMath.round(60 * sr))
        for signal in [S.pinkNoise(n, 0.3), S.heldChord(n, sr, 0.5, 0.3)] {
            notReliable(try analyze(signal))
        }
    }

    func testDifferentTempoAtStartAndEnd() throws {
        var out = empty(120)
        let times = S.beatTimes(120, 0, 60) + S.beatTimes(124, 60, 120)
        S.addHits(&out, sr, times, S.clickSound(sr), 0.5)
        let r = try analyze(out)
        XCTAssertLessThan(abs(try grid(r.intro).bpm - 120), 0.1)
        XCTAssertLessThan(abs(try grid(r.outro).bpm - 124), 0.1)
    }

    /// 120 BPM: kick on every beat (accented on the first of the bar), hi-hat on eighths in blocks of 8 bars.
    private func phraseSignal(_ sec: Double) -> (out: [Float], blockSec: Double) {
        var out = empty(sec)
        let beats = S.beatTimes(120, 0, sec)
        S.addHits(&out, sr, beats.enumerated().filter { $0.offset % 4 == 0 }.map(\.element), S.kickSound(sr), 0.9)
        S.addHits(&out, sr, beats.enumerated().filter { $0.offset % 4 != 0 }.map(\.element), S.kickSound(sr), 0.5)
        let blockSec = Double(AutoMixBeats.phraseBars * AutoMixBeats.beatsPerBar * 60) / 120
        let hats = S.beatTimes(240, 0, sec).filter { Int((($0 / blockSec) + 1e-9).rounded(.down)) % 2 == 0 }
        S.addHits(&out, sr, hats, S.hatSound(sr), 0.3)
        return (out, blockSec)
    }

    func testPhrasesHatOnOrOffInBlocksOf8Bars() throws {
        let (out, blockSec) = phraseSignal(150)
        let r = try analyze(out)
        let o = try grid(r.outro)
        XCTAssertGreaterThanOrEqual(r.outroPhrases.count, 3)
        for t in r.outroPhrases {
            XCTAssertLessThanOrEqual(gridDistance(t, 0, blockSec), 0.02)
            XCTAssertGreaterThanOrEqual(t, o.fromSec)
            XCTAssertLessThanOrEqual(t, o.toSec)
        }
        for i in r.outroPhrases.indices.dropFirst() {
            XCTAssertLessThanOrEqual(abs(r.outroPhrases[i] - r.outroPhrases[i - 1] - blockSec), 0.02)
        }
        XCTAssertGreaterThanOrEqual(r.introPhrases.count, 3)
        for t in r.introPhrases { XCTAssertLessThanOrEqual(gridDistance(t, 0, blockSec), 0.02) }
    }

    func testRegionsIntroFromStartSecOutroToEndSec() throws {
        let (out, _) = clicks(120, 120, 0.1)
        let r = try analyze(out, bounds: (2, 117.5))
        let intro = try grid(r.intro)
        let outro = try grid(r.outro)
        XCTAssertEqual(intro.fromSec, 2)
        XCTAssertEqual(intro.toSec, 2 + AutoMixBeats.rhythmRegionSec)
        XCTAssertEqual(outro.toSec, 117.5)
        XCTAssertEqual(outro.fromSec, 117.5 - AutoMixBeats.rhythmRegionSec)
        XCTAssertGreaterThanOrEqual(intro.downbeatSec, 2)
        XCTAssertGreaterThanOrEqual(outro.downbeatSec, 117.5 - AutoMixBeats.rhythmRegionSec)
    }

    func testChunkedEqualsWhole() throws {
        let (out, _) = phraseSignal(100)
        let whole = try analyze(out)
        XCTAssertNotNil(whole.intro)
        XCTAssertEqual(try analyzeInChunks(out, 2757), whole)
        XCTAssertEqual(try analyze(out), whole) // deterministic
    }

    func testAnchorFromTheEdge25sOfNoiseOrChordThenDrums() throws {
        let sec = 90.0
        let n = Int(sec * sr)
        var noise = S.pinkNoise(n, 0.2)
        for i in Int(25 * sr)..<n { noise[i] = 0 }
        for var base in [noise, S.heldChord(n, sr, 0.3, 0.3)] {
            let kicks = S.beatTimes(124, 25, sec, 0.07)
            S.addHits(&base, sr, kicks, S.kickSound(sr), 0.8)
            S.addHits(&base, sr, S.beatTimes(248, 25, sec, 0.07), S.hatSound(sr), 0.2)
            let g = try grid(try analyze(base).intro)
            XCTAssertLessThan(abs(g.bpm - 124), 0.05)
            let period = 60 / g.bpm
            var checked = 0
            var k = ((26 - g.downbeatSec) / period).rounded(.up)
            while AutoMixBeats.beatTimeAt(g, k) < sec - 1 {
                XCTAssertLessThanOrEqual(distance(kicks, AutoMixBeats.beatTimeAt(g, k)), 0.01)
                checked += 1
                k += 1
            }
            XCTAssertGreaterThan(checked, 120)
        }
    }

    func testGaussianJitterWithin8msAnd16BarDrumBreakIsReliable() throws {
        let sec = 90.0
        var out = S.pinkNoise(Int(sec * sr), 0.01)
        let bar = (4 * 60) / 120.0
        let times = S.beatTimes(120, 0, sec, 0.1).filter { $0 < 30 || $0 >= 30 + 16 * bar }
        S.addHits(&out, sr, S.jitter(times, 0.004, 0.008), S.clickSound(sr), 0.5)
        let r = try analyze(out)
        for g in [try grid(r.intro), try grid(r.outro)] {
            XCTAssertLessThan(abs(g.bpm - 120), 0.05)
            XCTAssertGreaterThan(g.confidence, AutoMixBeats.reliableConfidence)
        }
    }

    func testGaussianJitterWith15msDeviationIsNotReliable() throws {
        let sec = 90.0
        var out = S.pinkNoise(Int(sec * sr), 0.01)
        S.addHits(&out, sr, S.jitter(S.beatTimes(120, 0, sec, 0.1), 0.015, 0.03), S.clickSound(sr), 0.5)
        notReliable(try analyze(out))
    }

    func testSixteenSecondsOfClicksInsideSilenceOrChordIsNotReliable() throws {
        let n = Int(90 * sr)
        for var base in [[Float](repeating: 0, count: n), S.heldChord(n, sr, 0.05, 0.3)] {
            S.addHits(&base, sr, S.beatTimes(120, 37, 53, 0), S.clickSound(sr), 0.5)
            notReliable(try analyze(base))
        }
    }

    func testBassBeatingIsNotAKick() throws {
        let n = Int(90 * sr)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sr
            out[i] = Float(0.3 * (sin(2 * Double.pi * 55 * t) + sin(2 * Double.pi * 56.9 * t)))
        }
        notReliable(try analyze(out))
    }

    func testAperiodicOnsetsAreNotReliable() throws {
        for (rate, seed) in [(2.0, UInt32(5)), (4.0, UInt32(9))] {
            var out = empty(60)
            S.addHits(&out, sr, S.poissonTimes(rate, 60, seed: seed), S.clickSound(sr), 0.5)
            notReliable(try analyze(out))
        }
    }

    func testFourOnTheFloorOrOneAndThreeWithEnergyChangingEvery8BarsGivesRightPhrasesAndDownbeat() throws {
        let sec = 150.0
        let first = 0.3
        let bar = (4 * 60) / 120.0
        let blockSec = Double(AutoMixBeats.phraseBars) * bar
        let hats = S.beatTimes(240, 0, sec, first).filter { Int((($0 - first) / blockSec + 1e-9).rounded(.down)) % 2 == 0 }
        let beats = S.beatTimes(120, 0, sec, first)
        for kicks in [beats, beats.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)] {
            var out = empty(sec)
            S.addHits(&out, sr, kicks, S.kickSound(sr), 0.8)
            S.addHits(&out, sr, hats, S.hatSound(sr), 0.3)
            let r = try analyze(out)
            for (g, phrases) in [(try grid(r.intro), r.introPhrases), (try grid(r.outro), r.outroPhrases)] {
                XCTAssertLessThanOrEqual(gridDistance(g.downbeatSec, first, bar), 0.01)
                XCTAssertGreaterThanOrEqual(phrases.count, 3)
                for t in phrases { XCTAssertLessThanOrEqual(gridDistance(t, first, blockSec), 0.02) }
            }
        }
    }

    func testNonFiniteValuesCountAsZero() throws {
        var (out, _) = clicks(120, 30, 0.2)
        var bad = out
        for (i, v) in [(1000, Float.nan), (50000, .infinity), (120000, -.infinity), (200000, .nan)] {
            bad[i] = v
            out[i] = 0
        }
        let r = try analyze(bad)
        XCTAssertEqual(r, try analyze(out))
        XCTAssertLessThan(abs(try grid(r.intro).bpm - 120), 0.05)

        // stereo at 44100 Hz (groups of 4 samples), odd blocks: non-finite values also across two pushes
        let rate = 44100.0
        var (left, _) = clicks(120, 20, 0.2, rate)
        var right = left.map { Float(0.5 * Double($0)) }
        var badLeft = left
        var badRight = right
        for (i, v) in [(2757 * 3 - 1, Float.nan), (2757 * 5, .infinity), (100001, -.infinity)] {
            badLeft[i] = v
            left[i] = 0
        }
        badRight[2757 * 7 - 2] = .nan
        right[2757 * 7 - 2] = 0
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: rate, durationSec: 20)
        var i = 0
        while i < badLeft.count {
            let end = min(badLeft.count, i + 2757)
            try a.push(Array(badLeft[i..<end]), Array(badRight[i..<end]))
            i += 2757
        }
        XCTAssertEqual(try a.finish(startSec: 0, endSec: 20), try analyze(left, sr: rate, right: right))
    }

    // SF "finishSteps: a passi = finish; confini non validi non chiudono". The Swift analyzer has no step-wise finish
    // (the app runs it in a background Task), so the step count assertion has no counterpart.
    func testInvalidBoundsDoNotCloseAndFinishEqualsAnalyze() throws {
        let (out, _) = phraseSignal(100)
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: sr, durationSec: 100)
        try a.push(out)
        XCTAssertThrowsError(try a.finish(startSec: 10, endSec: 5))
        XCTAssertThrowsError(try a.finish(startSec: .nan, endSec: 5))
        try a.push([Float]()) // still open
        XCTAssertEqual(try a.finish(startSec: 0, endSec: 100), try analyze(out))
        XCTAssertThrowsError(try a.push([Float](repeating: 0, count: 10)))
    }

    func test48kHz() throws {
        let rate = 48000.0
        let (out, _) = clicks(120, 40, 0.173, rate)
        let g = try grid(try analyze(out, sr: rate).intro)
        XCTAssertLessThan(abs(g.bpm - 120), 0.05)
        XCTAssertGreaterThanOrEqual(g.confidence, 0.9)
    }

    func test44100HzStereo() throws {
        let rate = 44100.0
        let (out, _) = clicks(120, 40, 0.173, rate)
        let right = out.map { Float(0.8 * Double($0)) }
        let g = try grid(try analyze(out, sr: rate, right: right).intro)
        XCTAssertLessThan(abs(g.bpm - 120), 0.05)
    }

    func testBandsThreeEnergiesOfTheSameLength() throws {
        let sec = 10.0
        let sum = { (x: [Double]) in x.reduce(0, +) }
        let tone = (0..<Int(sec * sr)).map { Float(0.5 * sin((2 * Double.pi * 1000 * Double($0)) / 11025)) }
        var kicks = empty(sec)
        S.addHits(&kicks, sr, S.beatTimes(120, 0, sec, 0.1), S.kickSound(sr), 0.8)
        func bandsOf(_ signal: [Float]) throws -> AutoMixBeats.BandEnergies {
            let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: sr, durationSec: sec)
            try a.push(signal)
            XCTAssertThrowsError(try a.bands()) { XCTAssertEqual("\($0)", "analysis not closed") }
            _ = try a.finish(startSec: 0, endSec: sec)
            return try a.bands()
        }
        let t = try bandsOf(tone)
        XCTAssertEqual(t.count, Int(sec) * 100)
        for band in [t.low, t.mid, t.high] { XCTAssertEqual(band.count, t.count) }
        XCTAssertGreaterThan(t.midFloor, 0)
        XCTAssertGreaterThan(sum(t.mid), 10 * sum(t.low))
        let k = try bandsOf(kicks)
        XCTAssertGreaterThan(sum(k.low), 10 * sum(k.mid))
        XCTAssertGreaterThan(sum(k.low), 10 * sum(k.high))
    }

    func testReducedSignalSameSamplesChunkedAndWhole() throws {
        /// Concatenation of the chunks given to onReduced (copied: the buffer is reused).
        func reducedOf(_ left: [Float], _ rate: Double, _ size: Int, _ right: [Float]? = nil) throws -> (out: [Float], rates: [Double]) {
            final class Box { var pieces: [[Float]] = []; var rates: [Double] = [] }
            let box = Box()
            let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: rate, durationSec: Double(left.count) / rate) { chunk, r in
                box.pieces.append(Array(chunk))
                if !box.rates.contains(r) { box.rates.append(r) }
            }
            var i = 0
            while i < left.count {
                let end = min(left.count, i + size)
                try a.push(Array(left[i..<end]), right.map { Array($0[i..<end]) })
                i += size
            }
            XCTAssertTrue(box.pieces.allSatisfy { $0.count == AutoMixBeats.reducedChunk }) // full chunks arrive during push
            _ = try a.finish(startSec: 0, endSec: Double(left.count) / rate)
            _ = try a.finish(startSec: 0, endSec: Double(left.count) / rate) // the rest arrives once
            return (box.pieces.flatMap { $0 }, box.rates)
        }
        // 11025 Hz mono: no reduction, the reduced signal is the track
        let (signal, _) = clicks(120, 30, 0.2)
        let whole = try reducedOf(signal, sr, signal.count)
        XCTAssertEqual(whole.rates, [sr])
        XCTAssertEqual(whole.out, signal)
        XCTAssertEqual(try reducedOf(signal, sr, 2757).out, whole.out)
        // 44100 Hz stereo: means of 4 samples of both channels, at 11025 Hz
        let rate = 44100.0
        let (left, _) = clicks(120, 20, 0.2, rate)
        let right = left.map { Float(0.5 * Double($0)) }
        let big = try reducedOf(left, rate, left.count, right)
        XCTAssertEqual(big.rates, [rate / 4])
        XCTAssertLessThanOrEqual(abs(Double(big.out.count) - 20 * (rate / 4)), Double(AutoMixBeats.reducedChunk))
        for j in [0, 2205, 2206, 2207, 50000] {
            var s = 0.0
            for i in (4 * j)..<(4 * j + 4) { s += Double(left[i]) + Double(right[i]) }
            XCTAssertEqual(Double(big.out[j]), s / 8, accuracy: 0.5e-6)
        }
        XCTAssertNotEqual(big.out[2205], 0) // the first click (0.2 s)
        XCTAssertEqual(try reducedOf(left, rate, 2757, right).out, big.out)
    }

    func testSnareWithoutKickRap() throws {
        let sec = 90.0
        let n = Int(sec * sr)
        var out = S.vocalLike(n, sr, 140)
        let pink = S.pinkNoise(n, 0.2)
        let rand = S.seededRandom(99)
        for i in 0..<n { out[i] = Float(Double(out[i]) + (Double(pink[i]) + 0.06 * (rand() * 2 - 1))) }
        let beats = S.beatTimes(90, 0, sec, 0.2)
        S.addHits(&out, sr, beats.enumerated().filter { $0.offset % 2 == 1 }.map(\.element), S.snareBurst(sr), 0.5)
        S.addHits(&out, sr, beats.enumerated().filter { $0.offset % 2 == 0 }.map(\.element), S.snareBurst(sr, seed: 11), 0.25)
        let r = try analyze(out)
        for g in [try grid(r.intro), try grid(r.outro)] {
            XCTAssertLessThan(abs(g.bpm - 90), 0.5)
            XCTAssertGreaterThanOrEqual(g.confidence, AutoMixBeats.reliableConfidence)
        }
    }

    func testErrorsChannelLengthsChannelCountPushAfterFinish() throws {
        let a = try AutoMixBeats.createBeatAnalyzer(sampleRate: sr, durationSec: 1)
        XCTAssertThrowsError(try a.push([Float](repeating: 0, count: 10), [Float](repeating: 0, count: 9)))
        try a.push([Float](repeating: 0, count: 10))
        XCTAssertThrowsError(try a.push([Float](repeating: 0, count: 10), [Float](repeating: 0, count: 10)))
        _ = try a.finish(startSec: 0, endSec: 1)
        XCTAssertThrowsError(try a.push([Float](repeating: 0, count: 10)))
        XCTAssertThrowsError(try AutoMixBeats.createBeatAnalyzer(sampleRate: 100, durationSec: 1))
    }
}

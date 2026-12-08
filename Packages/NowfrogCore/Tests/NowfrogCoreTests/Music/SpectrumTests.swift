import XCTest
@testable import NowfrogCore

// SF src/core/visual/spectrum.test.ts (24 expectations groups → 24 cases below, `it` by `it`).
final class SpectrumTests: XCTestCase {
    // MARK: bandLevels

    func testLogBandsFirstNarrowLastWide() {
        XCTAssertEqual(Spectrum.bandEdges(8, 3), [0, 2, 4, 8])
        // every band has at least one bin even with many bands
        let edges = Spectrum.bandEdges(128, 24)
        XCTAssertEqual(edges[0], 0)
        XCTAssertEqual(edges[24], 128)
        for i in 1..<edges.count { XCTAssertGreaterThan(edges[i], edges[i - 1]) }
        XCTAssertLessThan(edges[1] - edges[0], edges[24] - edges[23])
    }

    func testMeanOfTheBinsOfEachBandFrom0To1() {
        let levels = Spectrum.bandLevels([255, 255, 0, 255, 51, 51, 51, 51], 3)
        XCTAssertEqual(levels.count, 3)
        XCTAssertEqual(levels[0], 1, accuracy: 0.005)
        XCTAssertEqual(levels[1], 0.5, accuracy: 0.005)
        XCTAssertEqual(levels[2], 0.2, accuracy: 0.005)
    }

    func testSilenceIsZeroMoreBandsThanBinsNoEmptyBand() {
        XCTAssertEqual(Spectrum.bandLevels([UInt8](repeating: 0, count: 128), 5), [0, 0, 0, 0, 0])
        let levels = Spectrum.bandLevels([255, 0], 4)
        XCTAssertEqual(levels.count, 4)
        for l in levels { XCTAssertTrue(l.isFinite) }
        XCTAssertEqual(Spectrum.bandLevels([], 3), [0, 0, 0])
        XCTAssertEqual(Spectrum.bandLevels([UInt8](repeating: 0, count: 8), 0), [])
    }

    func testWithOutReusesTheVector() {
        var out: [Double] = [9, 9, 9, 9, 9]
        Spectrum.bandLevels([255, 255, 0, 255, 51, 51, 51, 51], 3, into: &out)
        XCTAssertEqual(out.count, 3)
        XCTAssertEqual(out[2], 0.2, accuracy: 0.005)
        XCTAssertEqual(Spectrum.bandEdges(128, 24), Spectrum.bandEdges(128, 24))
    }

    func testEdgesCachedPerBinsAndBands() {
        XCTAssertEqual(Spectrum.bandEdges(8, 3), Spectrum.bandEdges(8, 3))
        XCTAssertNotEqual(Spectrum.bandEdges(16, 3), Spectrum.bandEdges(8, 3))
        XCTAssertEqual(Spectrum.bandEdges(16, 3)[3], 16)
        XCTAssertNotEqual(Spectrum.bandEdges(8, 4), Spectrum.bandEdges(8, 3))
        XCTAssertEqual(Spectrum.bandEdges(8, 4).count, 5)
    }

    // MARK: BeatTracker

    /// Levels of 16 bands: bass (first 4) at `bass`, the rest at `rest`.
    private func frame(_ bass: Double, _ rest: Double = 0.2) -> [Double] { (0..<16).map { $0 < 4 ? bass : rest } }

    /// Frames at 60 per second for `durationMs`; a 50 ms kick every `periodMs` (0 = never). `noise`: amplitude of a
    /// deterministic noise (7 Hz sine) on the base.
    private func run(_ durationMs: Double, _ periodMs: Double, base: Double = 0.1, peak: Double = 0.9, noise: Double = 0) -> [Double] {
        var tracker = BeatTracker()
        var beats: [Double] = []
        var i = 0.0
        while i * (1000 / 60) <= durationMs {
            let t = i * (1000 / 60)
            let inPulse = periodMs > 0 && t.truncatingRemainder(dividingBy: periodMs) < 50
            let low = base + noise * sin((2 * Double.pi * 7 * t) / 1000)
            if tracker.push(frame(inPulse ? peak : low, base), t) { beats.append(t) }
            i += 1
        }
        return beats
    }

    func testBeatDetectedOnPulsesAt120Bpm() {
        let beats = run(4000, 500)
        // 9 pulses (0, 500, ..., 4000): at the first the average is not there yet, the others are all seen
        XCTAssertGreaterThanOrEqual(beats.count, 7)
        XCTAssertLessThanOrEqual(beats.count, 9)
        for t in beats { XCTAssertLessThan(t.truncatingRemainder(dividingBy: 500), 50) }
        // one beat per pulse, on the pulse's first frame (at 60 fps the start falls within 17 ms)
        for i in 1..<beats.count { XCTAssertLessThan(abs(beats[i] - beats[i - 1] - 500), 20) }
    }

    func testBeatsWithBassNearSaturation() {
        let beats = run(4000, 500, base: 0.85, peak: 1)
        XCTAssertGreaterThanOrEqual(beats.count, 7)
        for t in beats { XCTAssertLessThan(t.truncatingRemainder(dividingBy: 500), 50) }
        // a little noise on the base does not fire beats between pulses
        let noisy = run(4000, 500, base: 0.85, peak: 1, noise: 0.02)
        XCTAssertGreaterThanOrEqual(noisy.count, 7)
        for t in noisy { XCTAssertLessThan(t.truncatingRemainder(dividingBy: 500), 50) }
    }

    func testBeatsWithRealDbDynamicsKickOf008On055() {
        let beats = run(4000, 500, base: 0.55, peak: 0.63, noise: 0.01)
        // the average starts at the first frame and settles in about a second: from 1.5 s every beat is seen
        XCTAssertGreaterThanOrEqual(beats.filter { $0 >= 1500 }.count, 5)
        for t in beats { XCTAssertLessThan(t.truncatingRemainder(dividingBy: 500), 50) }
    }

    func testNoBeatOnSmallBassWobbles() {
        XCTAssertEqual(run(4000, 0, base: 0.55, peak: 0.55, noise: 0.02), [])
    }

    func testAVolumeJumpGivesAtMostOneBeat() {
        var tracker = BeatTracker()
        var beats: [Double] = []
        var t = 0.0
        while t <= 4000 {
            if tracker.push(frame(t < 1000 ? 0.4 : 0.6, 0.3), t) { beats.append(t) }
            t += 1000 / 60
        }
        XCTAssertLessThanOrEqual(beats.count, 1)
    }

    func testAFadeInGivesAtMostOneBeat() {
        var tracker = BeatTracker()
        var beats: [Double] = []
        var t = 0.0
        while t <= 3000 {
            if tracker.push(frame(0.3 + (0.14 * t) / 1000, 0.3), t) { beats.append(t) }
            t += 1000 / 60
        }
        XCTAssertLessThanOrEqual(beats.count, 1)
    }

    func testNoBeatNearSilence() {
        XCTAssertEqual(run(4000, 500, base: 0.02, peak: 0.09), [])
    }

    func testBeatThresholdNeverAbove1() {
        for avg in [0, 0.2, 0.5, 0.8, 0.9, 0.95, 0.99] { XCTAssertLessThanOrEqual(avg + Spectrum.beatMargin(avg), 1) }
        XCTAssertGreaterThan(Spectrum.beatMargin(0), 0)
    }

    func testNoBeatOnSilenceOrConstantSound() {
        XCTAssertEqual(run(4000, 0, base: 0, peak: 0), [])
        XCTAssertEqual(run(4000, 0, base: 0.8, peak: 0.8), [])
    }

    func testAtLeast250msBetweenBeats() {
        XCTAssertEqual(Spectrum.beatMinGapMs, 250)
        // pulses every 100 ms: too close, at most one every 250 ms
        let beats = run(3000, 100)
        XCTAssertGreaterThan(beats.count, 0)
        for i in 1..<beats.count { XCTAssertGreaterThanOrEqual(beats[i] - beats[i - 1], Spectrum.beatMinGapMs) }
    }

    func testSaysOnlyWhetherThereIsABeatNeverWithoutBands() {
        var tracker = BeatTracker()
        XCTAssertFalse(tracker.push(frame(0.1, 0.1), 0))
        XCTAssertTrue(tracker.push(frame(1, 0.1), 16))
        XCTAssertFalse(tracker.push([], 300))
    }

    // MARK: BarNormalizer

    /// Applies the normaliser to one band for `ms` at 60 fps with the value `at(t)`; returns the last output.
    @discardableResult
    private func feed(_ n: inout BarNormalizer, _ ms: Double, _ at: (Double) -> Double) -> Double {
        var out: [Double] = []
        var last = 0.0
        var t = 0.0
        while t < ms {
            n.apply([at(t)], 1000 / 60, into: &out)
            last = out[0]
            t += 1000 / 60
        }
        return last
    }

    func testWidensTheDynamics() {
        var n = BarNormalizer()
        feed(&n, 3000) { (($0 / 250).rounded(.down)).truncatingRemainder(dividingBy: 2) == 0 ? 0.5 : 0.6 }
        var out: [Double] = []
        n.apply([0.6], 1000 / 60, into: &out)
        XCTAssertGreaterThan(out[0], 0.8)
        n.apply([0.5], 1000 / 60, into: &out)
        XCTAssertLessThan(out[0], 0.2)
    }

    func testSmallNoiseStaysSmall() {
        var n = BarNormalizer()
        var values: [Double] = []
        var out: [Double] = []
        var t = 0.0
        while t < 3000 {
            n.apply([0.5 + 0.01 * sin((2 * Double.pi * 7 * t) / 1000)], 1000 / 60, into: &out)
            values.append(out[0])
            t += 1000 / 60
        }
        let settled = values.dropFirst(60)
        XCTAssertLessThan(settled.max()! - settled.min()!, 0.2)
    }

    func testValuesAlwaysIn01OnePerBand() {
        var n = BarNormalizer()
        var out: [Double] = []
        n.apply([0, 1, 0.5], 16, into: &out)
        n.apply([1, 0, 0.5], 16, into: &out)
        XCTAssertEqual(out.count, 3)
        for v in out {
            XCTAssertGreaterThanOrEqual(v, 0)
            XCTAssertLessThanOrEqual(v, 1)
        }
    }

    // MARK: smoothBars

    func testFastAttackSlowRelease() {
        let up = Spectrum.smoothBars([0], [1], 16)[0]
        let down = 1 - Spectrum.smoothBars([1], [0], 16)[0]
        XCTAssertGreaterThan(up, 0.3)
        XCTAssertLessThanOrEqual(up, 1)
        XCTAssertGreaterThan(down, 0)
        XCTAssertLessThan(down, up / 3)
    }

    func testReachesTheNewValueZeroDtKeepsTheOld() {
        XCTAssertEqual(Spectrum.smoothBars([0, 1], [1, 0], 5000).map { ($0 * 1000).rounded() / 1000 }, [1, 0])
        XCTAssertEqual(Spectrum.smoothBars([0.3, 0.6], [1, 0], 0), [0.3, 0.6])
    }

    func testAtRestReachesExactlyZero() {
        var bars: [Double] = [1, 0.5]
        for _ in 0..<300 { bars = Spectrum.smoothBars(bars, [0, 0], 16) }
        XCTAssertEqual(bars, [0, 0])
    }

    func testLengthOfTheNewVectorMissingBarsStartAtZero() {
        let out = Spectrum.smoothBars([0.5], [0.5, 1, 1], 16)
        XCTAssertEqual(out.count, 3)
        XCTAssertEqual(out[0], 0.5, accuracy: 0.005)
        XCTAssertGreaterThan(out[1], 0)
        XCTAssertLessThan(out[1], 1)
    }

    // MARK: spectrumShouldRun

    func testAnalysisSuspendedWhenNotNeeded() {
        XCTAssertTrue(Spectrum.shouldRun(consumers: 1, appActive: true, playing: true))
        XCTAssertTrue(Spectrum.shouldRun(consumers: 3, appActive: true, playing: true))
        XCTAssertFalse(Spectrum.shouldRun(consumers: 0, appActive: true, playing: true))
        XCTAssertFalse(Spectrum.shouldRun(consumers: 1, appActive: false, playing: true))
        XCTAssertFalse(Spectrum.shouldRun(consumers: 1, appActive: true, playing: false))
        XCTAssertFalse(Spectrum.shouldRun(consumers: 0, appActive: false, playing: false))
    }

    // MARK: Web Audio AnalyserNode emulation (dossier §8.5: Blackman window, |FFT|/N, smoothing 0.5, −80…−10 dB)

    func testAnalyserPeaksAtTheSineBin() {
        var a = SpectrumAnalyser()
        let k = 10
        let samples = (0..<256).map { Float(0.5 * sin(2 * Double.pi * Double(k) * Double($0) / 256)) }
        let bytes = a.byteFrequencyData(samples, magnitudes: SpectrumAnalyser.dftMagnitudes)
        XCTAssertEqual(bytes.count, 128)
        XCTAssertEqual(bytes.firstIndex(of: bytes.max()!), k)
        XCTAssertGreaterThan(bytes[k], 190)   // first read: half the magnitude (0.5 · 0.42 / 2 / 2 ≈ −25.6 dB)
        XCTAssertLessThan(bytes[k + 20], 20)
    }

    func testAnalyserSilenceIsZeroAndSmoothsHalfway() {
        var a = SpectrumAnalyser()
        XCTAssertEqual(a.byteFrequencyData([Float](repeating: 0, count: 256), magnitudes: SpectrumAnalyser.dftMagnitudes),
                       [UInt8](repeating: 0, count: 128))
        let tone = (0..<256).map { Float(0.5 * sin(2 * Double.pi * 10 * Double($0) / 256)) }
        let first = a.byteFrequencyData(tone, magnitudes: SpectrumAnalyser.dftMagnitudes)[10]
        let second = a.byteFrequencyData(tone, magnitudes: SpectrumAnalyser.dftMagnitudes)[10]
        // the first read after silence is half the magnitude, the second three quarters (+3.5 dB)
        XCTAssertLessThan(first, second)
        XCTAssertEqual(Double(second) - Double(first), 255.0 / 70 * 20 * log10(1.5), accuracy: 1.5)
    }

    func testAnalyserByteScale() {
        XCTAssertEqual(SpectrumAnalyser.byte(fromDb: -80), 0)
        XCTAssertEqual(SpectrumAnalyser.byte(fromDb: -100), 0)
        XCTAssertEqual(SpectrumAnalyser.byte(fromDb: -10), 255)
        XCTAssertEqual(SpectrumAnalyser.byte(fromDb: 0), 255)
        XCTAssertEqual(SpectrumAnalyser.byte(fromDb: -45), 127)
        XCTAssertEqual(SpectrumAnalyser.blackman(256)[0], 0, accuracy: 1e-6)
        XCTAssertEqual(SpectrumAnalyser.blackman(256)[128], 1, accuracy: 1e-6)
    }
}

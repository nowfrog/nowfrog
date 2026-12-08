import XCTest
@testable import NowfrogCore

// SF src/core/visual/beatEffects.test.ts (18 cases).
final class BeatEffectsTests: XCTestCase {
    private typealias B = BeatEffects

    // coverPulseScale
    func testPulseScaleFrom1To104Linear() {
        XCTAssertEqual(B.coverPulseMax, 0.04)
        XCTAssertEqual(B.coverPulseScale(0), 1)
        XCTAssertEqual(B.coverPulseScale(1), 1.04, accuracy: 1e-10)
        XCTAssertEqual(B.coverPulseScale(0.5), 1.02, accuracy: 1e-10)
    }

    func testPulseScaleClampsAndTreatsInvalidAsSubtle() {
        XCTAssertEqual(B.coverPulseScale(3), 1.04, accuracy: 1e-10)
        XCTAssertEqual(B.coverPulseScale(-1), 1)
        XCTAssertEqual(B.coverPulseScale(.nan), 1)
        XCTAssertEqual(B.coverPulseScale(.infinity), 1)
    }

    // pulseVisible
    func testNoPulseWhenTheScaleDoesNotExceed1() {
        XCTAssertFalse(B.pulseVisible(B.coverPulseScale(0)))
        XCTAssertTrue(B.pulseVisible(B.coverPulseScale(0.5)))
    }

    // coverGlowPeak and coverGlowOpacity
    func testGlowGrowsWithIntensity() {
        XCTAssertEqual(B.coverGlowPeak(0), 0.35, accuracy: 1e-10)
        XCTAssertEqual(B.coverGlowPeak(1), 0.8, accuracy: 1e-10)
        XCTAssertGreaterThan(B.coverGlowPeak(0.5), B.coverGlowPeak(0))
    }

    func testWithoutBeatTheGlowIsOff() {
        XCTAssertEqual(B.coverGlowOpacity(0, 1), 0)
    }

    func testGlowAtTheBeatIsThePeakHalfwayHalf() {
        XCTAssertEqual(B.coverGlowOpacity(1, 0.5), B.coverGlowPeak(0.5), accuracy: 1e-10)
        XCTAssertEqual(B.coverGlowOpacity(0.5, 1), 0.4, accuracy: 1e-10)
        XCTAssertEqual(B.coverGlowOpacity(5, 5), B.coverGlowPeak(1), accuracy: 1e-10)
    }

    func testGlowInvalidValues() {
        XCTAssertEqual(B.coverGlowOpacity(.nan, 1), 0)
        XCTAssertEqual(B.coverGlowOpacity(1, .nan), B.coverGlowPeak(0), accuracy: 1e-10)
    }

    // pulseWhileFlying
    func testPulseOnTheGroundWholeFlyingStays1() {
        XCTAssertEqual(B.pulseWhileFlying(1.04, 0), 1.04, accuracy: 1e-10)
        XCTAssertEqual(B.pulseWhileFlying(1.04, 1), 1)
        XCTAssertEqual(B.pulseWhileFlying(1, 0), 1)
    }

    // waveBarHeight
    func testBarHeightFromRestToFull() {
        XCTAssertEqual(B.waveBarHeight(0, 3, 14), 3)
        XCTAssertEqual(B.waveBarHeight(1, 3, 14), 14)
        XCTAssertEqual(B.waveBarHeight(0.5, 2, 12), 7)
    }

    func testBarHeightOutOfRangeOrInvalid() {
        XCTAssertEqual(B.waveBarHeight(2, 3, 14), 14)
        XCTAssertEqual(B.waveBarHeight(-1, 3, 14), 3)
        XCTAssertEqual(B.waveBarHeight(.nan, 3, 14), 3)
    }

    // rainbowHue
    func testBarsCoverTheSpreadColoursFlowWithThePhase() {
        XCTAssertEqual(B.rainbowHue(0, 0, 5), 0)
        XCTAssertEqual(B.rainbowHue(0, 4, 5), B.rainbowSpread * 360, accuracy: 1e-9)
        XCTAssertEqual(B.rainbowHue(0.25, 0, 5), 90, accuracy: 1e-9)
        XCTAssertEqual(B.rainbowHue(1.25, 2, 5), B.rainbowHue(0.25, 2, 5), accuracy: 1e-9)
    }

    func testHueAlwaysIn0To360InvalidIs0() {
        for phase in [0, 0.4, 0.99, 3.7] {
            for i in 0..<9 {
                let h = B.rainbowHue(phase, Double(i), 9)
                XCTAssertGreaterThanOrEqual(h, 0)
                XCTAssertLessThan(h, 360)
            }
        }
        XCTAssertEqual(B.rainbowHue(.nan, 0, 5), 0)
        XCTAssertEqual(B.rainbowHue(0.5, 0, 0), 0)
        XCTAssertEqual(B.rainbowHue(0.5, 0, 1), 180, accuracy: 1e-9)
    }

    // waveBarScale
    func testBarScaleIsWantedHeightOverMax() {
        XCTAssertEqual(B.waveBarScale(1, 2, 12), 1)
        XCTAssertEqual(B.waveBarScale(0, 2, 12), 2.0 / 12, accuracy: 1e-10)
        XCTAssertEqual(B.waveBarScale(0.5, 2, 12), 7.0 / 12, accuracy: 1e-10)
    }

    func testInvalidMaxIsNoScale() {
        XCTAssertEqual(B.waveBarScale(0.5, 2, 0), 1)
        XCTAssertEqual(B.waveBarScale(0.5, 2, .nan), 1)
    }

    // coverPulseActive
    func testCoverPulseOnlyWithEffectMusicFocusAndBigCover() {
        XCTAssertTrue(B.coverPulseActive(coverPulse: true, playing: true, focused: true, lyricsOpen: false))
        XCTAssertFalse(B.coverPulseActive(coverPulse: false, playing: true, focused: true, lyricsOpen: false))
        XCTAssertFalse(B.coverPulseActive(coverPulse: true, playing: false, focused: true, lyricsOpen: false))
        XCTAssertFalse(B.coverPulseActive(coverPulse: true, playing: true, focused: false, lyricsOpen: false))
        XCTAssertFalse(B.coverPulseActive(coverPulse: true, playing: true, focused: true, lyricsOpen: true))
    }

    // wavesActive
    func testWavesOnWithEffectMusicAndFocus() {
        XCTAssertTrue(B.wavesActive(waves: true, playing: true, focused: true))
    }

    func testWavesOffWithAModalAbove() {
        XCTAssertFalse(B.wavesActive(waves: true, playing: true, focused: false))
    }

    func testWavesOffWithEffectOffOrPaused() {
        XCTAssertFalse(B.wavesActive(waves: false, playing: true, focused: true))
        XCTAssertFalse(B.wavesActive(waves: true, playing: false, focused: true))
    }
}

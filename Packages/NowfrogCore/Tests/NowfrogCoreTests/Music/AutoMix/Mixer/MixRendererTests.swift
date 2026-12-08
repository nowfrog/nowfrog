import XCTest
@testable import NowfrogCore

/// The mixer's render side: what SF got from Web Audio (sample-accurate starts and stops, AudioParam ramps, biquads,
/// delay with feedback, playbackRate) and the WSOLA stretch of `pitchCorrection`.
final class MixRendererTests: XCTestCase {
    private func ramp(_ n: Int, scale: Float = 1) -> [Float] { (0..<n).map { Float($0) / Float(n) * scale } }

    private func graph(_ sr: Double) -> MixGraph { MixGraph(renderer: MixRenderer(sampleRate: sr)) }

    func testASourceStartsOnItsFrameFromItsOffset() {
        let g = graph(1000)
        let buf = MixBuffer(left: ramp(1000), sampleRate: 1000)
        let src = g.makeSource(buf)
        let side = g.makeSide(src, gain: 1)
        g.connect(side)
        src.start(0.1, offset: 0.2)
        g.commit()
        let out = g.renderer.render(300)
        XCTAssertEqual(out.left[99], 0)
        XCTAssertEqual(out.left[100], buf.sample(200, 0), accuracy: 1e-6)
        XCTAssertEqual(out.left[250], buf.sample(350, 0), accuracy: 1e-6)
        XCTAssertEqual(out.right[250], out.left[250], "a mono buffer feeds both channels")
    }

    func testEndedOnceAtTheStopTimeAndAtTheEndOfTheBuffer() {
        let g = graph(1000)
        let buf = MixBuffer(left: [Float](repeating: 0.5, count: 100), sampleRate: 1000)
        let a = g.makeSource(buf), b = g.makeSource(buf)
        g.connect(g.makeSide(a, gain: 1))
        g.connect(g.makeSide(b, gain: 1))
        var ended: [String] = []
        a.onEnded = { ended.append("a") }
        b.onEnded = { ended.append("b") }
        a.start(0)
        b.start(0)
        b.stop(0.05)
        g.commit()
        let out = g.renderer.render(200)
        g.drain()
        XCTAssertEqual(ended, ["b", "a"])
        XCTAssertEqual(out.left[49], 1, accuracy: 1e-3)
        XCTAssertEqual(out.left[50], 0.5, accuracy: 1e-3)
        XCTAssertEqual(out.left[100], 0)
        _ = g.renderer.render(200)
        g.drain()
        XCTAssertEqual(ended, ["b", "a"])
    }

    func testGainRampIsFollowedSampleBySample() {
        let g = graph(1000)
        let buf = MixBuffer(left: [Float](repeating: 0.5, count: 2000), sampleRate: 1000)
        let src = g.makeSource(buf)
        let side = g.makeSide(src, gain: 0)
        side.gain.setValueAtTime(0, 0)
        side.gain.linearRampToValueAtTime(1, 1)
        g.connect(side)
        src.start(0)
        g.commit()
        let out = g.renderer.render(1200)
        XCTAssertEqual(out.left[500], 0.25, accuracy: 1e-3)
        XCTAssertEqual(out.left[250], 0.125, accuracy: 1e-3)
        XCTAssertEqual(out.left[1100], 0.5, accuracy: 1e-3)
    }

    func testALateStartCatchesUpWithItsPlace() {
        let g = graph(1000)
        let buf = MixBuffer(left: ramp(1000), sampleRate: 1000)
        _ = g.renderer.render(100)
        let src = g.makeSource(buf)
        g.connect(g.makeSide(src, gain: 1))
        src.start(0.05)   // already past: plays as if started then
        g.commit()
        let out = g.renderer.render(10)
        XCTAssertEqual(out.left[0], buf.sample(50, 0), accuracy: 1e-6)
    }

    func testHalfSpeedPlaysEveryFrameTwice() {
        let g = graph(1000)
        let buf = MixBuffer(left: ramp(1000), sampleRate: 1000)
        let src = g.makeSource(buf)
        src.playbackRate.automation = ParamAutomation(0.5)
        g.connect(g.makeSide(src, gain: 1))
        src.start(0)
        g.commit()
        let out = g.renderer.render(400)
        XCTAssertEqual(out.left[200], buf.sample(100, 0), accuracy: 1e-5)
        XCTAssertEqual(out.left[201], (buf.sample(100, 0) + buf.sample(101, 0)) / 2, accuracy: 1e-5)
    }

    func testMarkerRunsOnceWhenTheClockPassesIt() {
        let g = graph(1000)
        var fired = 0
        g.addMarker(at: 0.15) { fired += 1 }
        g.commit()
        _ = g.renderer.render(100)
        g.drain()
        XCTAssertEqual(fired, 0)
        _ = g.renderer.render(100)
        g.drain()
        _ = g.renderer.render(100)
        g.drain()
        XCTAssertEqual(fired, 1)
    }

    func testEchoRepeatsAtTheDelayWithTheFeedback() {
        let g = graph(1000)
        var l = [Float](repeating: 0, count: 2000)
        l[0] = 1
        let buf = MixBuffer(left: l, sampleRate: 1000)
        let src = g.makeSource(buf)
        let side = g.makeSide(src, gain: 0)   // only the echo is heard
        g.connect(side)
        let echo = g.makeEcho(source: src, delaySec: 0.25, feedback: 0.5, highpassHz: 0, maxDelaySec: 1)
        echo.send.automation = ParamAutomation(1)
        g.connect(echo)
        src.start(0)
        g.commit()
        let out = g.renderer.render(1000)
        XCTAssertEqual(out.left[250], 1, accuracy: 1e-3)
        XCTAssertEqual(out.left[500], 0.5, accuracy: 1e-3)
        XCTAssertEqual(out.left[750], 0.25, accuracy: 1e-3)
        XCTAssertEqual(out.left[600], 0, accuracy: 1e-6)
    }

    func testFiltersAtRestAreTheIdentityAndTheBassCutIsThirtyDb() {
        let sr = 44100.0
        XCTAssertTrue(MixBiquad(.highpass, frequency: 0, q: 3, gainDb: 0, sampleRate: sr).isIdentity)
        XCTAssertTrue(MixBiquad(.lowpass, frequency: sr / 2, q: 3, gainDb: 0, sampleRate: sr).isIdentity)
        XCTAssertTrue(MixBiquad(.lowshelf, frequency: 180, q: 0, gainDb: 0, sampleRate: sr).isIdentity)
        let shelf = MixBiquad(.lowshelf, frequency: 180, q: 0, gainDb: -30, sampleRate: sr)
        XCTAssertEqual(20 * log10(shelf.magnitude(at: 20, sampleRate: sr)), -30, accuracy: 0.5)
        XCTAssertEqual(20 * log10(shelf.magnitude(at: 8000, sampleRate: sr)), 0, accuracy: 0.2)
        let hp = MixBiquad(.highpass, frequency: 2200, q: 3, gainDb: 0, sampleRate: sr)
        XCTAssertLessThan(20 * log10(hp.magnitude(at: 100, sampleRate: sr)), -50)
        XCTAssertEqual(20 * log10(hp.magnitude(at: 2200, sampleRate: sr)), 3, accuracy: 0.1, "Q in dB at the cutoff")
        let lp = MixBiquad(.lowpass, frequency: 200, q: 3, gainDb: 0, sampleRate: sr)
        XCTAssertLessThan(20 * log10(lp.magnitude(at: 5000, sampleRate: sr)), -50)
    }

    func testStretchAtSpeedOneIsTheInputItself() {
        let g = graph(8000)
        var l = [Float](repeating: 0, count: 16000)
        for i in 0..<l.count { l[i] = sin(Float(i) * 0.37) * 0.5 + sin(Float(i) * 0.051) * 0.3 }
        let buf = MixBuffer(left: l, sampleRate: 8000)
        let src = g.makeSource(buf, pitchCorrection: true)
        g.connect(g.makeSide(src, gain: 1))
        src.start(0, offset: 0.5)
        g.commit()
        let out = g.renderer.render(8000)
        for i in stride(from: 0, to: 8000, by: 97) {
            XCTAssertEqual(out.left[i], buf.sample(4000 + i, 0), accuracy: 1e-6)
        }
    }

    func testStretchFollowsTheSpeedIntegralWithinTheTolerance() {
        let sr = 8000.0
        let g = graph(sr)
        let n = 80000
        // a slow ramp: the sample value says which frame is heard
        let buf = MixBuffer(left: ramp(n), sampleRate: sr)
        let src = g.makeSource(buf, pitchCorrection: true)
        src.playbackRate.automation = ParamAutomation(1.06)
        g.connect(g.makeSide(src, gain: 1))
        src.start(0, offset: 1)
        g.commit()
        let out = g.renderer.render(40000)
        let tol = Double(MixWsola.tolerance(sr) + MixWsola.hop(sr) / 8)
        for i in stride(from: 0, to: 40000, by: 1013) {
            let heard = Double(out.left[i]) * Double(n)
            let expected = 8000 + 1.06 * Double(i)
            XCTAssertEqual(heard, expected, accuracy: tol, "frame \(i)")
        }
    }

    func testReversedSegmentPlaysBackwards() {
        let buf = MixBuffer(left: ramp(1000), sampleRate: 1000)
        let rev = buf.reversedSegment(fromSec: 0.2, lenSec: 0.1)
        XCTAssertEqual(rev.frames, 100)
        XCTAssertEqual(rev.sample(0, 0), buf.sample(299, 0), accuracy: 1e-6)
        XCTAssertEqual(rev.sample(99, 0), buf.sample(200, 0), accuracy: 1e-6)
    }
}

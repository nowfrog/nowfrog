import Foundation

/// Echo out of the outgoing track in a Full AutoMix crossfade (SF `echo.ts`): delay, tail and send curve. The engine
/// builds the graph (send before the source gain -> high-pass -> delay with feedback) and schedules the curves computed
/// here.
public enum AutoMixEcho {
    /// Delay without a known BPM (s): a dotted eighth at 120 BPM.
    public static let defaultDelaySec: Double = 0.375
    /// The in-tempo delay (one beat) is doubled or halved until it sits in this range (s).
    public static let minDelaySec: Double = 0.25
    public static let maxDelaySec: Double = 0.75
    /// Minimum reliability of the outro grid to use its BPM.
    public static let minConfidence: Double = 0.4
    /// Feedback: each repeat -5.2 dB from the previous one.
    public static let feedback: Double = 0.55
    /// Highest feedback the engine accepts: at 1 or more the echo would never die.
    public static let maxFeedback: Double = 0.9
    /// Peak send level (relative to outGain).
    public static let send: Double = 0.75
    /// High-pass on the send (Hz): repeats without the bass.
    public static let highpassHz: Double = 250
    /// The tail is over below this fraction of the initial level (-60 dB).
    public static let tailFloor: Double = 0.001
    /// Largest delay of the engine's delay line (s): covers maxDelaySec and defaultDelaySec.
    public static let maxDelayNodeSec: Double = 1

    /// Delay (s): one beat at `bpm` brought into [minDelaySec, maxDelaySec]; without a valid BPM the default.
    public static func echoDelaySec(_ bpm: Double? = nil) -> Double {
        guard let bpm, bpm.isFinite, bpm > 0 else { return defaultDelaySec }
        var beat = 60 / bpm
        while beat < minDelaySec { beat *= 2 }
        while beat > maxDelaySec { beat /= 2 }
        return beat
    }

    /// Echo of the outgoing track from its analysis (BPM of the outro grid if reliable enough).
    public static func echoOutFor(_ analysis: TrackAnalysis?) -> EchoOut {
        var bpm: Double?
        if let grid = analysis?.rhythm?.outro, grid.confidence >= minConfidence { bpm = grid.bpm }
        return EchoOut(delaySec: echoDelaySec(bpm), feedback: feedback, send: send)
    }

    /// The echo can be scheduled: delay within the delay line, feedback below maxFeedback, send in 0...1.
    public static func validEcho(_ echo: EchoOut) -> Bool {
        guard echo.delaySec.isFinite, echo.feedback.isFinite, echo.send.isFinite else { return false }
        let delayOk = echo.delaySec > 0 && echo.delaySec <= maxDelayNodeSec
        return delayOk && echo.feedback >= 0 && echo.feedback < maxFeedback && echo.send >= 0 && echo.send <= 1
    }

    /// Length (s) of the tail after the end of the send: repeats until the level drops below tailFloor, plus one repeat
    /// of margin. Without feedback one repeat (plus margin).
    public static func echoTailSec(_ echo: EchoOut) -> Double {
        let repeats = echo.feedback > 0 ? (log(tailFloor) / log(echo.feedback)).rounded(.up) : 1
        return (repeats + 1) * echo.delaySec
    }

    /// Send curve from `from` (0...1) to the end of the overlap: outGain · send · sin(t·π/2). `points` =
    /// AutoMixSchedule.curvePoints.
    public static func echoSendCurve(_ echo: EchoOut, outGain: Double, from: Double, points: Int) -> [Float] {
        let n = max(2, points)
        let start = min(1, max(0, from))
        var curve = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = start + ((1 - start) * Double(i)) / Double(n - 1)
            curve[i] = Float(outGain * echo.send * sin((t * Double.pi) / 2))
        }
        return curve
    }
}

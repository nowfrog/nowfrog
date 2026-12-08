import Foundation

/// A slice of the outgoing track played by a separate source (SF `TrickShot`): starts `atSec` after the start of the
/// transition and plays `durationSec` (clock) reading `lenSec` of music from `fromSec`; `reverse` = backwards (from the
/// end of the slice toward its start); `rate` = speed in the slice's time (one point = constant); `envelope` = gain
/// (0...1) in the slice's time.
public struct TrickShot: Equatable, Sendable {
    public var atSec: Double
    public var durationSec: Double
    public var fromSec: Double
    public var lenSec: Double
    public var reverse: Bool
    public var rate: [AutoMixTricks.TimedValue]
    public var envelope: [AutoMixTricks.TimedValue]

    public init(atSec: Double, durationSec: Double, fromSec: Double, lenSec: Double, reverse: Bool,
                rate: [AutoMixTricks.TimedValue], envelope: [AutoMixTricks.TimedValue]) {
        self.atSec = atSec; self.durationSec = durationSec; self.fromSec = fromSec; self.lenSec = lenSec
        self.reverse = reverse; self.rate = rate; self.envelope = envelope
    }
}

/// Frequency of a filter (Hz) in the transition's time (SF `TimedHz`).
public struct TimedHz: Equatable, Sendable {
    public var atSec: Double
    public var hz: Double
    public init(atSec: Double, hz: Double) { self.atSec = atSec; self.hz = hz }
}

/// Score of a trick, in the transition's time (s from `outStartSec`) (SF `TrickScore`):
/// - `outGain`, `inGain`: gain curves (`points` points from 0 to `durationSec`, linear ramps);
/// - `outRate`: speed of the outgoing source (brakes); nil = unchanged;
/// - `outHp`, `outLp`: filter sweeps of the outgoing source (riser, dive); nil = at rest;
/// - `shots`: slices of the outgoing track played again (repeats, backspin), with `shotHp` on their bus.
public struct TrickScore: Equatable, Sendable {
    public var outGain: [Float]
    public var inGain: [Float]
    public var outRate: [AutoMixTricks.TimedValue]?
    public var outHp: [TimedHz]?
    public var outLp: [TimedHz]?
    public var shots: [TrickShot]
    public var shotHp: [TimedHz]?

    public init(outGain: [Float], inGain: [Float], outRate: [AutoMixTricks.TimedValue]? = nil, outHp: [TimedHz]? = nil,
                outLp: [TimedHz]? = nil, shots: [TrickShot] = [], shotHp: [TimedHz]? = nil) {
        self.outGain = outGain; self.inGain = inGain; self.outRate = outRate; self.outHp = outHp; self.outLp = outLp
        self.shots = shots; self.shotHp = shotHp
    }
}

/// DJ tricks (Full AutoMix, SF `tricks.ts`): when the beat-matched mix cannot be done the outgoing track leaves as a DJ
/// would (brake, tape stop, backspin, roll, stutter, loop build, cut, riser, dive). The planner picks the trick
/// (chooseTrick) and builds the crossfade; trickScore turns it into a score the engine plays with one code path.
public enum AutoMixTricks {
    /// A point (s from the start of the transition, or of the slice) with a value (SF `TimedValue`).
    public struct TimedValue: Equatable, Sendable {
        public var atSec: Double
        public var value: Double
        public init(atSec: Double, value: Double) { self.atSec = atSec; self.value = value }
    }

    /// Brake (s) and final speed (5%: already a hum; 0 is not accepted by every source).
    public static let brakeSec: Double = 1.6
    public static let tapeStopSec: Double = 0.6
    public static let brakeEndRate: Double = 0.05
    /// In the brake the outgoing track fades over the last part (fraction of the brake it falls from).
    public static let brakeFadeFrom: Double = 0.55
    /// Backspin: length (s), speed (backwards) from 1 to backspinTopRate.
    public static let backspinSec: Double = 1
    public static let backspinTopRate: Double = 3
    /// Music read backwards by the backspin (s): integral of the linear speed from 1 to backspinTopRate.
    public static let backspinAudioSec: Double = (backspinSec * (1 + backspinTopRate)) / 2
    /// Backspin: fades over the last seconds.
    public static let backspinFadeSec: Double = 0.25
    /// Repeats, in beats.
    public static let rollPatternBeats: [Double] = [1, 1, 1, 1, 0.5, 0.5, 0.5, 0.5] + Array(repeating: 0.25, count: 8)
    public static let stutterPatternBeats: [Double] = Array(repeating: 0.5, count: 4) + Array(repeating: 0.25, count: 8)
    public static let loopBuildPatternBeats: [Double] = [4, 4, 2, 2, 1, 1, 0.5, 0.5, 0.5, 0.5]
    /// Stutter: part of each repeat that sounds (the rest is silence).
    public static let stutterGate: Double = 0.6
    /// Length of the slice the stutter repeats, in beats (an eighth).
    public static let stutterSliceBeats: Double = 0.5
    /// High-pass on the repeats (Hz, final) per trick.
    public static let rollHpToHz: Double = 1500
    public static let stutterHpToHz: Double = 900
    public static let loopBuildHpToHz: Double = 3000
    public static let backspinHpToHz: Double = 800
    /// Riser high-pass and dive low-pass on the outgoing track (Hz, final).
    public static let riserHpToHz: Double = 2500
    public static let diveLpToHz: Double = 150
    /// Start of the high-pass sweeps (Hz): an inaudible cut.
    public static let trickSweepFromHz: Double = 20
    /// Length of riser and dive (s): AutoMix's brought into this range.
    public static let fadeTrickMinSec: Double = 4
    public static let fadeTrickMaxSec: Double = 8
    /// Cut: the outgoing track drops to 0 in this time (s), on the bar.
    public static let cutSec: Double = 0.03
    /// After `inAtSec` the new track is at full volume within these seconds.
    public static let slamSec: Double = 0.05
    /// Minimum reliability of the grids for tempo and beats (as for the echo).
    public static let trickMinConfidence: Double = 0.4
    /// Minimum attack and release of the repeats (s): no clicks.
    public static let shotEdgeSec: Double = 0.003
    /// Energy (0...1, energyStrength) from which an edge counts as "strong".
    public static let strongEdge: Double = 0.5
    /// Tricks that need the tempo of the outgoing track (beats, bars).
    public static let needsBeat: Set<DjTrickKind> = [.roll, .stutter, .loopBuild, .cut]

    private static let eps = 1e-9

    static func usable(_ g: BeatGrid?) -> BeatGrid? {
        guard let g, g.confidence >= trickMinConfidence, g.bpm.isFinite, g.bpm > 0, g.downbeatSec.isFinite else { return nil }
        return g
    }

    private static func sum(_ xs: [Double]) -> Double { xs.reduce(0, +) }

    /// Length of the trick up to the attack (s), with the beat `beatSec` of the outgoing track for the in-tempo ones.
    public static func trickLengthSec(_ kind: CutTrickKind, _ beatSec: Double) -> Double {
        switch kind {
        case .brake: brakeSec
        case .tapeStop: tapeStopSec
        case .backspin: backspinSec
        case .roll: sum(rollPatternBeats) * beatSec
        case .stutter: sum(stutterPatternBeats) * beatSec
        case .loopBuild: sum(loopBuildPatternBeats) * beatSec
        case .cut: cutSec
        }
    }

    /// The exits that suit the transition, best first, from how one track ends and the other starts. Without both
    /// analyses: only the echo.
    public static func trickPool(_ out: TrackAnalysis?, _ inc: TrackAnalysis?) -> [DjExit] {
        guard let out, let inc else { return [.echo] }
        if out.outroShape == .fade { return [.trick(.riser), .trick(.dive), .echo] }
        let outStrong = AutoMixPlanShared.energyStrength(out.outroEnergy) >= strongEdge
        let inStrong = AutoMixPlanShared.energyStrength(inc.introEnergy) >= strongEdge
        let beat = usable(out.rhythm?.outro) != nil
        if outStrong && inStrong {
            return beat ? [.trick(.cut), .trick(.roll), .trick(.stutter), .trick(.loopBuild), .trick(.backspin)]
                : [.trick(.backspin), .trick(.brake), .trick(.tapeStop)]
        }
        if outStrong {
            return beat ? [.trick(.brake), .trick(.roll), .trick(.loopBuild), .echo] : [.trick(.brake), .trick(.tapeStop), .echo]
        }
        return [.trick(.riser), .trick(.dive), .trick(.tapeStop), .echo]
    }

    /// Exit chosen among the suitable ones (trickPool), in turn from the lengths of the two tracks: the same pair always
    /// gives the same exit.
    public static func chooseTrick(_ out: TrackAnalysis?, _ inc: TrackAnalysis?, _ outLenSec: Double, _ inLenSec: Double) -> DjExit {
        let pool = trickPool(out, inc)
        let n: (Double) -> Double = { $0.isFinite ? abs($0.rounded(.down)) : 0 }
        let index = (n(outLenSec) + n(inLenSec)).truncatingRemainder(dividingBy: Double(pool.count))
        return pool[Int(index)]
    }

    /// Start of the trick in the outgoing track (s): the last bar start of the outro grid with the trick (`lenSec`)
    /// over by `outEndSec` and inside the grid; without a usable grid `outEndSec - lenSec`. Never before `minSec`: nil
    /// if it does not fit.
    public static func trickStartSec(_ grid: BeatGrid?, _ outEndSec: Double, _ lenSec: Double, _ minSec: Double) -> Double? {
        let latest = outEndSec - lenSec
        if !(latest >= minSec) { return nil }
        guard let grid = usable(grid) else { return latest }
        let bar = (Double(AutoMixBeats.beatsPerBar) * 60) / grid.bpm
        let k = ((latest - grid.downbeatSec) / bar + eps).rounded(.down)
        let start = grid.downbeatSec + k * bar
        if start < minSec || start < grid.fromSec - eps { return latest }
        return start
    }

    /// Entry point of the new track for an attack `inAtSec` from the start of the transition: with a usable intro grid
    /// the first downbeat >= startSec that can be reached (>= inAtSec, otherwise the next bar), moved back by `inAtSec`;
    /// without, startSec moved back (never below 0).
    public static func trickInOffsetSec(_ inc: TrackAnalysis, _ inAtSec: Double) -> Double {
        let start = inc.startSec.isFinite ? max(0, inc.startSec) : 0
        guard let grid = usable(inc.rhythm?.intro) else { return max(0, start - inAtSec) }
        let bar = (Double(AutoMixBeats.beatsPerBar) * 60) / grid.bpm
        var entry = grid.downbeatSec + ((start - grid.downbeatSec) / bar - eps).rounded(.up) * bar
        if entry < inAtSec { entry += ((inAtSec - entry) / bar - eps).rounded(.up) * bar }
        return max(0, entry - inAtSec)
    }

    /// Beat of the outgoing track (s), or nil without a usable outro grid.
    public static func outBeatSec(_ out: TrackAnalysis) -> Double? {
        usable(out.rhythm?.outro).map { 60 / $0.bpm }
    }

    /// The trick can be scheduled in a transition of `durationSec` starting at `outStartSec` of the outgoing track.
    public static func validTrick(_ trick: DjTrick, _ durationSec: Double, _ outStartSec: Double) -> Bool {
        guard case let .cut(kind, inAtSec, beatSec) = trick else { return true }
        if !inAtSec.isFinite || !(inAtSec > 0) || inAtSec + slamSec > durationSec + eps { return false }
        if !beatSec.isFinite || beatSec < 0 { return false }
        if needsBeat.contains(trick.kind) && !(beatSec > 0) { return false }
        if abs(trickLengthSec(kind, beatSec) - inAtSec) > 1e-6 { return false }
        if kind == .backspin && outStartSec < backspinAudioSec - eps { return false }
        return true
    }

    /// Sweep (Hz) from `fromHz` to `toHz` on a log scale, `points` points from `a` to `b`.
    public static func logSweep(_ a: Double, _ b: Double, _ fromHz: Double, _ toHz: Double, _ points: Int) -> [TimedHz] {
        let n = max(2, points)
        var pts: [TimedHz] = []
        pts.reserveCapacity(n)
        for i in 0..<n {
            let f = Double(i) / Double(n - 1)
            pts.append(TimedHz(atSec: a + (b - a) * f, hz: fromHz * pow(toHz / fromHz, f)))
        }
        pts[n - 1] = TimedHz(atSec: b, hz: toHz)
        return pts
    }

    /// Envelope of a repeat: attack `attackSec` (never below shotEdgeSec), sound for `onSec`, short release.
    private static func gate(_ durationSec: Double, _ attackSec: Double, _ onSec: Double) -> [TimedValue] {
        let on = min(max(onSec, 2 * shotEdgeSec), durationSec)
        let a = min(max(shotEdgeSec, attackSec), on / 2)
        let r = min(shotEdgeSec, on / 2)
        return [TimedValue(atSec: 0, value: 0), TimedValue(atSec: a, value: 1), TimedValue(atSec: on - r, value: 1),
                TimedValue(atSec: on, value: 0)]
    }

    /// In-tempo repeats from the same point `fromSec`: lengths `pattern` (beats), part played `gateFraction`.
    private static func repeats(_ pattern: [Double], _ beatSec: Double, _ fromSec: Double, _ firstAttackSec: Double,
                                _ sliceBeats: Double?, _ gateFraction: Double) -> [TrickShot] {
        var shots: [TrickShot] = []
        var at = 0.0
        for (i, beats) in pattern.enumerated() {
            let len = beats * beatSec
            let lenSec = sliceBeats.map { min(len, $0 * beatSec) } ?? len
            shots.append(TrickShot(atSec: at, durationSec: len, fromSec: fromSec, lenSec: lenSec, reverse: false,
                                   rate: [TimedValue(atSec: 0, value: 1)],
                                   envelope: gate(len, i == 0 ? firstAttackSec : shotEdgeSec, min(lenSec, len * gateFraction))))
            at += len
        }
        return shots
    }

    /// Curve of `points` points from 0 to `durationSec`.
    private static func curve(_ points: Int, _ durationSec: Double, _ f: (Double, Int) -> Double) -> [Float] {
        let n = max(2, points)
        var c = [Float](repeating: 0, count: n)
        for i in 0..<n { c[i] = Float(f((durationSec * Double(i)) / Double(n - 1), i)) }
        return c
    }

    /// Score of the trick for a transition (see TrickScore). `openHz` = low-pass fully open (Nyquist of the context);
    /// `points` = AutoMixSchedule.curvePoints.
    public static func trickScore(_ trick: DjTrick, outStartSec: Double, durationSec: Double, outGain: Double, inGain: Double,
                                  openHz: Double, points: Int) -> TrickScore {
        let step = durationSec / Double(max(2, points) - 1)
        switch trick {
        case let .fade(kind):
            // equal power, as the crossfade
            let angle: (Double) -> Double = { (min(1, $0 / durationSec) * Double.pi) / 2 }
            let sweep = logSweep(0, durationSec, kind == .riser ? trickSweepFromHz : openHz,
                                 kind == .riser ? riserHpToHz : diveLpToHz, points)
            return TrickScore(
                outGain: curve(points, durationSec) { t, _ in outGain * cos(angle(t)) },
                inGain: curve(points, durationSec) { t, i in i == points - 1 ? inGain : inGain * sin(angle(t)) },
                outHp: kind == .riser ? sweep : nil,
                outLp: kind == .dive ? sweep : nil)

        case let .cut(kind, inAtSec, beatSec):
            var inCurve = curve(points, durationSec) { t, _ in t >= inAtSec - eps ? inGain : 0 }
            inCurve[inCurve.count - 1] = Float(inGain)
            let base = TrickScore(outGain: curve(points, durationSec) { _, i in i == 0 ? outGain : 0 }, inGain: inCurve)
            var s = base
            switch kind {
            case .brake, .tapeStop:
                let fadeFrom = brakeFadeFrom * inAtSec
                s.outGain = curve(points, durationSec) { t, _ in
                    t <= fadeFrom ? outGain : t >= inAtSec ? 0 : outGain * (1 - (t - fadeFrom) / (inAtSec - fadeFrom))
                }
                s.outRate = [TimedValue(atSec: 0, value: 1), TimedValue(atSec: inAtSec, value: brakeEndRate)]
            case .cut:
                s.outGain = curve(points, durationSec) { t, _ in t <= 0 ? outGain : t >= inAtSec ? 0 : outGain * (1 - t / inAtSec) }
            case .backspin:
                s.shots = [TrickShot(
                    atSec: 0, durationSec: backspinSec, fromSec: outStartSec - backspinAudioSec, lenSec: backspinAudioSec,
                    reverse: true,
                    rate: [TimedValue(atSec: 0, value: 1), TimedValue(atSec: backspinSec, value: backspinTopRate)],
                    envelope: [TimedValue(atSec: 0, value: 0), TimedValue(atSec: max(shotEdgeSec, step), value: 1),
                               TimedValue(atSec: backspinSec - backspinFadeSec, value: 1), TimedValue(atSec: backspinSec, value: 0)])]
                s.shotHp = logSweep(0, backspinSec, trickSweepFromHz, backspinHpToHz, points)
            case .roll:
                s.shots = repeats(rollPatternBeats, beatSec, outStartSec, step, nil, 1)
                s.shotHp = logSweep(0, inAtSec, trickSweepFromHz, rollHpToHz, points)
            case .stutter:
                s.shots = repeats(stutterPatternBeats, beatSec, outStartSec, step, stutterSliceBeats, stutterGate)
                s.shotHp = logSweep(0, inAtSec, trickSweepFromHz, stutterHpToHz, points)
            case .loopBuild:
                s.shots = repeats(loopBuildPatternBeats, beatSec, outStartSec, step, nil, 1)
                s.shotHp = logSweep(0, inAtSec, trickSweepFromHz, loopBuildHpToHz, points)
            }
            return s
        }
    }
}

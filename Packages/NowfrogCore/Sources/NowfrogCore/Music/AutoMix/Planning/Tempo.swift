import Foundation

/// Speed `rate` at clock time `at`; between two points the speed varies linearly (SF `RatePoint`, tempo.ts).
public struct RatePoint: Equatable, Sendable {
    public var at: Double
    public var rate: Double
    public init(at: Double, rate: Double) { self.at = at; self.rate = rate }
}

/// A source that at `startAt` plays position `offsetSec` of the track, then moves at the speed of the points (in time
/// order) (SF `StretchModel`).
public struct StretchModel: Equatable, Sendable {
    public var startAt: Double
    public var offsetSec: Double
    public var points: [RatePoint]
    public init(startAt: Double, offsetSec: Double, points: [RatePoint]) {
        self.startAt = startAt; self.offsetSec = offsetSec; self.points = points
    }
}

/// Position of a variable-speed source (Full AutoMix, SF `tempo.ts`): the engine does not read the position from the
/// native cursor, it integrates the scheduled speed over the clock here (exact, trapezoids).
public enum AutoMixTempo {
    /// Delay (s) of the stretcher's output behind the read position.
    public static let stretchLagSec: Double = 0.08

    /// Speed at time t: piecewise linear, constant before the first point and after the last; 1 without points.
    public static func rateAt(_ points: [RatePoint], _ t: Double) -> Double {
        guard let first = points.first else { return 1 }
        if t <= first.at { return first.rate }
        for i in 1..<points.count {
            let a = points[i - 1]
            let b = points[i]
            if t < b.at { return b.at > a.at ? a.rate + ((b.rate - a.rate) * (t - a.at)) / (b.at - a.at) : b.rate }
        }
        return points[points.count - 1].rate
    }

    /// ∫ speed from `points[0].at` (or from 0 without points) to t: negative before the first point.
    private static func integralTo(_ points: [RatePoint], _ t: Double) -> Double {
        guard let first = points.first else { return t }
        if t <= first.at { return (t - first.at) * first.rate }
        var sum = 0.0
        for i in 1..<points.count {
            let a = points[i - 1]
            let b = points[i]
            if t <= b.at { return sum + ((a.rate + rateAt(points, t)) / 2) * (t - a.at) }
            sum += ((a.rate + b.rate) / 2) * (b.at - a.at)
        }
        let last = points[points.count - 1]
        return sum + (t - last.at) * last.rate
    }

    /// Seconds of track played between `from` and `to` (exact: trapezoids); negative if to < from.
    public static func integrateRate(_ points: [RatePoint], _ from: Double, _ to: Double) -> Double {
        if from == to { return 0 }
        return integralTo(points, to) - integralTo(points, from)
    }

    /// Position heard at time t: `offsetSec` until the start, then offset + ∫ speed.
    public static func heardPositionAt(_ m: StretchModel, _ t: Double) -> Double {
        t >= m.startAt ? m.offsetSec + integrateRate(m.points, m.startAt, t) : m.offsetSec
    }

    /// Time at which position `pos` is heard (inverse of heardPositionAt, speed > 0): `startAt` for a position already
    /// reached at the start; infinity if the final speed is not positive and the position is never reached.
    public static func timeAtPosition(_ m: StretchModel, _ pos: Double) -> Double {
        var rem = pos - m.offsetSec
        if !(rem > 0) { return m.startAt }
        let knots = [m.startAt] + m.points.map(\.at).filter { $0 > m.startAt }
        if knots.count > 1 {
            for i in 1..<knots.count {
                let a = knots[i - 1]
                let len = knots[i] - a
                let ra = rateAt(m.points, a)
                let rb = rateAt(m.points, knots[i])
                let area = ((ra + rb) / 2) * len
                if rem <= area {
                    // ra·x + s·x²/2 = rem with s = (rb - ra)/len; stable even for s ≈ 0
                    let s = (rb - ra) / len
                    return a + (2 * rem) / (ra + (max(0, ra * ra + 2 * s * rem)).squareRoot())
                }
                rem -= area
            }
        }
        let last = knots[knots.count - 1]
        let r = rateAt(m.points, last)
        return r > 0 ? last + rem / r : .infinity
    }

    /// Offset to pass to the source start: with the stretch (speed at the start ≠ 1) advanced by r · `lagSec`, so the
    /// stretcher's delay makes `offsetSec` heard at `startAt`; at speed 1 (direct path) `offsetSec`.
    public static func stretchSourceOffset(_ m: StretchModel, _ lagSec: Double) -> Double {
        let r = rateAt(m.points, m.startAt)
        return r != 1 ? m.offsetSec + r * lagSec : m.offsetSec
    }
}

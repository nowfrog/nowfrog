import Foundation

/// The automation of one Web Audio AudioParam as SF's engine uses it (setValueAtTime, linearRampToValueAtTime,
/// setValueCurveAtTime, cancelScheduledValues), evaluated at any clock time. The App engine keeps one per deck volume
/// and reads it on the audio clock, so the transition curves are the same numbers as SF's.
public struct ParamAutomation: Sendable, Equatable {
    private enum Kind: Equatable {
        case set
        case ramp
        case curve(values: [Float], duration: Double)
    }

    private struct Event: Equatable {
        let time: Double
        let value: Double
        let kind: Kind
    }

    /// Value with nothing scheduled.
    public let defaultValue: Double
    private var events: [Event] = []

    public init(_ defaultValue: Double) { self.defaultValue = defaultValue }

    private mutating func insert(_ e: Event) {
        // after the events at the same time or earlier (Web Audio keeps insertion order for equal times)
        let i = events.firstIndex { $0.time > e.time } ?? events.count
        events.insert(e, at: i)
    }

    /// setValueAtTime.
    public mutating func set(_ value: Double, at time: Double) { insert(Event(time: time, value: value, kind: .set)) }

    /// linearRampToValueAtTime: from the previous event (its end value and time) to `value` at `time`.
    public mutating func linearRamp(to value: Double, at time: Double) { insert(Event(time: time, value: value, kind: .ramp)) }

    /// setValueCurveAtTime: the points spread evenly over [from, to], linear between them; the last holds after.
    public mutating func curve(_ values: [Float], from: Double, to: Double) {
        guard let last = values.last else { return }
        insert(Event(time: from, value: Double(last), kind: .curve(values: values, duration: max(0, to - from))))
    }

    /// cancelScheduledValues: removes the events at `time` or later.
    public mutating func cancel(from time: Double) { events.removeAll { $0.time >= time } }

    /// SF `setParam`: everything cancelled, then from the current value to `value` with a linear ramp of `rampSec`
    /// (at once if 0).
    public mutating func rampFromCurrent(to value: Double, now: Double, rampSec: Double) {
        let from = self.value(at: now)
        events.removeAll()
        if rampSec > 0 {
            set(from, at: now)
            linearRamp(to: value, at: now + rampSec)
        } else {
            set(value, at: now)
        }
    }

    /// End time and value of an event (a curve ends after its duration).
    private static func end(_ e: Event) -> (time: Double, value: Double) {
        if case let .curve(_, duration) = e.kind { return (e.time + duration, e.value) }
        return (e.time, e.value)
    }

    /// When the last event is over (after it the value no longer changes); -inf with nothing scheduled.
    public var endTime: Double { events.map { Self.end($0).time }.max() ?? -.infinity }

    public func value(at t: Double) -> Double {
        var prevEnd: (time: Double, value: Double) = (0, defaultValue)
        var current = defaultValue
        for e in events {
            switch e.kind {
            case .set:
                if t < e.time { return current }
                current = e.value
            case .ramp:
                if t < e.time {
                    // inside the ramp (it started at the end of the previous event)
                    if t < prevEnd.time { return current }
                    let span = e.time - prevEnd.time
                    guard span > 0 else { return current }
                    return prevEnd.value + (e.value - prevEnd.value) * (t - prevEnd.time) / span
                }
                current = e.value
            case let .curve(values, duration):
                if t < e.time { return current }
                if t < e.time + duration && values.count > 1 {
                    let x = (t - e.time) / duration * Double(values.count - 1)
                    let i = min(values.count - 2, Int(x.rounded(.down)))
                    let f = x - Double(i)
                    return Double(values[i]) + (Double(values[i + 1]) - Double(values[i])) * f
                }
                current = e.value
            }
            prevEnd = Self.end(e)
        }
        return current
    }
}

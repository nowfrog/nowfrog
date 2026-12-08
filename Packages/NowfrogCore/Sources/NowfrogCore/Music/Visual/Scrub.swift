/// Now Playing scrubber (SF `player.tsx` Scrubber): 5 pt bar without a thumb, 10 pt and 3 % wider under the finger,
/// dragged from anywhere (relative), rubber band beyond the edges; after release the shown value is held until the
/// engine has caught up (700 ms after the last seek finishes); 1 s ticks animate, larger jumps snap.
public enum Scrub {
    public static let restHeight = 5.0
    public static let activeHeight = 10.0
    public static let stretch = 0.03
    public static let maxOvershoot = 0.05
    public static let settleMs = 700
    public static let voiceOverStepSec = 10.0
    /// Largest step (s) that animates linearly between ticks.
    public static let maxSmoothStep = 1.5

    /// Elastic stretch beyond an edge (signed fraction of the width), growing ever less up to `maxOvershoot`.
    public static func rubberBand(_ over: Double) -> Double {
        if over == 0 { return 0 }
        return (over > 0 ? 1 : -1) * maxOvershoot * (1 - 1 / (abs(over) * 4 + 1))
    }

    /// Finger moved by `translationX` since the drag started at `start`: the new fraction (clamped) and overshoot.
    public static func drag(start: Double, translationX: Double, width: Double) -> (fraction: Double, overshoot: Double) {
        guard width > 0 else { return (start, 0) }
        let raw = start + translationX / width
        let f = min(1, max(0, raw))
        return (f, rubberBand(raw - f))
    }

    /// Bar geometry for touch progress `thick` (0 rest … 1 finger down) and `overshoot`: the stretch grows from the
    /// side of the edge passed (scale from the centre + half shift).
    public static func track(thick k: Double, overshoot ov: Double, width: Double)
        -> (height: Double, translateX: Double, scaleX: Double, fillOpacity: Double) {
        (restHeight + (activeHeight - restHeight) * k, ov * width / 2, 1 + stretch * k + abs(ov), 0.75 + 0.25 * k)
    }

    /// Ticks from the player animate linearly only while playing, untouched, for small forward steps.
    public static func animatesTick(from: Double, to: Double, playing: Bool, interacting: Bool) -> Bool {
        let delta = to - from
        return playing && !interacting && delta > 0 && delta <= maxSmoothStep
    }

    public static func voiceOverTarget(shown: Double, step: Int, duration: Double) -> Double {
        min(max(min(max(shown, 0), duration) + Double(step) * voiceOverStepSec, 0), duration)
    }

    /// Drag and hold values of the scrubber (seconds).
    public struct State: Equatable, Sendable {
        public var drag: Double?
        public private(set) var hold: Double?
        private var seq = 0
        public init() {}

        public func shown(position: Double) -> Double { drag ?? hold ?? position }
        public var interacting: Bool { drag != nil || hold != nil }

        /// Starts a seek: the bar holds `target`; returns the sequence number of this seek.
        public mutating func seek(to target: Double) -> Int {
            seq += 1
            hold = target
            return seq
        }

        /// A seek finished: true if it is the latest one (then clear the hold after `settleMs`).
        public func release(seq n: Int) -> Bool { n == seq }

        /// Clears the hold if no newer seek started.
        public mutating func clearHold(seq n: Int) { if n == seq { hold = nil } }
    }
}

import Foundation

/// Scheduling of a transition on the audio clock (SF `schedule.ts`). Pure logic: the engine applies the times and
/// curves computed here. A transition is described in the outgoing track's time (seconds of its buffer).
public enum AutoMixSchedule {
    /// Late plan: if less than this is left of the transition, it is dropped (normal end of the track).
    public static let minLateTransitionSec: Double = 0.5
    /// Points of the equal-power curves (linear ramps between points).
    public static let curvePoints = 64
    /// Lead (s) with which the engine starts a source on the clock (start(now + lead)).
    public static let startLeadSec: Double = 0.05
}

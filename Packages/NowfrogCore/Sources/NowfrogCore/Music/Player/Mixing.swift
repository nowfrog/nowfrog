import Foundation

/// Event of a scheduled transition (SF `TransitionEvent`): `start` = the transition begins (the new track can be
/// heard), `mid` = the new track becomes the current one, `done` = the transition is over (the old track is silent).
/// Always in this order and each at most once per transition. `transitionId` is the id the controller gave
/// `scheduleTransition`: the events reach it through a queue, so one from a transition already cancelled or replaced
/// (even toward the same track) is recognised and dropped.
public struct TransitionEvent: Equatable, Sendable {
    public enum Kind: String, Sendable { case start, mid, done }
    public let type: Kind
    public let nextId: String
    public let transitionId: Int?
    public init(_ type: Kind, nextId: String, transitionId: Int? = nil) {
        self.type = type; self.nextId = nextId; self.transitionId = transitionId
    }
}

/// An audio output that keeps two tracks and mixes between them (SF engine.ts: load/isLoaded/release,
/// scheduleTransition, cancelTransition, setTrackGain). The App's AudioEngine implements it; without it the controller
/// plays one track at a time as before.
///
/// - `load(track)` makes `track` the current one, stopped at 0; a preloaded track is promoted without a new download.
/// - `preload(track)` loads the next track without touching the current one.
/// - `scheduleTransition` arms a plan from the current track to the preloaded `nextId`; false = nothing scheduled.
///   Events arrive through the app (ordered with the ended events) and reach `PlayerController.transitionEvent`.
/// - `cancelTransition`: before `mid` the current track stays (no event); after `mid` the transition is closed on the
///   new track with `done`.
public protocol MixingOutput: AudioOutput {
    func preload(_ track: Track) async throws
    func isLoaded(_ trackId: String) async -> Bool
    /// Decoded duration of a loaded track; nil if not loaded.
    func durationOf(_ trackId: String) async -> Double?
    /// Frees a track (a transition that uses it is cancelled or finished, see SF release).
    func release(_ trackId: String) async
    /// Steady gain of the current track (during a transition the plan's ramps rule; it applies if it is cancelled).
    func setTrackGain(_ gain: Double) async
    /// `id` comes back on the transition's events (TransitionEvent.transitionId).
    func scheduleTransition(id: Int, nextId: String, plan: TransitionPlan) async -> Bool
    func cancelTransition(restoreGain: Bool) async
}

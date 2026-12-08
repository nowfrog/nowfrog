import Foundation

// Types of a transition plan (SF `src/core/automix/plan.ts` TransitionPlan, echo.ts EchoOut, tricks.ts DjTrick,
// djPlan.ts DjReject, mixPlan.ts MixInfo/MixReason, styles.ts MixStyleId). The planners and the schedulers that produce
// and read them live in the AutoMix* namespaces next to this file.

/// Echo of the outgoing track in a Full AutoMix crossfade (SF `EchoOut`).
public struct EchoOut: Equatable, Sendable, Codable {
    /// Delay between two repeats (s).
    public var delaySec: Double
    /// Feedback gain (0...echoMaxFeedback): each repeat is this fraction of the previous one.
    public var feedback: Double
    /// Peak send level, relative to the outgoing gain (outGain).
    public var send: Double

    public init(delaySec: Double, feedback: Double, send: Double) {
        self.delaySec = delaySec; self.feedback = feedback; self.send = send
    }
}

/// Tricks that cut the outgoing track (SF `CutTrickKind`).
public enum CutTrickKind: String, Sendable, Codable, CaseIterable { case brake, tapeStop, backspin, roll, stutter, loopBuild, cut }
/// Tricks that stay a crossfade, with the echo (SF `FadeTrickKind`).
public enum FadeTrickKind: String, Sendable, Codable, CaseIterable { case riser, dive }

/// Any trick kind (SF `DjTrickKind`).
public enum DjTrickKind: String, Sendable, Codable, CaseIterable {
    case brake, tapeStop, backspin, roll, stutter, loopBuild, cut, riser, dive
}

/// Trick of a Full AutoMix crossfade (SF `DjTrick` = CutTrick | FadeTrick).
public enum DjTrick: Equatable, Sendable {
    /// `inAtSec`: attack of the new track (s from the start of the transition), the trick's length. `beatSec`: one beat
    /// of the outgoing track (s); 0 if the trick does not use it.
    case cut(kind: CutTrickKind, inAtSec: Double, beatSec: Double)
    case fade(kind: FadeTrickKind)

    public var kind: DjTrickKind {
        switch self {
        case let .cut(kind, _, _): DjTrickKind(rawValue: kind.rawValue)!
        case let .fade(kind): DjTrickKind(rawValue: kind.rawValue)!
        }
    }

    /// SF `isFadeTrick`: riser or dive.
    public var isFade: Bool { if case .fade = self { true } else { false } }
}

/// A trick or the plain echo, chosen for a transition (SF `DjExit`).
public enum DjExit: Equatable, Sendable {
    case trick(DjTrickKind)
    case echo
}

/// Why the beat-matched DJ mix is not done (SF `DjReject`).
public enum DjReject: Equatable, Sendable {
    case analysis
    case beat
    case tempo(outBpm: Double, inBpm: Double)
    case fit
}

/// Mix styles of the smart planner (SF `MixStyleId`).
public enum MixStyleId: String, Sendable, Codable, CaseIterable {
    case beatmatch, beatmatchShort, riser, dive, echo, crossfade, cut, roll, stutter, loopBuild, brake, tapeStop, backspin
}

/// Why of a v3 plan, shown in the Queue (SF `MixReason`).
public enum MixReason: Equatable, Sendable {
    public enum EntrySection: String, Sendable { case verse, chorus, `break` }
    case entry(EntrySection)
    case introSkip
    case keyMatch
    case keyClash
    case beatUnsure
    case safeFallback
}

/// Chosen style, score and why (the `mix` field of v3 plans, SF `MixInfo`).
public struct MixInfo: Equatable, Sendable {
    public var style: MixStyleId
    public var score: Double
    public var reason: MixReason?

    public init(style: MixStyleId, score: Double, reason: MixReason? = nil) {
        self.style = style; self.score = score; self.reason = reason
    }
}

/// Why of the next transition for the Queue (SF `TransitionReason` = DjReject | MixReason).
public enum TransitionReason: Equatable, Sendable {
    case dj(DjReject)
    case mix(MixReason)
}

/// Gapless plan: the new track starts exactly at the end of the current buffer.
public struct GaplessPlan: Equatable, Sendable {
    public var outGain: Double
    public var inGain: Double
    public init(outGain: Double, inGain: Double) { self.outGain = outGain; self.inGain = inGain }
}

/// Crossfade plan (SF `CrossfadePlan`).
public struct CrossfadePlan: Equatable, Sendable {
    /// Time (s) of the current track where the transition starts.
    public var outStartSec: Double
    public var durationSec: Double
    /// Point (s) the new track starts from.
    public var inOffsetSec: Double
    /// Linear loudness-levelling gains (1 = unchanged).
    public var outGain: Double
    public var inGain: Double
    /// Full AutoMix without a beat-matched mix only: the outgoing track leaves with the echo.
    public var echo: EchoOut?
    /// Full AutoMix without a beat-matched mix only: brake, beat roll or filter riser (tricks).
    public var trick: DjTrick?
    /// Full AutoMix without a beat-matched mix only: why the beat-matched mix is not done (for the Queue).
    public var djReason: DjReject?
    /// v3 plan only (Safe/Full AutoMix): chosen style, score and why (for the Queue).
    public var mix: MixInfo?

    public init(outStartSec: Double, durationSec: Double, inOffsetSec: Double, outGain: Double, inGain: Double,
                echo: EchoOut? = nil, trick: DjTrick? = nil, djReason: DjReject? = nil, mix: MixInfo? = nil) {
        self.outStartSec = outStartSec; self.durationSec = durationSec; self.inOffsetSec = inOffsetSec
        self.outGain = outGain; self.inGain = inGain; self.echo = echo; self.trick = trick; self.djReason = djReason; self.mix = mix
    }
}

/// Beat-matched DJ plan (SF `DjTransitionPlan`, djPlan.ts): overlapping bars, incoming speed adapted, bass swapped.
public struct DjTransitionPlan: Equatable, Sendable {
    /// Time (s) of the outgoing track where the transition starts: a phrase start.
    public var outStartSec: Double
    /// Overlap length (s), in outgoing time: `bars` of its bars.
    public var durationSec: Double
    /// Position (s) of the incoming track heard at `outStartSec`: a downbeat.
    public var inOffsetSec: Double
    /// Speed of the incoming track during the overlap (1 = unchanged).
    public var rate: Double
    /// Outgoing beats per incoming beat: 0.5, 1 or 2.
    public var beatRatio: Double
    /// Bars of the outgoing track (one of djBars).
    public var bars: Int
    /// Ramp from `rate` to 1 after the overlap (s of clock); 0 if `rate` is 1.
    public var returnSec: Double
    /// Start of the bass swap (s from `outStartSec`, on a bar boundary) and its length (s).
    public var bassSwapAtSec: Double
    public var bassSwapSec: Double
    /// Linear loudness-levelling gains, as in the crossfade.
    public var outGain: Double
    public var inGain: Double
    /// Analysis peaks, before the gain: the headroom on the sum of both sources.
    public var outPeak: Double
    public var inPeak: Double
    /// v3 plan only (Safe/Full AutoMix): chosen style, score and why (for the Queue).
    public var mix: MixInfo?

    public init(outStartSec: Double, durationSec: Double, inOffsetSec: Double, rate: Double, beatRatio: Double, bars: Int,
                returnSec: Double, bassSwapAtSec: Double, bassSwapSec: Double, outGain: Double, inGain: Double,
                outPeak: Double, inPeak: Double, mix: MixInfo? = nil) {
        self.outStartSec = outStartSec; self.durationSec = durationSec; self.inOffsetSec = inOffsetSec; self.rate = rate
        self.beatRatio = beatRatio; self.bars = bars; self.returnSec = returnSec; self.bassSwapAtSec = bassSwapAtSec
        self.bassSwapSec = bassSwapSec; self.outGain = outGain; self.inGain = inGain; self.outPeak = outPeak
        self.inPeak = inPeak; self.mix = mix
    }
}

/// A transition plan (SF `TransitionPlan`). `.none` = no transition; the others are SF's `ScheduledPlan`.
public enum TransitionPlan: Equatable, Sendable {
    case none
    case gapless(GaplessPlan)
    case crossfade(CrossfadePlan)
    case dj(DjTransitionPlan)

    public var outGain: Double {
        switch self {
        case .none: 1
        case let .gapless(p): p.outGain
        case let .crossfade(p): p.outGain
        case let .dj(p): p.outGain
        }
    }

    public var inGain: Double {
        switch self {
        case .none: 1
        case let .gapless(p): p.inGain
        case let .crossfade(p): p.inGain
        case let .dj(p): p.inGain
        }
    }

    /// The `mix` of a v3 plan.
    public var mix: MixInfo? {
        switch self {
        case let .crossfade(p): p.mix
        case let .dj(p): p.mix
        default: nil
        }
    }
}

/// Kind of the next transition, for the Queue (SF `UpcomingTransition`): 'dj', 'djShort' (beatmatchShort), 'echo', a
/// trick, 'crossfade', 'gapless', 'preparing'.
public enum UpcomingTransition: Equatable, Sendable {
    case dj, djShort, echo, crossfade, gapless, preparing
    case trick(DjTrickKind)

    /// SF `upcomingKindOf`: the kind of a plan; nil without a transition.
    public static func of(_ plan: TransitionPlan) -> UpcomingTransition? {
        switch plan {
        case let .dj(p): p.mix?.style == .beatmatchShort ? .djShort : .dj
        case let .crossfade(p): p.trick.map { .trick($0.kind) } ?? (p.echo != nil ? .echo : .crossfade)
        case .gapless: .gapless
        case .none: nil
        }
    }
}

/// Recently used styles and the transition counter (SF `MixMemory`, variety.ts).
public struct MixMemory: Equatable, Sendable {
    /// Transitions done so far.
    public var count: Int
    /// Styles used, most recent first.
    public var recent: [MixStyleId]

    public init(count: Int, recent: [MixStyleId]) { self.count = count; self.recent = recent }

    /// SF `EMPTY_MIX_MEMORY`.
    public static let empty = MixMemory(count: 0, recent: [])
}

/// One track as the planner sees it (SF `PlanTrack`).
public struct PlanTrack: Equatable, Sendable {
    /// Buffer length (s); 0 or non-finite = unknown.
    public var durationSec: Double
    /// Analysis of the track; nil = not analysed yet.
    public var analysis: TrackAnalysis?
    public var albumId: String?

    public init(durationSec: Double, analysis: TrackAnalysis? = nil, albumId: String? = nil) {
        self.durationSec = durationSec; self.analysis = analysis; self.albumId = albumId
    }
}

/// Queue context as the planner sees it (SF `PlanContext`).
public struct PlanContext: Equatable, Sendable {
    /// Type of the queue context (ContextType raw value, 'queue' or 'none').
    public var type: String
    /// Context id (PlayContext.id); for an album the album id.
    public var albumId: String?
    public var shuffle: Bool
    public var repeatMode: RepeatMode

    public init(type: String, albumId: String? = nil, shuffle: Bool, repeatMode: RepeatMode) {
        self.type = type; self.albumId = albumId; self.shuffle = shuffle; self.repeatMode = repeatMode
    }
}

/// Input of the planner (SF `PlanInput`).
public struct PlanInput: Equatable, Sendable {
    public var mode: TransitionMode
    /// Crossfade length chosen with the slider (s).
    public var fadeSec: Double
    public var current: PlanTrack
    /// Next track, already loaded; nil if there is none or it is not loaded yet.
    public var next: PlanTrack?
    public var context: PlanContext
    /// Gain of the first track of the run in an album played in order (kept by the caller).
    public var albumRunGain: Double?
    /// Gain already applied to the current track: when present it is always `outGain`.
    public var currentGain: Double?
    /// The next track starts the queue again (Repeat All): never gapless, not even in an album.
    public var wrapsAround: Bool
    /// DJ and v3 plans: the transition does not start before this position (s) of the current track.
    public var notBeforeSec: Double?
    /// v3 plan: the next track comes from upNext (Play Next / Add to Queue): it enters from the start.
    public var nextFromUpNext: Bool
    /// v3 plan: recently used styles; nil = none.
    public var mixMemory: MixMemory?
    /// v3 plan: stable seed of the transition (transitionSeed); nil = 0.
    public var seed: UInt32?

    public init(mode: TransitionMode, fadeSec: Double, current: PlanTrack, next: PlanTrack?, context: PlanContext,
                albumRunGain: Double? = nil, currentGain: Double? = nil, wrapsAround: Bool = false, notBeforeSec: Double? = nil,
                nextFromUpNext: Bool = false, mixMemory: MixMemory? = nil, seed: UInt32? = nil) {
        self.mode = mode; self.fadeSec = fadeSec; self.current = current; self.next = next; self.context = context
        self.albumRunGain = albumRunGain; self.currentGain = currentGain; self.wrapsAround = wrapsAround
        self.notBeforeSec = notBeforeSec; self.nextFromUpNext = nextFromUpNext; self.mixMemory = mixMemory; self.seed = seed
    }
}

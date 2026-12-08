import Foundation

// Wrapped stories machine, pure (SF `core/stats/stories.ts`): time progress, left and right taps, pause while holding or
// with the app in the background, quiz waiting for the answer. The UI sends `tick` at intervals (only with the app
// active) and draws the bars with `progressOf`.

public struct StoryState: Equatable, Sendable {
    public var index: Int
    public var elapsedMs: Double
    public var paused: Bool
    /// The quiz has been answered (stays true also going back: the question is not repeated).
    public var answered: Bool
    public init(index: Int = 0, elapsedMs: Double = 0, paused: Bool = false, answered: Bool = false) {
        self.index = index; self.elapsedMs = elapsedMs; self.paused = paused; self.answered = answered
    }
}

public enum StorySide: String, Sendable { case left, right }

public enum StoryAction: Equatable, Sendable {
    case tick(dt: Double)
    case press
    case release(heldMs: Double, side: StorySide)
    case answer
    case pause
    case resume
}

public enum Stories {
    /// Duration of a card.
    public static let cardMs = 6000.0
    /// Beyond this press the release is not a tap: it was a pause.
    public static let holdMs = 250.0
    /// After the quiz answer, time to see the solution before the next card.
    public static let quizRevealMs = 3000.0

    public static func initialStory() -> StoryState { StoryState() }

    /// Duration of the card; the unanswered quiz never expires (infinity).
    static func durationOf(_ kind: WrappedCardKind?, _ answered: Bool) -> Double {
        if kind == .quiz { return answered ? quizRevealMs : .infinity }
        return cardMs
    }

    /// Card `index` (within bounds) from its start.
    private static func goTo(_ s: StoryState, _ index: Int) -> StoryState {
        var out = s
        out.index = index
        out.elapsedMs = 0
        return out
    }

    public static func storyReducer(_ s: StoryState, _ a: StoryAction, cards: [WrappedCardKind]) -> StoryState {
        if cards.isEmpty { return s }
        let last = cards.count - 1
        // cards changed under the story: the index stays valid
        var state = s
        if s.index > last || s.index < 0 { state.index = min(max(s.index, 0), last) }
        let kind = cards[state.index]
        switch a {
        case .tick(let dt):
            if state.paused || !(dt > 0) || !dt.isFinite { return state }
            let duration = durationOf(kind, state.answered)
            if duration == .infinity { return state } // the quiz waits for the answer
            let elapsed = state.elapsedMs + dt
            if elapsed < duration {
                state.elapsedMs = elapsed
                return state
            }
            if state.index < last { return goTo(state, state.index + 1) }
            state.elapsedMs = duration
            return state
        case .press, .pause:
            state.paused = true
            return state
        case .resume:
            state.paused = false
            return state
        case .release(let heldMs, let side):
            var resumed = state
            resumed.paused = false
            if heldMs >= holdMs { return resumed } // it was a pause: no navigation
            if side == .left { return goTo(resumed, max(0, state.index - 1)) }
            return state.index < last ? goTo(resumed, state.index + 1) : resumed
        case .answer:
            if kind != .quiz || state.answered { return state }
            state.answered = true
            state.elapsedMs = 0
            return state
        }
    }

    /// Progress of the current card, 0...1 (unanswered quiz: 0).
    public static func progressOf(_ s: StoryState, _ kind: WrappedCardKind) -> Double {
        let duration = durationOf(kind, s.answered)
        if duration == .infinity { return 0 }
        return min(1, max(0, s.elapsedMs / duration))
    }

    /// The story is over: last card with full progress (no cards: over).
    public static func isFinished(_ s: StoryState, cards: [WrappedCardKind]) -> Bool {
        guard let lastKind = cards.last else { return true }
        return s.index >= cards.count - 1 && progressOf(s, lastKind) >= 1
    }
}

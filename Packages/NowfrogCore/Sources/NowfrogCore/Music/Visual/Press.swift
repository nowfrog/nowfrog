/// Spring press feedback (SF `core/visual/press.ts`).
public enum Press {
    /// Covers, tiles and buttons.
    public static let scale = 0.96
    /// Full-width rows (at 0.96 a 390 pt row would pull its edges in by almost 8 pt).
    public static let rowScale = 0.98
    /// Content inside a glass button in a GlassContainer: always shrinks; the glass never scales.
    public static let glassContentScale = 0.92

    /// `to`, or 1 with fade transitions; invalid values (not finite, zero, negative) give 1.
    public static func pressedScale(_ transitions: Transitions, _ to: Double) -> Double {
        if transitions == .fade { return 1 }
        guard to.isFinite, to > 0 else { return 1 }
        return to
    }

    /// Interactive glass answers the touch itself (no scale fighting it); static glass gets the spring.
    public static func glassPressScale(_ glassInteractive: Bool) -> Double { glassInteractive ? 1 : scale }
}

/// Swiping the big cover to change track (SF `core/visual/coverSwipe.ts`).
public enum CoverSwipe {
    public static let fraction = 0.25
    public static let velocity = 600.0

    /// 1 = next, −1 = previous, 0 = back to centre. A flick counts in its direction unless it goes against the
    /// translation (the finger going back cancels); otherwise the translation beyond `fraction` of the width.
    public static func direction(translationX: Double, velocityX: Double, width: Double) -> Int {
        if abs(velocityX) > velocity {
            if translationX != 0 && (velocityX < 0) != (translationX < 0) { return 0 }
            return velocityX < 0 ? 1 : -1
        }
        if abs(translationX) > width * fraction { return translationX < 0 ? 1 : -1 }
        return 0
    }
}

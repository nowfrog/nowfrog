/// Cover pages and the artist header (SF `core/visual/coverHero.ts`, `parallax.ts`). `scrolled` is the scroll beyond
/// rest: positive scrolling up, negative pulling down.
public enum CoverHero {
    /// Text overlapping the bottom of the cover (pt).
    public static let textOverlap = 120.0
    /// Band gradient above the title, and solid part below where it ends.
    public static let fadeAbove = 72.0
    public static let fadeSolid = 96.0
    public static let blurRadius = 18.0
    public static let maxDim = 0.3
    /// Fade range (pt) of ⤨ and ▶ in the top bar.
    public static let topBarFadeRange = 24.0
    public static let topBarFade = 20.0
    public static let smallPx = 180
    public static let topScrimAlpha = 0.25
    public static let topScrimBelow = 20.0
    public static let fadeTitleAlpha = 0.8
    public static let fullCoverBelowTitle = 150.0
    public static let fullCoverFadeBand = 240.0
    public static let headerParallax = 0.5

    public struct Motion: Equatable, Sendable { public var translateY: Double; public var scale: Double }
    static let identity = Motion(translateY: 0, scale: 1)

    /// Cover transform (centre origin, content coordinates): scrolling up it stays still on screen; pulling down with
    /// `elastic` it grows with the top edge fixed on screen; without (fade transitions) it moves with the content.
    public static func motion(scrolled: Double, height: Double, elastic: Bool) -> Motion {
        guard scrolled.isFinite, height.isFinite, height > 0 else { return identity }
        if scrolled >= 0 { return Motion(translateY: scrolled, scale: 1) }
        if !elastic { return identity }
        let pull = -scrolled
        return Motion(translateY: -pull / 2, scale: (height + pull) / height)
    }

    /// Opacity of the blurred copy and of the black veil, growing over `range` pt.
    public static func scrollEffects(scrolled: Double, range: Double) -> (blur: Double, dim: Double) {
        guard scrolled.isFinite, range.isFinite, range > 0, scrolled > 0 else { return (0, 0) }
        let p = min(1, scrolled / range)
        return (p, p * maxDim)
    }

    /// ⤨ and ▶ in the top bar: fade over the last `range` pt before the header buttons reach the bar.
    public static func topBarProgress(scrolled: Double, buttonsBottom: Double, range: Double) -> Double {
        guard scrolled.isFinite, buttonsBottom.isFinite, range.isFinite, range > 0 else { return 0 }
        return min(1, max(0, (scrolled - (buttonsBottom - range)) / range))
    }

    /// Top bar background: from the title passing under the bar to the buttons passing under it.
    public static func topBarBackgroundProgress(scrolled: Double, titleTop: Double, buttonsBottom: Double) -> Double {
        guard scrolled.isFinite, titleTop.isFinite, buttonsBottom.isFinite else { return 0 }
        if buttonsBottom <= titleTop { return scrolled >= buttonsBottom ? 1 : 0 }
        return min(1, max(0, (scrolled - titleTop) / (buttonsBottom - titleTop)))
    }

    /// Transparent space at the top of the list: cover minus top inset minus the part under the texts.
    public static func spacerHeight(coverSize: Double, top: Double) -> Double {
        max(0, (coverSize - top - textOverlap).rounded(.toNearestOrAwayFromZero))
    }

    /// Band gradient stops (alpha, location): steep to `fadeTitleAlpha` where the title starts, then to solid.
    public static func fadeStops() -> [(alpha: Double, location: Double)] {
        let title = fadeAbove / (fadeAbove + fadeSolid)
        return [(0, 0), (0.15, title * 0.35), (0.5, title * 0.7), (fadeTitleAlpha, title), (0.95, title + (1 - title) * 0.5), (1, 1)]
    }

    public struct FullCover: Equatable, Sendable { public var side, fadeBottom, fadeTop: Double }

    /// Full-cover Now Playing: the cover reaches 150 pt below the title top (wider than the screen if needed) and
    /// fades into the page colour over 240 pt, solid one point below the cover's edge.
    public static func fullCoverGeometry(screenWidth: Double, titleTop: Double) -> FullCover {
        let w = screenWidth.isFinite && screenWidth > 0 ? screenWidth : 0
        let reach = titleTop.isFinite && titleTop > 0 ? titleTop + fullCoverBelowTitle : w
        let side = max(w, reach.rounded(.toNearestOrAwayFromZero))
        return FullCover(side: side, fadeBottom: side + 1, fadeTop: side + 1 - fullCoverFadeBand)
    }

    /// Artist header: scrolling up it moves at half speed (none without parallax); pulling down it grows with the top
    /// edge fixed on screen.
    public static func headerMotion(scrolled: Double, height: Double, parallax: Bool) -> Motion {
        guard scrolled.isFinite, height.isFinite, height > 0 else { return identity }
        if scrolled >= 0 { return Motion(translateY: parallax ? scrolled * headerParallax : 0, scale: 1) }
        let pull = -scrolled
        return Motion(translateY: -pull / 2, scale: (height + pull) / height)
    }
}

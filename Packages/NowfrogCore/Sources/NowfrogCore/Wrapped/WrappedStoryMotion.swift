import Foundation

/// The Wrapped story player's motion, pure: which pages stay rendered with their paintings decoded, how a touch is
/// read (tap, hold, swipe between pages, pull down to close), when a released swipe commits, and the geometry of the
/// Instagram-style cube between pages. The app draws it; the story machine (`Stories`) keeps the time.
public enum WrappedStoryMotion {
    /// Points a finger moves before a touch stops being a tap or a hold.
    public static let slop = 10.0
    /// The share of the width a swipe must end past (where it was released, or where its speed would carry it) to
    /// turn the page.
    public static let pageCommit = 0.25
    /// Past the first or the last page the drag only stretches by this much.
    public static let edgeResistance = 1.0 / 3.0
    /// The share of the height a pull down must end past to close.
    public static let dismissCommit = 0.18
    /// How far down a pull reaches full progress (the card at its smallest).
    public static let dismissRange = 0.5
    /// The darkest a turning face gets, edge on.
    public static let maxShade = 0.5

    // MARK: Pages kept ready

    /// The pages kept rendered and decoded: the current one, then the next, then the previous.
    public static func preload(index: Int, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let i = min(max(index, 0), count - 1)
        return [i, i + 1, i - 1].filter { $0 >= 0 && $0 < count }
    }

    // MARK: Taps

    /// The left third goes back, the rest forward.
    public static func tapSide(x: Double, width: Double) -> StorySide {
        guard width > 0 else { return .right }
        return x < width / 3 ? .left : .right
    }

    // MARK: Reading a touch

    public enum Axis: Equatable, Sendable {
        /// Between pages.
        case horizontal
        /// Pull down to close.
        case down
        case up
    }

    /// What a moving touch has become; nil while it is still within the slop (a tap or a hold). A diagonal counts as
    /// vertical.
    public static func axis(dx: Double, dy: Double) -> Axis? {
        guard max(abs(dx), abs(dy)) > slop else { return nil }
        if abs(dx) > abs(dy) { return .horizontal }
        return dy > 0 ? .down : .up
    }

    // MARK: Swiping between pages

    /// Where a horizontal drag of `dx` puts the pages (negative towards the next page): it follows the finger, and
    /// only stretches where there is no page to go to.
    public static func pageOffset(dx: Double, index: Int, count: Int) -> Double {
        let canNext = index < count - 1, canPrevious = index > 0
        if dx < 0 && !canNext { return dx * edgeResistance }
        if dx > 0 && !canPrevious { return dx * edgeResistance }
        return dx
    }

    /// A released swipe: `.right` turns to the next page, `.left` to the previous one, nil snaps back. It turns when
    /// the predicted end (where the finger's speed would carry it) is past a quarter of the width, in the direction
    /// of the drag, and there is a page there.
    public static func pageDecision(dx: Double, predictedDx: Double, width: Double, index: Int, count: Int) -> StorySide? {
        guard width > 0, count > 0 else { return nil }
        let end = predictedDx / width
        if dx < 0, end < -pageCommit, index < count - 1 { return .right }
        if dx > 0, end > pageCommit, index > 0 { return .left }
        return nil
    }

    // MARK: Pull down to close

    /// 0 at rest, 1 once pulled down `dismissRange` of the height; upwards is 0.
    public static func dismissProgress(dy: Double, height: Double) -> Double {
        guard height > 0, dy > 0 else { return 0 }
        return min(1, dy / (height * dismissRange))
    }

    /// A released pull down closes when it moved past the slop and its predicted end is past `dismissCommit`.
    public static func shouldDismiss(dy: Double, predictedDy: Double, height: Double) -> Bool {
        guard height > 0, dy > slop else { return false }
        return predictedDy / height > dismissCommit
    }

    // MARK: The cube

    /// How to draw a page in the cube.
    public struct CubeFace: Equatable, Sendable {
        /// Degrees around the vertical axis.
        public var angle: Double
        /// The hinge: the leading edge for a page coming from the right, the trailing one for a page leaving left.
        public var anchorLeading: Bool
        /// Horizontal offset, in screen widths.
        public var offset: Double
        /// Black over the face as it turns away, 0...`maxShade`.
        public var shade: Double
        /// Edge on (a page or more away): not drawn.
        public var visible: Bool
    }

    /// A page `position` screen widths from the screen (0 on it, 1 the next one to the right, -1 the previous one to
    /// the left), turning around the edge it shares with its neighbour.
    public static func cube(position: Double) -> CubeFace {
        let p = min(1, max(-1, position.isFinite ? position : 0))
        return CubeFace(angle: p * 90, anchorLeading: p > 0, offset: p, shade: abs(p) * maxShade, visible: abs(p) < 1)
    }

    /// Reduce Motion: the pages crossfade instead of turning.
    public static func fade(position: Double) -> Double {
        guard position.isFinite else { return 0 }
        return max(0, 1 - abs(position))
    }
}

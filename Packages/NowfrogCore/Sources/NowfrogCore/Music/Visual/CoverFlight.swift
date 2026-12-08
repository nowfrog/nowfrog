/// Cover flying between the mini player and Now Playing (SF `core/visual/coverFlight.ts`): rects, interpolation and
/// the choice of passage. Window coordinates, origin top left.
public struct FlightRect: Equatable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

public struct WindowSize: Equatable, Sendable {
    public var width, height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

/// The mini player's artwork: where it is in the window and its corner radius.
public struct MiniArtwork: Equatable, Sendable {
    public var rect: FlightRect
    public var radius: Double
    public init(rect: FlightRect, radius: Double) { self.rect = rect; self.radius = radius }
}

/// `flight`: the cover flies, the rest fades; `slide`: the screen comes up from the bottom; `fade`: opacity only.
public enum PlayerPassage: Sendable { case flight, slide, fade }

public enum CoverFlight {
    static let miniMinSide = 12.0
    static let miniMaxSide = 120.0
    static let slop = 2.0
    /// Max velocity (progress per second) given to the flight by a fast flick.
    public static let maxFlightVelocity = 8.0

    /// Usable measure: finite, nearly square, plausible side, inside the window and in its lower half.
    public static func isUsableMiniRect(_ r: FlightRect, _ w: WindowSize) -> Bool {
        guard [r.x, r.y, r.width, r.height, w.width, w.height].allSatisfy(\.isFinite) else { return false }
        if r.width < miniMinSide || r.width > miniMaxSide || r.height < miniMinSide || r.height > miniMaxSide { return false }
        if abs(r.width - r.height) > slop { return false }
        if r.x < -slop || r.y < -slop || r.x + r.width > w.width + slop || r.y + r.height > w.height + slop { return false }
        return r.y + r.height / 2 > w.height / 2
    }

    public static func playerPassage(_ t: Transitions, _ mini: MiniArtwork?, _ w: WindowSize) -> PlayerPassage {
        if t == .fade { return .fade }
        if let mini, isUsableMiniRect(mini.rect, w) { return .flight }
        return .slide
    }

    public static func squareAt(_ cx: Double, _ cy: Double, _ side: Double) -> FlightRect {
        FlightRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
    }

    public static func offsetRect(_ r: FlightRect, _ dx: Double, _ dy: Double) -> FlightRect {
        FlightRect(x: r.x + dx, y: r.y + dy, width: r.width, height: r.height)
    }

    public static func scaleRectAboutCenter(_ r: FlightRect, _ s: Double) -> FlightRect {
        let w = r.width * s, h = r.height * s
        return FlightRect(x: r.x + (r.width - w) / 2, y: r.y + (r.height - h) / 2, width: w, height: h)
    }

    /// Beyond [0, 1] it keeps going in a straight line (the spring may overshoot).
    public static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    public static func lerpRect(_ a: FlightRect, _ b: FlightRect, _ t: Double) -> FlightRect {
        FlightRect(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, width: a.width + (b.width - a.width) * t,
                   height: a.height + (b.height - a.height) * t)
    }

    /// Transform taking a `baseSide` square at (0, 0) onto `visual` (centre to centre, scale about the centre).
    public static func coverTransform(baseSide: Double, visual: FlightRect) -> (translateX: Double, translateY: Double, scale: Double) {
        guard baseSide > 0, baseSide.isFinite else { return (0, 0, 1) }
        return (visual.x + visual.width / 2 - baseSide / 2, visual.y + visual.height / 2 - baseSide / 2, visual.width / baseSide)
    }

    /// Radius for the base square so the corners look `visualRadius` after scaling.
    public static func baseRadius(_ visualRadius: Double, _ scale: Double) -> Double {
        guard scale > 0, scale.isFinite else { return visualRadius }
        return visualRadius / scale
    }

    /// Initial velocity of the closing flight (progress/s) from the finger's vertical velocity (pt/s): only the part
    /// towards the arrival counts; no drop (< 1 pt) or non-finite values give 0; capped at `maxFlightVelocity`.
    public static func flightVelocity(_ fingerVelocityY: Double, _ fromCenterY: Double, _ toCenterY: Double) -> Double {
        let distance = toCenterY - fromCenterY
        guard fingerVelocityY.isFinite, distance.isFinite, abs(distance) >= 1 else { return 0 }
        let v = fingerVelocityY / distance
        guard v > 0 else { return 0 }
        return min(v, maxFlightVelocity)
    }
}

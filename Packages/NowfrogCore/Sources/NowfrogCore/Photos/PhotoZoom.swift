import Foundation

/// A level of the Library's zoom, from the closest (All at 3 columns) to the farthest (Years). Pinching out walks the
/// ladder one level per pinch: All 3 → 5 → 7 → 9 → Months → Years; pinching in walks it back.
public enum PhotoZoomLevel: Hashable, Sendable {
    case all(columns: Int)
    case months
    case years

    public var isGrid: Bool {
        if case .all = self { return true }
        return false
    }
}

/// The math of the zoom: the ladder of levels, where a released pinch lands, how far the content follows the fingers,
/// and the offsets that keep the content under the fingers in place across a level change.
public enum PhotoZoom {
    public static let columnSteps = [3, 5, 7, 9]
    /// A released pinch moves one level once it has scaled this much either way.
    public static let threshold = 0.1
    /// Card levels (Months, Years) follow the fingers up to this scale (and its inverse) before resisting.
    public static let cardStretch = 1.3

    /// Every level in order, closest first. Without cards (a collection's grid, a filter with no dated photos) the
    /// ladder ends at the widest grid.
    public static func ladder(steps: [Int] = columnSteps, cards: Bool = true) -> [PhotoZoomLevel] {
        steps.map { .all(columns: $0) } + (cards ? [.months, .years] : [])
    }

    /// The step nearest to a stored column count.
    public static func snap(columns: Int, steps: [Int] = columnSteps) -> Int {
        steps.min { abs($0 - columns) < abs($1 - columns) } ?? columns
    }

    /// The next level out (farther, smaller content) or in; nil past either end.
    public static func neighbour(of level: PhotoZoomLevel, out: Bool, steps: [Int] = columnSteps,
                                 cards: Bool = true) -> PhotoZoomLevel? {
        let list = ladder(steps: steps, cards: cards)
        var level = level
        if case .all(let c) = level { level = .all(columns: snap(columns: c, steps: steps)) }
        guard let i = list.firstIndex(of: level) else { return nil }
        let j = out ? i + 1 : i - 1
        return list.indices.contains(j) ? list[j] : nil
    }

    /// Where a pinch released at `scale` lands (one level per pinch; below 1 zooms out), or nil when it stays.
    public static func released(at level: PhotoZoomLevel, scale: Double, steps: [Int] = columnSteps,
                                cards: Bool = true) -> PhotoZoomLevel? {
        if scale < 1 - threshold { return neighbour(of: level, out: true, steps: steps, cards: cards) }
        if scale > 1 + threshold { return neighbour(of: level, out: false, steps: steps, cards: cards) }
        return nil
    }

    /// How far the content follows the fingers before resisting: for a grid, the scale at which its cells reach the
    /// next step's size (3 → 5 columns is 3/5); towards Months the grid shrinks as if there were one more step; card
    /// levels stretch by `cardStretch`. 1 where there is nothing that way.
    public static func liveBounds(of level: PhotoZoomLevel, steps: [Int] = columnSteps,
                                  cards: Bool = true) -> (lower: Double, upper: Double) {
        let inward = neighbour(of: level, out: false, steps: steps, cards: cards)
        let outward = neighbour(of: level, out: true, steps: steps, cards: cards)
        switch level {
        case .all(let raw):
            let c = Double(snap(columns: raw, steps: steps))
            var upper = 1.0, lower = 1.0
            if case .all(let n)? = inward { upper = c / Double(n) }
            switch outward {
            case .all(let n)?: lower = c / Double(n)
            case .some: lower = 1 / cardStretch
            case nil: break
            }
            return (lower, upper)
        case .months, .years:
            return (outward == nil ? 1 : 1 / cardStretch, inward == nil ? 1 : cardStretch)
        }
    }

    /// The scale shown for the fingers' scale: equal between the bounds, then a fifth of the excess, never below
    /// `minimum`.
    public static func rubberBand(_ m: Double, lower: Double, upper: Double, minimum: Double = 0.25) -> Double {
        if m > upper { return upper + (m - upper) * 0.2 }
        if m < lower { return max(minimum, lower - (lower - m) * 0.2) }
        return m
    }

    /// Where `y` falls in a block: 0 at its top, 1 at its bottom (clamped).
    public static func fraction(at y: Double, blockMinY: Double, blockHeight: Double) -> Double {
        guard blockHeight > 0 else { return 0 }
        return min(1, max(0, (y - blockMinY) / blockHeight))
    }

    /// The content offset that puts the point at `fraction` of a block (content coordinates) at `screenY` from the top
    /// of the scroll view's bounds, clamped to the scrollable range.
    public static func anchoredOffset(blockMinY: Double, blockHeight: Double, fraction: Double, screenY: Double,
                                      minOffset: Double, maxOffset: Double) -> Double {
        let y = blockMinY + min(1, max(0, fraction)) * blockHeight - screenY
        return min(max(y, minOffset), max(minOffset, maxOffset))
    }

    /// The rows holding grid positions `first...last` (square cells `side` wide, `spacing` apart): their top and height.
    public static func gridBlock(first: Int, last: Int, columns: Int, side: Double,
                                 spacing: Double) -> (minY: Double, height: Double) {
        let cols = max(1, columns)
        let a = max(0, min(first, last)) / cols, b = max(0, max(first, last)) / cols
        let step = side + spacing
        return (Double(a) * step, Double(b - a + 1) * step - spacing)
    }
}

/// A vertical stack of fixed-height rows (year titles and cards), `spacing` apart with padding above and below:
/// frames by arithmetic, the row at a point by binary search.
public struct PhotoCardStack: Sendable, Equatable {
    public let heights: [Double]
    public let spacing: Double
    public let top: Double
    public let bottom: Double
    private let starts: [Double]

    public init(heights: [Double], spacing: Double, top: Double, bottom: Double) {
        self.heights = heights
        self.spacing = spacing
        self.top = top
        self.bottom = bottom
        var y = top
        var s: [Double] = []
        s.reserveCapacity(heights.count)
        for h in heights {
            s.append(y)
            y += h + spacing
        }
        starts = s
    }

    public var count: Int { heights.count }

    public var contentHeight: Double {
        guard let last = starts.last, let h = heights.last else { return top + bottom }
        return last + h + bottom
    }

    public func minY(_ row: Int) -> Double { starts[row] }
    public func maxY(_ row: Int) -> Double { starts[row] + heights[row] }

    /// The row at `y` (the spacing below a row belongs to it), clamped to the first and last rows; nil when empty.
    public func row(at y: Double) -> Int? {
        guard !starts.isEmpty else { return nil }
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= y { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The rows meeting `minY...maxY`; nil when none.
    public func rows(from minY: Double, to maxY: Double) -> ClosedRange<Int>? {
        guard let a = row(at: minY), let b = row(at: maxY), maxY >= minY else { return nil }
        let first = self.maxY(a) < minY ? a + 1 : a
        return first <= b ? first...b : nil
    }
}

import Foundation

/// How the heatmap's week columns fill a given width: as many columns as fit at about the preferred square size,
/// stretched so they take the width exactly (no empty strip on either side), the rest reached by scrolling.
/// When every column fits at `minimum` or more, they are all shown, stretched to the width, and nothing scrolls.
public struct ActivityHeatmapFit: Equatable, Sendable {
    /// Columns on screen at once (the newest ones; older ones scroll in from the left).
    public let visible: Int
    /// Side of one square.
    public let cell: Double
    public let gap: Double
    public let total: Int

    public var scrolls: Bool { visible < total }

    /// Width of all `total` columns side by side.
    public var contentWidth: Double {
        total > 0 ? Double(total) * cell + Double(total - 1) * gap : 0
    }

    public static func make(width: Double, total: Int, preferred: Double, minimum: Double = 10,
                            gap: Double = 3) -> ActivityHeatmapFit {
        guard total > 0 else { return ActivityHeatmapFit(visible: 0, cell: preferred, gap: gap, total: 0) }
        // Not laid out yet: nothing to divide.
        guard width > 0 else { return ActivityHeatmapFit(visible: 1, cell: preferred, gap: gap, total: total) }

        // n squares and n - 1 gaps fill the width when cell = (width + gap) / n - gap.
        let span = width + gap
        if span / Double(total) - gap >= minimum - 1e-9 {
            return ActivityHeatmapFit(visible: total, cell: span / Double(total) - gap, gap: gap, total: total)
        }
        let fits = Int((span / (preferred + gap) + 1e-9).rounded(.down))
        let n = Swift.min(total, Swift.max(1, fits))
        return ActivityHeatmapFit(visible: n, cell: span / Double(n) - gap, gap: gap, total: total)
    }
}

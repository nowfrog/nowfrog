import Foundation

/// How far a widget's content sits from its edges, so nothing placed in a corner (a label, an icon, a pill, a badge)
/// runs into the rounded border. Pure numbers in points; the widget target maps its `WidgetFamily` onto `Family` and
/// reads the system's content margins at run time.
///
/// Two cases:
/// - the system content margins are on (no full-bleed picture): the system already insets the content, the view only
///   adds what is missing to reach `minimum`;
/// - the margins are disabled because something is drawn edge to edge (a poster cover): the view insets its text and
///   corner elements itself, by the larger of the system margin and `minimum`.
///
/// Accessory (Lock Screen) families always keep the system margins and add nothing.
public enum WidgetInsets {
    public enum Family: String, CaseIterable, Sendable {
        case small, medium, large, extraLargePortrait, accessory

        public var isHome: Bool { self != .accessory }
    }

    /// The least distance from every edge for content and corner elements.
    public static func minimum(_ f: Family) -> Double {
        switch f {
        case .small, .medium: return 16
        case .large: return 18
        case .extraLargePortrait: return 20
        case .accessory: return 0
        }
    }

    /// About the corner radius iOS draws for the family (rounded up, so the checks stay on the safe side).
    public static func cornerRadius(_ f: Family) -> Double {
        switch f {
        case .small, .medium: return 23
        case .large: return 24
        case .extraLargePortrait: return 28
        case .accessory: return 0
        }
    }

    /// The padding a view adds on one edge, given the system's margin there.
    /// - Parameter marginsApplied: true when the configuration keeps the system content margins.
    public static func padding(_ f: Family, systemMargin: Double, marginsApplied: Bool) -> Double {
        guard f.isHome else { return 0 }
        let system = max(0, systemMargin)
        if marginsApplied { return max(0, minimum(f) - system) }
        return max(system, minimum(f))
    }

    /// The distance from the edge of the widget to its content on one edge (system margin included when applied).
    public static func edge(_ f: Family, systemMargin: Double, marginsApplied: Bool) -> Double {
        padding(f, systemMargin: systemMargin, marginsApplied: marginsApplied) + (marginsApplied ? max(0, systemMargin) : 0)
    }

    /// How far a content box's corner, `inset` from both edges, is from a rounded border of `radius`: along the
    /// diagonal for a point inside the curve, the edge distance once the point is past it.
    public static func cornerClearance(inset: Double, radius: Double) -> Double {
        guard radius > 0, inset < radius else { return inset }
        return radius - (radius - inset) * 2.0.squareRoot()
    }

    /// The least clearance a corner element keeps from the rounded border on every Home size.
    public static let minimumCornerClearance: Double = 12

    /// The Cyberpunk HUD brackets: drawn concentric with the widget's corners, this far inside the border (so the
    /// clearance is the same all along the curve), and outside the content area.
    public static let decorationInset: Double = 10
    /// How much of each corner the HUD bracket covers, from the widget's edge.
    public static let decorationArm: Double = 36

    /// The radius of a shape concentric with the widget's corner at `inset` (what `ContainerRelativeShape` draws).
    public static func concentricRadius(_ f: Family, inset: Double) -> Double { max(0, cornerRadius(f) - inset) }
}

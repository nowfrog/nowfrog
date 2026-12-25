import SwiftUI
import WidgetKit
import NowfrogCore

// How far every Home Screen widget keeps its content (and anything in a corner: labels, icons, pills, badges) from
// the rounded border (`WidgetInsets` in NowfrogCore). Widgets without a full-bleed picture keep the system content
// margins and only top them up to the family's minimum; widgets that draw a cover edge to edge disable the margins
// and inset their text themselves. `ThemedWidget` puts the result into the environment as `widgetInsets`.

extension EnvironmentValues {
    /// The padding a page adds around its content (on top of the system margins when those are applied).
    @Entry var widgetInsets = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
}

extension WidgetFamily {
    var insetFamily: WidgetInsets.Family {
        switch self {
        case .systemSmall: return .small
        case .systemMedium: return .medium
        case .systemLarge: return .large
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: return .accessory
        default: return isPage ? .extraLargePortrait : .large
        }
    }
}

enum WidgetEdges {
    /// The padding on each edge for `family`, given the system's content margins.
    static func insets(_ family: WidgetFamily, margins: EdgeInsets, marginsApplied: Bool) -> EdgeInsets {
        let f = family.insetFamily
        func pad(_ m: CGFloat) -> CGFloat {
            CGFloat(WidgetInsets.padding(f, systemMargin: Double(m), marginsApplied: marginsApplied))
        }
        return EdgeInsets(top: pad(margins.top), leading: pad(margins.leading), bottom: pad(margins.bottom),
                          trailing: pad(margins.trailing))
    }
}

extension View {
    /// Places a corner element (a pill, a badge) at the widget's content inset from the two edges it touches.
    func cornerInset(_ insets: EdgeInsets, _ corner: Alignment) -> some View {
        let top = corner == .topLeading || corner == .topTrailing
        let leading = corner == .topLeading || corner == .bottomLeading
        return self
            .padding(top ? .top : .bottom, top ? insets.top : insets.bottom)
            .padding(leading ? .leading : .trailing, leading ? insets.leading : insets.trailing)
    }
}

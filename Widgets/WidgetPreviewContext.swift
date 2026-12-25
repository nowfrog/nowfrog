import SwiftUI
import WidgetKit

// The widget family, rendering mode and content margins every view reads. On the phone they are the system's
// (`widgetFamily`, `widgetRenderingMode`, `widgetContentMargins`, read-only); the preview renderer
// (tools/widget-previews) sets `widgetPreview` to draw any family, mode and margins outside WidgetKit, so views read
// the `shown…` values below instead of the system ones.

/// What the preview renderer stands in for (nil on the phone).
struct WidgetPreviewContext: @unchecked Sendable {
    var family: WidgetFamily
    var renderingMode: WidgetRenderingMode = .fullColor
    var margins = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
}

extension EnvironmentValues {
    @Entry var widgetPreview: WidgetPreviewContext? = nil

    /// The family drawn: the system's, or the preview's.
    var shownFamily: WidgetFamily { widgetPreview?.family ?? widgetFamily }
    var shownRenderingMode: WidgetRenderingMode { widgetPreview?.renderingMode ?? widgetRenderingMode }
    var shownContentMargins: EdgeInsets { widgetPreview?.margins ?? widgetContentMargins }
}

import NowfrogCore
import SwiftUI

/// A bar: short label under the axis, full name for VoiceOver and the bubble, value and its exact text (SF `ChartBar`).
struct ChartBar: Identifiable, Equatable, Sendable {
    let key: String
    /// Short label under the bar ("M", "18").
    let label: String
    /// Full name ("Monday") for VoiceOver and the bubble; defaults to `label`.
    var name: String?
    let value: Double
    /// Exact value already formatted ("96 min").
    let valueText: String

    var id: String { key }
    var spokenName: String { name ?? label }

    init(key: String, label: String, name: String? = nil, value: Double, valueText: String) {
        self.key = key
        self.label = label
        self.name = name
        self.value = value
        self.valueText = valueText
    }
}

/// Measures of the bar chart (SF `BarChart.tsx`).
private enum BarMetrics {
    /// Room above the tallest bar for the maximum's value.
    static let topLabelSpace: CGFloat = 18
    static let labelRow: CGFloat = 20
    static let barMaxWidth: CGFloat = 28
    static let gap: CGFloat = 2
    /// Above this many bars (Month view: 28–31) the axis labels show one every `labelStep`.
    static let maxLabels = 12
    /// Minimum width of an axis label (bar cells can be narrow).
    static let labelMinWidth: CGFloat = 32
    /// Opacity of the bars that are not highlighted.
    static let dim = 0.55
    /// Visible minimum of a bar at 0 (readable axis), like Apple's apps.
    static let minScale = 0.015
}

/// Bar chart of Stats (SF `ui/stats/BarChart.tsx`). Bars grow from the bottom with a spring, cascading by
/// `StatsMotion.stagger`; when values change they spring to the new height. With fade transitions heights are final
/// at once and the chart fades in. `highlightMax`: the tallest bar in full colour with its value above, the others
/// dimmer (without it, all full). A tap picks the bar nearest the touch: highlights it and shows the bubble with the
/// exact value (a second tap, or 2.5 s, hides it) and calls `onSelect` (nil when it closes). With more than 12 bars
/// the axis shows one label every few. VoiceOver reads every value from the chart's label (`title` first, if any).
struct BarChart: View {
    let bars: [ChartBar]
    let highlightMax: Bool
    let onSelect: ((Int?) -> Void)?
    let title: String?
    let height: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var width: CGFloat = 0
    @State private var selected: Int?

    /// `height`: the bars area (Stats mockup: 96 pt); the axis labels add 20 pt below.
    init(bars: [ChartBar], highlightMax: Bool, onSelect: ((Int?) -> Void)? = nil, title: String? = nil,
         height: CGFloat = 96) {
        self.bars = bars
        self.highlightMax = highlightMax
        self.onSelect = onSelect
        self.title = title
        self.height = height
    }

    private var scales: [Double] { ChartGeometry.barScales(bars.map(\.value)) }
    private var plot: CGFloat { max(height - BarMetrics.topLabelSpace, 1) }
    private var current: Int? { selected.flatMap { $0 < bars.count ? $0 : nil } }
    /// Distance between two bars (cell plus gap).
    private var pitch: CGFloat { bars.isEmpty ? 0 : (width + BarMetrics.gap) / CGFloat(bars.count) }
    private var cellWidth: CGFloat { max(pitch - BarMetrics.gap, 0) }

    private func centerOf(_ i: Int) -> CGFloat { CGFloat(i) * pitch + (pitch - BarMetrics.gap) / 2 }

    private func maxIndex(_ scales: [Double]) -> Int? {
        guard highlightMax, scales.contains(where: { $0 > 0 }) else { return nil }
        return scales.firstIndex(of: 1)
    }

    /// Full colour: the chosen bar; with none chosen, the tallest (or every bar without `highlightMax`).
    private func isStrong(_ i: Int, chosen: Int?, top: Int?) -> Bool {
        if let chosen { return i == chosen }
        return !highlightMax || i == top
    }

    private func topLabel(_ i: Int, _ bar: ChartBar, chosen: Int?, top: Int?) -> String? {
        guard chosen == nil, i == top else { return nil }
        return bar.valueText
    }

    private var accessibilityText: String {
        let items = bars.map { SFText.t("stats.chart.item", ["label": .string($0.spokenName), "value": .string($0.valueText)]) }
            .joined(separator: ", ")
        guard let title else { return items }
        return SFText.t("stats.chart.list", ["title": .string(title), "items": .string(items)])
    }

    private func bubble(_ scales: [Double]) -> BubbleContent? {
        guard let i = current else { return nil }
        let scale = i < scales.count ? scales[i] : 0
        return BubbleContent(title: bars[i].spokenName, value: bars[i].valueText, x: centerOf(i),
                             bottom: BarMetrics.labelRow + CGFloat(scale) * plot + 6)
    }

    var body: some View {
        let s = scales
        VStack(spacing: 0) {
            plotArea(s)
            axisLabels
        }
        .overlay(alignment: .bottomLeading) {
            ValueBubble(content: bubble(s), width: width, height: height + BarMetrics.labelRow)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .statsEnter()
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(accessibilityText)
        .task(id: current) { await autoHide() }
    }

    private func plotArea(_ s: [Double]) -> some View {
        let top = maxIndex(s)
        let chosen = current
        let hairline = 1 / displayScale
        return HStack(alignment: .bottom, spacing: BarMetrics.gap) {
            ForEach(Array(bars.enumerated()), id: \.element.id) { i, bar in
                BarColumn(index: i, scale: i < s.count ? s[i] : 0, plot: plot, cell: cellWidth,
                          strong: isStrong(i, chosen: chosen, top: top), topLabel: topLabel(i, bar, chosen: chosen, top: top))
            }
        }
        .padding(.bottom, hairline)
        .frame(height: height)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.12)).frame(height: hairline)
        }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in tap(at: location.x) }
    }

    private var axisLabels: some View {
        let n = bars.count
        let step = n > BarMetrics.maxLabels ? Int((Double(n) / 7).rounded(.up)) : 1
        let labelWidth = max(cellWidth, BarMetrics.labelMinWidth)
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(bars.enumerated()), id: \.element.id) { i, bar in
                if i % step == 0 {
                    Text(bar.label)
                        .font(.sf(12, weight: .semibold))
                        .foregroundStyle(SFTheme.secondaryText(.dark))
                        .lineLimit(1)
                        .multilineTextAlignment(.center)
                        .frame(width: labelWidth)
                        .offset(x: centerOf(i) - labelWidth / 2, y: 3)
                }
            }
        }
        .frame(height: BarMetrics.labelRow)
        .allowsHitTesting(false)
    }

    private func tap(at x: CGFloat) {
        guard pitch > 0 else { return }
        let i = min(bars.count - 1, max(0, Int((x / pitch).rounded(.down))))
        let next: Int? = current == i ? nil : i
        selected = next
        onSelect?(next)
    }

    private func autoHide() async {
        guard current != nil else { return }
        try? await Task.sleep(for: StatsMotion.bubbleHide)
        guard !Task.isCancelled else { return }
        selected = nil
        onSelect?(nil)
    }
}

/// A column: the bar (scaled from the bottom) and, above it, the maximum's value rising with it.
private struct BarColumn: View {
    let index: Int
    let scale: Double
    let plot: CGFloat
    let cell: CGFloat
    let strong: Bool
    let topLabel: String?
    @Environment(\.musicTransitions) private var transitions
    /// Height reached (0…1, animated); nil until the first value.
    @State private var grown: Double?

    var body: some View {
        let g = grown ?? (transitions == .fade ? scale : 0)
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { bar(g) }
            .overlay(alignment: .bottom) { label(g) }
            .allowsHitTesting(false)
            .onChange(of: scale, initial: true) { _, new in grow(to: new) }
    }

    private func bar(_ g: Double) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .circular)
            .fill(SFTheme.darkAccent)
            .frame(width: min(cell, BarMetrics.barMaxWidth), height: plot)
            .opacity(strong ? 1 : BarMetrics.dim)
            .scaleEffect(x: 1, y: max(g, BarMetrics.minScale), anchor: .bottom)
    }

    @ViewBuilder
    private func label(_ g: Double) -> some View {
        if let topLabel {
            Text(topLabel)
                .font(.sf(11, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(SFTheme.text(.dark))
                .lineLimit(1)
                .frame(width: cell + 40)
                .offset(y: -CGFloat(g) * plot - 4)
        }
    }

    private func grow(to new: Double) {
        if transitions == .fade {
            grown = new
        } else {
            let delay = Double(index) * StatsMotion.stagger
            withAnimation(StatsMotion.barSpring.delay(delay)) { grown = new }
        }
    }
}

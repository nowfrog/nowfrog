import NowfrogCore
import SwiftUI

/// Measures and colours of the mood wave (SF `EnergyWave.tsx`).
private enum StatsWaveMetrics {
    /// Thin columns drawing the curve's area.
    static let samples = 32
    static let height: CGFloat = 88
    static let labelRow: CGFloat = 18
    static let labelWidth: CGFloat = 44
    /// Wobble amplitude (fraction of each column's height).
    static let wobble = 0.06
    /// One wobble lasts 3 s, then stops (and restarts on a tap or when the screen is back in focus).
    static let wobbleSeconds = 3.0
    static let rampSeconds = 0.7
    /// Phase travelled in one wobble (radians) and shift between neighbouring columns: a long slow wave.
    static let travel = Double.pi
    static let step = 0.63
    /// From calm at the bottom (water) to charged at the top (accent), through the aurora violet.
    static var gradient: LinearGradient { LinearGradient(stops: [.init(color: Color(hex: 0x38E1C6), location: 0),
                                                 .init(color: Color(hex: 0x7B2FF7), location: 0.55),
                                                 .init(color: Color(hex: 0xFF4D5E), location: 1)],
                                         startPoint: .bottom, endPoint: .top) }
}

/// Mood wave (SF `ui/stats/EnergyWave.tsx`): the tracks' energy 0…1 (per hour or per day; nil where plays are few)
/// smoothed with `ChartGeometry.smoothCurve` into 32 thin columns, with the calm → charged gradient fixed to the chart
/// (each column shows its part up to its height). On appear the curve rises with the spring from left to right; with
/// full transitions and the screen in focus it wobbles gently for about 3 s, then stops and starts again on every tap
/// or when the screen is back in focus. With fade transitions it is still and fades in. `labels[i]` is the label of
/// `values[i]` (at most 8 under the axis; the bubble and VoiceOver use `names[i]`); a tap shows the bubble with the
/// level and energy of the nearest point. Legend «Charged» / «Calm». All nil: no chart.
struct StatsEnergyWave: View {
    let values: [Double?]
    let labels: [String]
    var names: [String]?
    var height: CGFloat = 88

    @Environment(\.musicTransitions) private var transitions
    @Environment(\.statsFocused) private var focused
    @State private var width: CGFloat = 0
    @State private var selected: Int?
    /// Start of the wobble in progress; nil = still.
    @State private var wobbleStart: Date?

    private var curve: [Double] { ChartGeometry.smoothCurve(values, samples: StatsWaveMetrics.samples) }
    private var n: Int { values.count }
    private var moving: Bool { transitions == .full && focused }

    private func xOf(_ i: Int) -> CGFloat { n <= 1 ? width / 2 : CGFloat(i) / CGFloat(n - 1) * width }

    private static func levelText(_ v: Double?) -> String {
        guard let v else { return SFText.t("stats.wave.level.none") }
        switch Insights.moodLevel(v) {
        case .calm: return SFText.t("stats.wave.level.calm")
        case .balanced: return SFText.t("stats.wave.level.balanced")
        case .charged: return SFText.t("stats.wave.level.charged")
        }
    }

    private func name(_ i: Int) -> String {
        if let names, i < names.count { return names[i] }
        return i < labels.count ? labels[i] : ""
    }

    private var accessibilityText: String {
        let items = values.enumerated().map { i, v in
            SFText.t("stats.chart.item", ["label": .string(name(i)), "value": .string(Self.levelText(v))])
        }
        return SFText.t("stats.wave.a11y", ["items": .string(items.joined(separator: ", "))])
    }

    private func bubble(_ c: [Double]) -> BubbleContent? {
        guard let i = selected, i < n else { return nil }
        let v = values[i]
        let k = n <= 1 ? 0 : Int(jsRound(Double(i) / Double(n - 1) * Double(StatsWaveMetrics.samples - 1)))
        let level = k < c.count ? c[k] : 0
        let value = v.map { SFText.t("stats.wave.value", ["level": .string(Self.levelText($0)), "percent": .number(jsRound($0 * 100))]) }
            ?? Self.levelText(nil)
        return BubbleContent(title: name(i), value: value, x: xOf(i), bottom: StatsWaveMetrics.labelRow + CGFloat(level) * height + 6)
    }

    var body: some View {
        let c = curve
        if !c.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                legend
                chart(c)
            }
            .statsEnter()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(accessibilityText)
            .onChange(of: moving, initial: true) { _, now in wobbleStart = now ? Date() : nil }
            .task(id: wobbleStart) { await stopWobble() }
            .task(id: selected) { await autoHide() }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading) {
            Text(SFText.t("stats.mood.charged")).lineLimit(1)
            Spacer(minLength: 0)
            Text(SFText.t("stats.mood.calm")).lineLimit(1)
        }
        .font(.sf(11, weight: .semibold))
        .foregroundStyle(StatsColors.secondary)
        .frame(height: height)
    }

    private func chart(_ c: [Double]) -> some View {
        VStack(spacing: 0) {
            columns(c)
            axisLabels
        }
        .overlay(alignment: .bottomLeading) {
            ValueBubble(content: bubble(c), width: width, height: height + StatsWaveMetrics.labelRow)
        }
        .frame(maxWidth: .infinity)
    }

    private func columns(_ c: [Double]) -> some View {
        TimelineView(.animation(paused: wobbleStart == nil)) { context in
            let w = wobbleState(at: context.date)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(c.indices, id: \.self) { i in
                    StatsWaveColumn(index: i, value: c[i], height: height,
                               wobble: 1 + StatsWaveMetrics.wobble * w.amp * sin(w.phase + Double(i) * StatsWaveMetrics.step))
                }
            }
        }
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in tap(at: location.x) }
    }

    private var axisLabels: some View {
        let step = n <= 8 ? 1 : Int((Double(n) / 6).rounded(.up))
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(labels.prefix(n).enumerated()), id: \.offset) { i, label in
                if i % step == 0 {
                    axisLabel(i, label)
                }
            }
        }
        .frame(height: StatsWaveMetrics.labelRow)
        .allowsHitTesting(false)
    }

    private func axisLabel(_ i: Int, _ label: String) -> some View {
        let first = i == 0
        let last = i == n - 1 && n > 1
        let lw = StatsWaveMetrics.labelWidth
        let left = first ? 0 : last ? width - lw : xOf(i) - lw / 2
        let alignment: Alignment = first ? .leading : last ? .trailing : .center
        return Text(label)
            .font(.sf(11, weight: .semibold))
            .foregroundStyle(StatsColors.secondary)
            .lineLimit(1)
            .frame(width: lw, alignment: alignment)
            .offset(x: left, y: 3)
    }

    /// Phase and amplitude of the wobble: the phase runs while the amplitude rises, holds and falls back to 0.
    private func wobbleState(at date: Date) -> (phase: Double, amp: Double) {
        guard let start = wobbleStart else { return (0, 0) }
        let t = max(0, date.timeIntervalSince(start))
        let total = StatsWaveMetrics.wobbleSeconds
        let ramp = StatsWaveMetrics.rampSeconds
        if t >= total { return (StatsWaveMetrics.travel, 0) }
        let phase = StatsWaveMetrics.travel * t / total
        let rise = min(1, t / ramp)
        let fall = min(1, (total - t) / ramp)
        return (phase, Self.easeInOut(min(rise, fall)))
    }

    /// Reanimated's default timing curve, close enough: ease-in-out quad.
    private static func easeInOut(_ x: Double) -> Double {
        x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
    }

    private func tap(at x: CGFloat) {
        guard width > 0 else { return }
        let i = n <= 1 ? 0 : min(n - 1, max(0, Int(jsRound(Double(x / width) * Double(n - 1)))))
        selected = i == selected ? nil : i
        if moving { wobbleStart = Date() }
    }

    private func stopWobble() async {
        guard wobbleStart != nil else { return }
        try? await Task.sleep(for: .seconds(StatsWaveMetrics.wobbleSeconds))
        guard !Task.isCancelled else { return }
        wobbleStart = nil
    }

    private func autoHide() async {
        guard selected != nil else { return }
        try? await Task.sleep(for: StatsMotion.bubbleHide)
        guard !Task.isCancelled else { return }
        selected = nil
    }
}

/// A column: the gradient as tall as the chart, showing only its part up to the column's height (the gradient stays
/// still relative to the chart). The level rises with the bar spring, delayed by the column's position.
private struct StatsWaveColumn: View {
    let index: Int
    let value: Double
    let height: CGFloat
    let wobble: Double
    @Environment(\.musicTransitions) private var transitions
    @State private var level: Double?

    var body: some View {
        let l = level ?? (transitions == .fade ? value : 0)
        StatsWaveColumnBody(level: l, wobble: wobble, height: height)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .onChange(of: value, initial: true) { _, new in rise(to: new) }
    }

    private func rise(to new: Double) {
        if transitions == .fade {
            level = new
        } else {
            withAnimation(StatsMotion.barSpring.delay(Double(index) * StatsMotion.waveStagger)) { level = new }
        }
    }
}

private struct StatsWaveColumnBody: View, Animatable {
    var level: Double
    let wobble: Double
    let height: CGFloat

    nonisolated var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        let h = min(1, max(0.03, level * wobble))
        StatsWaveMetrics.gradient
            .frame(height: height)
            .mask(alignment: .bottom) {
                UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3, style: .circular)
                    .frame(height: height * CGFloat(h))
            }
    }
}

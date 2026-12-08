import NowfrogCore
import SwiftUI

/// Listening clock (SF `ui/stats/RadialClock.tsx`): 24 radial bars (one per hour, midnight at the top, clockwise),
/// each rotated by 15°, intensity given by the opacity of the #FF4D5E accent. On appear the bars grow from the
/// centre with the bar spring, cascading; with fade transitions they just fade in. A tap finds the touched hour
/// (`ChartGeometry.sectorAt`) and shows the bubble with hour and minutes in the central hole (a tap in the hole or
/// outside hides it). For VoiceOver it is an adjustable element: swiping up and down moves from hour to hour.
struct RadialClock: View {
    let minutesByHour: [Double]
    let size: CGFloat
    @Environment(\.musicTransitions) private var transitions
    @State private var selected: Int?
    /// Hour chosen with VoiceOver: it stays when the bubble goes away.
    @State private var spoken: Int?

    static let hours = 24
    static let sectorDegrees = 360.0 / Double(hours)
    /// Radius of the central hole relative to the outer radius: the hours 0, 6, 12, 18 sit inside.
    static let innerRatio = 0.46
    /// Hours written in the hole, at 12, 3, 6 and 9 o'clock.
    static let marks = [0, 6, 12, 18]

    init(minutesByHour: [Double], size: CGFloat = 220) {
        self.minutesByHour = minutesByHour
        self.size = size
    }

    private var minutes: [Double] {
        (0..<Self.hours).map { $0 < minutesByHour.count ? minutesByHour[$0] : 0 }
    }

    private var radius: CGFloat { size / 2 }
    private var inner: CGFloat { radius * Self.innerRatio }
    private var barLength: CGFloat { radius - inner - 4 }
    /// Bar width: a little more than half the arc of a sector at mid-crown.
    private var barWidth: CGFloat { max(3, (2 * .pi * (inner + barLength / 2)) / CGFloat(Self.hours) * 0.55) }

    /// Whole hour in the language ("18" / "6 PM"): any date at that local hour.
    static func hourText(_ h: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: h)) ?? Date()
        return SFText.formats.hour(date)
    }

    private func minutesText(_ h: Int, _ m: [Double]) -> String {
        SFText.t("duration.minutes", ["count": .number(jsRound(m[h]))])
    }

    private func describe(_ h: Int, _ m: [Double]) -> String {
        SFText.t("stats.clock.value", ["hour": .string(SFText.t("stats.clock.hour", ["hour": .string(Self.hourText(h))])),
                                       "minutes": .string(minutesText(h, m))])
    }

    /// The hour with the most listening (VoiceOver's start without a chosen hour).
    private func peak(_ m: [Double]) -> Int {
        var best = 0
        for h in m.indices where m[h] > m[best] { best = h }
        return best
    }

    private func bubble(_ m: [Double]) -> BubbleContent? {
        guard let h = selected else { return nil }
        return BubbleContent(title: SFText.t("stats.clock.hour", ["hour": .string(Self.hourText(h))]),
                             value: minutesText(h, m), x: radius, bottom: radius, centered: true)
    }

    var body: some View {
        let m = minutes
        let focus = spoken ?? peak(m)
        ZStack {
            bars(m)
            marksLayer
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { location in tap(location) }
            ValueBubble(content: bubble(m), width: size, height: size)
        }
        .frame(width: size, height: size)
        .statsEnter()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SFText.t("stats.clock.a11y"))
        .accessibilityValue(describe(focus, m))
        .accessibilityAdjustableAction { direction in adjust(direction, from: focus) }
        .task(id: selected) { await autoHide() }
    }

    private func bars(_ m: [Double]) -> some View {
        let scales = ChartGeometry.barScales(m)
        return ZStack {
            ForEach(0..<Self.hours, id: \.self) { h in
                HourBar(hour: h, scale: h < scales.count ? scales[h] : 0, hasValue: m[h] > 0, selected: h == selected,
                        size: size, length: barLength, width: barWidth)
            }
        }
        .allowsHitTesting(false)
    }

    /// The hours written in the hole make room for the bubble.
    private var marksLayer: some View {
        let r = inner - 12
        return ZStack {
            ForEach(Self.marks, id: \.self) { h in
                let angle = Double(h) * Self.sectorDegrees * .pi / 180
                Text(Self.hourText(h))
                    .font(.sf(11, weight: .semibold))
                    .foregroundStyle(SFTheme.secondaryText(.dark))
                    .lineLimit(1)
                    .frame(width: 44)
                    .position(x: radius + r * CGFloat(sin(angle)), y: radius - r * CGFloat(cos(angle)))
            }
        }
        .frame(width: size, height: size)
        .opacity(selected == nil ? 1 : 0)
        .animation(StatsMotion.bubbleFade, value: selected == nil)
        .allowsHitTesting(false)
    }

    private func tap(_ location: CGPoint) {
        let hour = ChartGeometry.sectorAt(x: Double(location.x), y: Double(location.y), size: Double(size),
                                          sectors: Self.hours, innerRatio: Self.innerRatio)
        selected = hour == nil || hour == selected ? nil : hour
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection, from focus: Int) {
        let step: Int
        switch direction {
        case .increment: step = 1
        case .decrement: step = -1
        @unknown default: return
        }
        let next = (focus + step + Self.hours) % Self.hours
        spoken = next
        selected = next
    }

    private func autoHide() async {
        guard selected != nil else { return }
        try? await Task.sleep(for: StatsMotion.bubbleHide)
        guard !Task.isCancelled else { return }
        selected = nil
    }
}

/// An hour's bar: faint track at full length and a coloured bar growing from the centre outwards.
private struct HourBar: View {
    let hour: Int
    let scale: Double
    let hasValue: Bool
    let selected: Bool
    let size: CGFloat
    let length: CGFloat
    let width: CGFloat
    @Environment(\.musicTransitions) private var transitions
    /// Growth 0…1 (animated); nil until it appears.
    @State private var grown: Double?

    /// A chosen hour at 0 minutes stays without colour: only the track lights up.
    private var opacity: Double { !hasValue ? 0 : selected ? 1 : 0.18 + 0.82 * scale }

    var body: some View {
        let g = grown ?? (transitions == .fade ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: width / 2, style: .circular)
        ZStack {
            shape.fill(Color.white.opacity(selected ? 0.32 : 0.07))
            shape.fill(SFTheme.darkAccent)
                .opacity(opacity)
                .scaleEffect(x: 1, y: g, anchor: .bottom)
        }
        .frame(width: width, height: length)
        .padding(.top, 2)
        .frame(width: size, height: size, alignment: .top)
        .rotationEffect(.degrees((Double(hour) + 0.5) * RadialClock.sectorDegrees))
        .onAppear { grow() }
    }

    private func grow() {
        guard grown == nil else { return }
        if transitions == .fade {
            grown = 1
        } else {
            let delay = Double(hour) * StatsMotion.stagger / 2
            withAnimation(StatsMotion.barSpring.delay(delay)) { grown = 1 }
        }
    }
}

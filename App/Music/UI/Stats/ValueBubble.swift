import NowfrogCore
import SwiftUI

/// Content and position of the bubble, in the chart container's coordinates (SF `BubbleContent`).
struct BubbleContent: Equatable, Sendable {
    /// What is being looked at (day, hour…).
    var title: String
    /// Exact value, already formatted.
    var value: String
    /// Horizontal centre of the tip (pt from the container's left edge).
    var x: CGFloat
    /// Distance of the tip from the container's bottom (pt); with `centered` it is the bubble's vertical centre.
    var bottom: CGFloat
    /// The bubble is centred on (x, bottom) instead of sitting above the tip (clock: in the central hole).
    var centered = false
}

/// Bubble with the exact value of a touched bar or sector (SF `ui/stats/ValueBubble.tsx`): a small dark pill above
/// the point (or centred on it), fading in and out in 160 ms; with full transitions it also grows a little with a
/// spring (0.9 → 1) each time what it shows changes. `content` nil hides it: the previous text stays during the fade
/// out. `width` and `height` are the container's size: the bubble never leaves it (near the top edge it slides down
/// over the tip). Visual only (VoiceOver reads the values from the chart's label) and transparent to touches.
struct ValueBubble: View {
    let content: BubbleContent?
    let width: CGFloat
    let height: CGFloat
    @Environment(\.musicTransitions) private var transitions
    @State private var last: BubbleContent?
    @State private var bubbleHeight: CGFloat = 0
    /// Bumped when a new content appears with full transitions: replays the growth spring.
    @State private var bounce = 0

    /// Widest bubble: it is moved so it does not leave the container.
    static let maxWidth: CGFloat = 150

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
            // `content` covers the first frame, before onChange records it
            if let shown = last ?? content { bubble(shown).transition(.opacity.animation(StatsMotion.bubbleFade)) }
        }
        .frame(width: max(width, 0), height: max(height, 0))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: content, initial: true) { _, new in
            guard let new else { return }
            last = new
            if transitions == .full { bounce += 1 }
        }
    }

    @ViewBuilder
    private func bubble(_ c: BubbleContent) -> some View {
        let boxWidth = min(Self.maxWidth, max(width, 0))
        let left = min(max(c.x - boxWidth / 2, 0), max(width - boxWidth, 0))
        let wanted = c.centered ? c.bottom - bubbleHeight / 2 : c.bottom
        let bottom = max(0, min(wanted, height - bubbleHeight))
        let anchor: UnitPoint = c.centered ? .center : .bottom
        BubblePill(title: c.title, value: c.value)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bubbleHeight = $0 }
            .keyframeAnimator(initialValue: CGFloat(1), trigger: bounce) { view, scale in
                view.scaleEffect(scale, anchor: anchor)
            } keyframes: { _ in
                KeyframeTrack {
                    MoveKeyframe(CGFloat(0.9))
                    SpringKeyframe(CGFloat(1), duration: 0.3, spring: StatsMotion.bubbleSpring)
                }
            }
            .frame(width: boxWidth)
            .opacity(content == nil ? 0 : 1)
            .animation(StatsMotion.bubbleFade, value: content == nil)
            .offset(x: left, y: -bottom)
    }
}

/// The pill: title 11/600 secondary, value 14/700 tabular, on rgba(30,30,38,0.94) with a hairline border.
private struct BubblePill: View {
    let title: String
    let value: String
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 0) {
            Text(title).font(.sf(11, weight: .semibold)).foregroundStyle(SFTheme.secondaryText(.dark)).lineLimit(1)
            Text(value).font(.sf(14, weight: .bold)).monospacedDigit().foregroundStyle(SFTheme.text(.dark)).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(shape.fill(Color(red: 30 / 255, green: 30 / 255, blue: 38 / 255).opacity(0.94)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1 / displayScale))
    }
}

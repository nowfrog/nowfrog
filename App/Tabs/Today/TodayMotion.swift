import SwiftUI
import NowfrogCore

/// How Today's feed moves (`TodayLayout` decides what is drawn): a card's height changes slide the cards under it
/// instead of jumping; a placeholder crossfades into its card; new cards fade and rise in a cascade. Reduce Motion:
/// crossfades only.

/// Holds its content at an animated height: when the content grows or shrinks the frame follows with a spring
/// (clipped to the card's corners meanwhile), so what is below slides into place. Reports the measured height.
struct TodayAnimatedHeight<Content: View>: View {
    /// Space under it, only while it shows something.
    var gap: CGFloat = 0
    var cornerRadius: CGFloat = 26
    var onHeight: ((CGFloat) -> Void)? = nil
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat?

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                onHeight?(new)
                guard let old = height, abs(old - new) > 0.5 else {
                    if height == nil { height = new }
                    return
                }
                if reduceMotion {
                    height = new
                } else {
                    withAnimation(.spring(duration: 0.42, bounce: 0)) { height = new }
                }
            }
            .frame(height: height, alignment: .top)
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .padding(.bottom, (height ?? 0) > 0.5 ? gap : 0)
    }
}

/// One place of the feed: the card, or its skeleton while its data loads (the same place: the content crossfades in).
struct TodaySlotView<Card: View>: View {
    let slot: TodaySlot
    let onHeight: (CGFloat) -> Void
    @ViewBuilder let card: Card

    var body: some View {
        TodayAnimatedHeight(gap: 14, onHeight: { h in if !slot.isPlaceholder { onHeight(h) } }) {
            ZStack(alignment: .top) {
                switch slot {
                case .placeholder(let c, let height):
                    TodaySkeleton(card: c, height: height)
                        .transition(.opacity.animation(.easeOut(duration: 0.2)))
                case .card:
                    card
                        .transition(.opacity)
                }
            }
        }
    }
}

extension AnyTransition {
    /// A card joining the feed: fades and rises a little with a spring after `delay` (the cascade); leaving, it fades.
    /// Reduce Motion: a fade.
    static func todayCard(delay: Double, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity.animation(.easeInOut(duration: 0.25).delay(delay)) }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 18)).animation(.spring(duration: 0.5, bounce: 0.2).delay(delay)),
            removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top)).animation(.easeOut(duration: 0.22)))
    }
}

/// A card from last time still loading: its icon dimmed and soft grey lines with a shimmer, at the height the card had.
/// Never any of its content (only which card it is).
struct TodaySkeleton: View {
    let card: TodayCard
    let height: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inner = max(0, CGFloat(height) - 32)
        let lines = max(0, min(4, Int((inner - 28 - 12) / 26)))
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TodayCardIcon(card: card)
                    .opacity(0.35)
                bone(width: 104, height: 14)
                Spacer(minLength: 0)
            }
            ForEach(0..<lines, id: \.self) { i in
                bone(width: i == lines - 1 ? 150 : nil, height: 12)
            }
        }
        .modifier(TodayShimmer(active: !reduceMotion))
        .frame(height: inner, alignment: .top)
        .clipped()
        .card()
        .accessibilityElement()
        .accessibilityLabel("\(card.title), loading")
    }

    private func bone(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Color(.tertiarySystemFill))
            .frame(maxWidth: width ?? .infinity)
            .frame(width: width, height: height)
    }
}

/// A soft light band sweeping across the shapes it is put on (driven by the clock: nothing to restart). Off with
/// Reduce Motion.
struct TodayShimmer: ViewModifier {
    let active: Bool
    static let period = 1.6

    func body(content: Content) -> some View {
        if active {
            content
                .overlay {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                        GeometryReader { geo in
                            let band = geo.size.width * 0.5
                            LinearGradient(colors: [.clear, .white.opacity(0.28), .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: band)
                                .offset(x: -band + CGFloat(t) * (geo.size.width + band * 2))
                        }
                    }
                    .mask { content }
                    .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

import NowfrogCore
import SwiftUI

/// Story progress bars of Wrapped (SF `ui/wrapped/StoryBars.tsx`): one per card, full for the cards already seen,
/// empty for the ones to come, in progress for the card on screen. The current bar follows `progress` (0…1) with a
/// 100 ms linear step (the tick interval, so it flows without jumps; none with fade transitions); on a card change
/// the new bar starts fresh, without animating back. Decoration only: VoiceOver reads the position from the touch layer.
struct StoryBars: View {
    let count: Int
    let index: Int
    let progress: Double

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(count, 0), id: \.self) { i in
                StoryTrack(fill: fill(of: i))
                    .id(i == index ? "current-\(index)" : "bar-\(i)")
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func fill(of i: Int) -> Double? {
        if i < index { return 1 }
        if i == index { return progress }
        return nil
    }
}

/// A track (3 pt, white 30 %) with its white fill; `fill` nil = empty.
private struct StoryTrack: View {
    let fill: Double?
    @Environment(\.musicTransitions) private var transitions

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 1.5, style: .circular)
        let p = min(1, max(0, fill ?? 0))
        shape.fill(Color.white.opacity(0.3))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.white)
                    .scaleEffect(x: p, y: 1, anchor: .leading)
                    .opacity(fill == nil ? 0 : 1)
                    .animation(transitions == .fade ? nil : .linear(duration: 0.1), value: p)
            }
            .clipShape(shape)
            .frame(height: 3)
            .frame(maxWidth: .infinity)
    }
}

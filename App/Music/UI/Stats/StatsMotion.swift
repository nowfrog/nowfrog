import NowfrogCore
import SwiftUI

/// Animations of the Stats and Wrapped charts (SF `ui/stats/motion.ts`). Movement animations exist only with `full`
/// transitions: with `fade` (Reduce Motion or Low Power Mode) values jump to their final state and only the enter
/// fade remains.
enum StatsMotion {
    /// Delay between an item and the next one in cascades (bars, cards).
    static let stagger: Double = 0.040
    /// Delay between two neighbouring columns of the mood wave (the curve rises left to right).
    static let waveStagger: Double = 0.012
    /// Bubble disappears on its own after this time.
    static let bubbleHide: Duration = .milliseconds(2500)

    /// Reanimated's default timing curve (ease-in-out quad).
    static func inOutQuad(_ duration: Double) -> Animation { .timingCurve(0.455, 0.03, 0.515, 0.955, duration: duration) }
    /// Ease-out cubic.
    static func outCubic(_ duration: Double) -> Animation { .timingCurve(0.215, 0.61, 0.355, 1, duration: duration) }

    /// Growing bars: quick spring with a hint of bounce (650 ms, damping ratio 0.72).
    static let barSpring: Animation = .interpolatingSpring(duration: 0.65, bounce: 0.28)
    /// Numbers counting up to their value (900 ms ease-out cubic).
    static let count: Animation = outCubic(0.9)
    /// Rings filling up (1100 ms ease-out cubic).
    static let ring: Animation = outCubic(1.1)
    /// Value bubble in and out: opacity only, kept with fade transitions too (160 ms).
    static let bubbleFade: Animation = inOutQuad(0.16)
    /// Slight growth of the bubble as it appears (full transitions only; 300 ms, damping ratio 0.8).
    static let bubbleSpring = Spring(duration: 0.3, bounce: 0.2)
}

/// Cascading entrance of item `index` (SF `enterAt`): `full` fades in rising 14 pt in 350 ms, `fade` only fades in
/// 250 ms; delayed by `StatsMotion.stagger` per position. Plays once per view identity, like a mount animation.
struct StatsEnter: ViewModifier {
    let index: Int
    @Environment(\.musicTransitions) private var transitions
    @State private var shown = false

    private var animation: Animation {
        let delay = Double(max(0, index)) * StatsMotion.stagger
        let base = transitions == .fade ? StatsMotion.inOutQuad(0.25) : StatsMotion.inOutQuad(0.35)
        return base.delay(delay)
    }

    func body(content: Content) -> some View {
        let rise: CGFloat = shown || transitions == .fade ? 0 : 14
        content
            .opacity(shown ? 1 : 0)
            .offset(y: rise)
            .onAppear {
                guard !shown else { return }
                withAnimation(animation) { shown = true }
            }
    }
}

extension View {
    /// SF `entering={enterAt(transitions, index)}`.
    func statsEnter(_ index: Int = 0) -> some View { modifier(StatsEnter(index: index)) }
}

/// JavaScript `Math.round` (halves round up).
func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

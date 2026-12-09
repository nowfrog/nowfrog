import NowfrogCore
import SwiftUI

/// Today's rings like Apple Watch's (SF `ui/stats/Rings.tsx`): three concentric rings (plays, minutes, songs;
/// fractions 0…1 of the goals) filling clockwise from 12 o'clock with round caps, one after the other from the
/// outside (1100 ms ease-out cubic, 120 ms apart). With fade transitions they are at their value at once and fade in.
struct StatsRingsView: View {
    let plays: Double
    let minutes: Double
    let tracks: Double
    let size: CGFloat
    let stroke: CGFloat

    /// Ring colours from the outside: plays, minutes, songs.
    static let colors: [Color] = [Color(hex: 0xFF4D5E), Color(hex: 0x7B2FF7), Color(hex: 0x38E1C6)]
    static let gap: CGFloat = 3

    init(plays: Double, minutes: Double, tracks: Double, size: CGFloat = 132, stroke: CGFloat = 13) {
        self.plays = plays
        self.minutes = minutes
        self.tracks = tracks
        self.size = size
        self.stroke = stroke
    }

    private static func clamp01(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }

    private var values: [Double] { [plays, minutes, tracks].map(Self.clamp01) }

    private var accessibilityText: String {
        let v = values
        return SFText.t("stats.rings.a11y", ["plays": .number(jsRound(v[0] * 100)),
                                             "minutes": .number(jsRound(v[1] * 100)),
                                             "tracks": .number(jsRound(v[2] * 100))])
    }

    var body: some View {
        let v = values
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                let ringSize = size - 2 * CGFloat(i) * (stroke + Self.gap)
                if ringSize > stroke * 2 {
                    StatsRing(index: i, progress: v[i], size: ringSize, stroke: stroke, color: Self.colors[i])
                }
            }
        }
        .frame(width: size, height: size)
        .statsEnter()
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(accessibilityText)
    }
}

/// One ring: animates its shown fraction towards `progress`, delayed by its position.
private struct StatsRing: View {
    let index: Int
    let progress: Double
    let size: CGFloat
    let stroke: CGFloat
    let color: Color
    @Environment(\.musicTransitions) private var transitions
    @State private var shown: Double?

    var body: some View {
        let p = shown ?? (transitions == .fade ? progress : 0)
        RingBody(shown: p, stroke: stroke, color: color)
            .frame(width: size, height: size)
            .onChange(of: progress, initial: true) { _, new in fill(to: new) }
    }

    private func fill(to new: Double) {
        if transitions == .fade {
            shown = new
        } else {
            let delay = Double(index) * StatsMotion.stagger * 3
            withAnimation(StatsMotion.ring.delay(delay)) { shown = new }
        }
    }
}

/// Track in the colour at 20 % and the filled arc with round caps (SF `ProgressRingBody`); the stroke sits inside the
/// frame like a React Native border. Caps hidden while the ring is empty.
private struct RingBody: View, Animatable {
    var shown: Double
    let stroke: CGFloat
    let color: Color

    nonisolated var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    var body: some View {
        let p = min(1, max(0, shown))
        ZStack {
            Circle().strokeBorder(color.opacity(0.2), lineWidth: stroke)
            Circle()
                .inset(by: stroke / 2)
                .trim(from: 0, to: p)
                .stroke(color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(p > 0.001 ? 1 : 0)
        }
        .allowsHitTesting(false)
    }
}

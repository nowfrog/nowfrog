import NowfrogCore
import SwiftUI

/// Sound Waves (SF `src/ui/Waves.tsx`): `count` vertical rounded bars, centred in height, low to high. The levels come
/// from the spectrum loop; every bar is `height` tall and only shrinks with a vertical scale around its centre
/// (waveBarScale), so no layout per frame. `active` must already include effect on, music playing and screen in
/// front: off, the spectrum is not read and the bars fade out (200 ms) while their place stays. At rest a bar is as
/// tall as it is wide. While AutoMix mixes (`rainbow`) the colours flow over the bars (2400 ms a turn, 0.6 of the
/// wheel across them, hsl(h, 90%, 62%)), fading in and out over 500 ms. Decorative: hidden from VoiceOver and touches.
struct WavesView: View {
    let count: Int
    let active: Bool
    let color: Color
    let height: CGFloat
    let barWidth: CGFloat
    let gap: CGFloat
    var rainbow = false
    let hub: SpectrumHub?
    @State private var spectrum: SpectrumConsumer?
    @State private var tint: Double = 0
    @State private var rainbowStart = Date()

    var body: some View {
        let levels = spectrum?.levels ?? []
        TimelineView(.animation(paused: tint == 0 && !rainbow)) { context in
            let phase = context.date.timeIntervalSince(rainbowStart) * 1000 / BeatEffects.rainbowCycleMs
            HStack(spacing: gap) {
                ForEach(0..<count, id: \.self) { i in
                    let level = i < levels.count ? levels[i] : 0
                    Capsule()
                        .fill(color)
                        .overlay(Capsule().fill(Self.hsl(BeatEffects.rainbowHue(phase, Double(i), Double(count)), 0.9, 0.62))
                            .opacity(tint))
                        .frame(width: barWidth, height: height)
                        .scaleEffect(x: 1, y: BeatEffects.waveBarScale(level, Double(barWidth), Double(height)), anchor: .center)
                }
            }
        }
        .frame(height: height)
        .opacity(active ? 1 : 0)
        .animation(.linear(duration: 0.2), value: active)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            if spectrum == nil { spectrum = SpectrumConsumer(bars: count) }
            spectrum?.setEnabled(active, hub: hub)
            tint = rainbow ? 1 : 0
        }
        .onDisappear { spectrum?.setEnabled(false, hub: nil) }
        .onChange(of: active) { _, on in spectrum?.setEnabled(on, hub: hub) }
        .onChange(of: rainbow) { _, on in
            if on { rainbowStart = Date() }
            withAnimation(.linear(duration: BeatEffects.rainbowFadeMs / 1000)) { tint = on ? 1 : 0 }
        }
    }

    /// CSS hsl() → Color.
    static func hsl(_ h: Double, _ s: Double, _ l: Double) -> Color {
        let c = (1 - abs(2 * l - 1)) * s
        let hp = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double) = switch hp {
        case ..<1: (c, x, 0)
        case ..<2: (x, c, 0)
        case ..<3: (0, c, x)
        case ..<4: (0, x, c)
        case ..<5: (x, 0, c)
        default: (c, 0, x)
        }
        let m = l - c / 2
        return Color(red: r + m, green: g + m, blue: b + m)
    }
}

/// Cover Pulse (SF `PulsingCover`, player.tsx): at every beat of the spectrum the cover rises to
/// coverPulseScale(intensity) in 70 ms (ease-out quad) and springs back to 1 ({damping 24, stiffness 320, mass 1}); with
/// Intensity Subtle no pulse, only the glow. The glow (a box like the cover, hidden under it, of which only the
/// colour shadow shows: aurora colour 4, radius 36) goes 0 → 1 in 60 ms and back in 300 ms, opacity
/// glow × (0.35 + 0.45 × intensity) × (1 − flying). Nothing happens while the flying cover is on screen.
struct PulsingCover: ViewModifier {
    let active: Bool
    let intensity: Double
    let color: Color
    let radius: CGFloat
    let flying: Bool
    let hub: SpectrumHub?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spectrum: SpectrumConsumer?
    @State private var pulse: Double = 1
    @State private var glow: Double = 0

    private static let easeOutQuad = (0.25, 0.46, 0.45, 0.94)

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color)
                    .shadow(color: color, radius: 36)
                    .opacity(BeatEffects.coverGlowOpacity(glow, intensity) * (flying ? 0 : 1)))
            .scaleEffect(BeatEffects.pulseWhileFlying(pulse, flying ? 1 : 0))
            .onAppear {
                if spectrum == nil { spectrum = SpectrumConsumer(bars: 0) }   // beats only
                spectrum?.setEnabled(active, hub: hub)
            }
            .onDisappear {
                spectrum?.setEnabled(false, hub: nil)
                pulse = 1   // unmounted (lyrics open): the real cover is back at rest
            }
            .onChange(of: active) { _, on in spectrum?.setEnabled(on, hub: hub) }
            .onChange(of: spectrum?.beat ?? 0) { old, new in
                guard new != old, !flying else { return }
                beat()
            }
    }

    private func beat() {
        let q = Self.easeOutQuad
        let peak = BeatEffects.coverPulseScale(intensity)
        // Reduce Motion (SF ReduceMotion.System): values jump, no animation
        if BeatEffects.pulseVisible(peak) && !reduceMotion {
            withAnimation(.timingCurve(q.0, q.1, q.2, q.3, duration: 0.07)) { pulse = peak } completion: {
                withAnimation(.interpolatingSpring(mass: 1, stiffness: 320, damping: 24)) { pulse = 1 }
            }
        }
        if reduceMotion { return }
        withAnimation(.timingCurve(q.0, q.1, q.2, q.3, duration: 0.06)) { glow = 1 } completion: {
            withAnimation(.timingCurve(q.0, q.1, q.2, q.3, duration: 0.3)) { glow = 0 }
        }
    }
}

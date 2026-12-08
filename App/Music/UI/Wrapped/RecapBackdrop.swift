import NowfrogCore
import SwiftUI

/// Card backdrop (SF `CardBackdrop`): the live aurora with the mesh colours derived from the card's two colours
/// (`Wrapped.cardColors`; AuroraView animates the colour change), still without aurora movement or with the app not
/// active, under a light scrim. With the aurora off: the dark base #0B0B0F with the first colour as a soft blob at the
/// top left, crossfading between cards (450 ms).
struct RecapBackdrop: View {
    let kind: WrappedCardKind
    @Environment(\.musicEffects) private var effects
    @Environment(\.scenePhase) private var phase

    private static let fallbackPair = ["#FF4D5E", "#7B2FF7"]
    /// rgba(8,4,12,0.18) over the aurora.
    private static let scrim = Color(red: 8 / 255, green: 4 / 255, blue: 12 / 255).opacity(0.18)

    private var pair: [String] { Wrapped.cardColors[kind] ?? Self.fallbackPair }

    var body: some View {
        Group {
            if effects.auroraVisible {
                AuroraView(colors: Self.auroraColors(pair), speed: auroraSpeed(effects.intensity),
                           paused: !effects.auroraAnimated || phase != .active)
                    .overlay(Self.scrim)
            } else {
                ZStack {
                    RecapStyle.darkBase
                    RecapBlob(color: Color(hexString: pair.first ?? Self.fallbackPair[0]))
                        .id(kind)
                        .transition(.opacity.animation(.easeInOut(duration: 0.45)))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The nine mesh colours of a card (SF `auroraColors([hexToRgb(first), hexToRgb(second)])`).
    static func auroraColors(_ hexes: [String]) -> [String] {
        Palette.auroraColors(hexes.compactMap(rgb))
    }

    private static func rgb(_ hex: String) -> Palette.Rgb? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let n = UInt32(digits, radix: 16) else { return nil }
        return Palette.Rgb(r: Int((n >> 16) & 255), g: Int((n >> 8) & 255), b: Int(n & 255))
    }
}

/// The mockup's blob: an elliptical radial gradient (radii 95 % × 60 %, centre at 18 % / 16 %) of the colour at
/// alpha C8 fading to transparent.
private struct RecapBlob: View {
    let color: Color

    var body: some View {
        GeometryReader { g in
            let rx = max(1, g.size.width * 0.95)
            let ry = max(1, g.size.height * 0.6)
            let center = UnitPoint(x: 0.18, y: 0.16)
            RadialGradient(colors: [color.opacity(200.0 / 255.0), color.opacity(0)], center: center,
                           startRadius: 0, endRadius: rx)
                .scaleEffect(x: 1, y: ry / rx, anchor: center)
        }
        .clipped()
    }
}

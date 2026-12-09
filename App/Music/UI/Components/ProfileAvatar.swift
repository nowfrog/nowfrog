import NowfrogCore
import SwiftUI
import UIKit

/// Spotifrog profile avatar (SF `ui/ProfileAvatar.tsx`): the round photo (aspect-fill crop) or the name's initial on
/// the accent (`initial` is computed by the caller: "" while the profile is not read yet). With `ringColors` (two or
/// more `#rrggbb`) a gradient ring sits behind it: a bigger circle, a separate layer slowly turning on its own (one
/// turn every 12 s, linear) without touching the photo; still with fade transitions or `paused` (page covered). With
/// `gapColor` a thin band of that colour (the page background) separates ring and photo. Decorative for VoiceOver.
struct ProfileAvatar: View {
    let size: CGFloat
    let initial: String
    let photo: UIImage?
    let ringColors: [String]?
    let paused: Bool
    let ringWidth: CGFloat
    let gapColor: Color?
    let gapWidth: CGFloat

    init(size: CGFloat, initial: String, photo: UIImage?, ringColors: [String]? = nil, paused: Bool = false,
         ringWidth: CGFloat = 3, gapColor: Color? = nil, gapWidth: CGFloat = 3) {
        self.size = size
        self.initial = initial
        self.photo = photo
        self.ringColors = ringColors
        self.paused = paused
        self.ringWidth = ringWidth
        self.gapColor = gapColor
        self.gapWidth = gapWidth
    }

    private var ring: [Color]? {
        guard let ringColors, ringColors.count >= 2 else { return nil }
        return ringColors.map { Color(hexString: $0) }
    }

    var body: some View {
        let ring = ring
        let gap: CGFloat = ring != nil && gapColor != nil ? gapWidth : 0
        let inner = size + gap * 2
        let outer = inner + (ring != nil ? ringWidth * 2 : 0)
        ZStack {
            if let ring { SpinningRing(colors: ring, paused: paused).frame(width: outer, height: outer) }
            if gap > 0, let gapColor { Circle().fill(gapColor).frame(width: inner, height: inner) }
            face
        }
        .frame(width: outer, height: outer)
        .accessibilityHidden(true)
    }

    private var face: some View {
        ZStack {
            if let photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .id(ObjectIdentifier(photo))
                    .transition(.opacity.animation(.easeInOut(duration: 0.2)))
            } else {
                InitialCircle(size: size, initial: initial)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Initial on the dark accent: white, 43 % of the size, heavy; text size scaling capped at 1.2× (SF
/// `maxFontSizeMultiplier`).
private struct InitialCircle: View {
    let size: CGFloat
    let initial: String

    private var fontSize: CGFloat {
        let base = size * 0.43
        return min(UIFontMetrics.default.scaledValue(for: base), base * 1.2)
    }

    var body: some View {
        Circle()
            .fill(SFTheme.darkAccent)
            .frame(width: size, height: size)
            .overlay {
                Text(initial)
                    .font(.system(size: fontSize, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            .clipShape(Circle())
    }
}

/// Circle with a 135° linear gradient turning once every 12 s, linear and endless; still at 0° with fade
/// transitions or `paused`. A turn restarts from 0° when it resumes.
private struct SpinningRing: View {
    let colors: [Color]
    let paused: Bool
    @Environment(\.musicTransitions) private var transitions
    @State private var start = Date()

    static let turn: TimeInterval = 12

    private var still: Bool { transitions == .fade || paused }

    var body: some View {
        let still = still
        let begin = start
        let turn = Self.turn
        let gradient = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: still)) { context in
            let elapsed = context.date.timeIntervalSince(begin)
            let degrees = still ? 0 : elapsed.truncatingRemainder(dividingBy: turn) / turn * 360
            Circle().fill(gradient).rotationEffect(.degrees(degrees))
        }
        .onChange(of: still) { _, now in
            if !now { start = Date() }
        }
    }
}

import NowfrogCore
import SwiftUI

// Shared look, texts and motion of the Wrapped cards (SF `ui/wrapped/cards.tsx`, top part). Light texts on a dark,
// coloured backdrop. With fade transitions (Reduce Motion or Low Power Mode) only fades remain: no turns, bounces,
// waves or wobbles. Every entrance plays once per mount: the screen remounts a card on every card change (`.id`).

/// Colours and measures of the Wrapped mockup (Wrapped.dc.html).
enum RecapStyle {
    static let text = Color.white
    /// The mockup's pinkish secondary text.
    static let soft = Color(hex: 0xFFE0E4)
    /// The mockup's base under the colour blobs.
    static let mockupBase = Color(hex: 0x16081C)
    /// Dark base of Stats and Wrapped with the aurora off.
    static let darkBase = Color(hex: 0x0B0B0F)
    static let right = Color(hex: 0x30C85E)
    static let wrong = Color(hex: 0xFF5A5F)
    /// Light fill of buttons and highlighted rows (the mockup's .glass, without glass).
    static let chip = Color.white.opacity(0.14)
    static let chipBorder = Color.white.opacity(0.24)
    /// Horizontal margin of the cards (mockup: 24).
    static let margin: CGFloat = 24
    static let accent = SFTheme.darkAccent
}

/// Texts shared by the cards (SF cards.tsx helpers).
enum RecapText {
    static func number(_ n: Int) -> String { SFText.formats.number(Double(n)) }

    static func plays(_ n: Int) -> String { SFText.t("stats.plays", ["count": .number(Double(n))]) }

    static func minutes(_ n: Int) -> String { SFText.t("duration.minutes", ["count": .number(Double(n))]) }

    static func pair(_ a: String, _ b: String) -> String { SFText.t("wrapped.pair", ["a": .string(a), "b": .string(b)]) }

    /// «Title · 12 plays».
    static func trackWithPlays(_ r: RankedTrack) -> String { pair(r.track.title, plays(r.plays)) }

    static func artists(_ track: Track) -> String { track.artists.joined(separator: ", ") }

    /// «Title – Artists» for VoiceOver (only the title without artists).
    static func spoken(_ track: Track) -> String {
        if track.artists.isEmpty { return track.title }
        return SFText.t("wrapped.share.trackLine", ["title": .string(track.title), "artists": .string(artists(track))])
    }

    /// Year without thousands separator ("2026").
    static func year(_ y: Int) -> String { Wrapped.yearText(y, translator: SFText.translator) }

    static func dayMonth(_ d: Date) -> String { SFText.formats.dayMonth(d, withYear: false) }

    /// Title of a card in the active language (also for VoiceOver on a card change).
    static func cardTitle(_ kind: WrappedCardKind, year y: Int) -> String {
        if kind == .final { return SFText.t("wrapped.final.title", ["year": .string(year(y))]) }
        // the keys follow the kinds: wrapped.<kind>.title
        return SFText.t("wrapped.\(kind.rawValue).title")
    }
}

// MARK: - easing and loops

/// Animations of the cards (SF POP_SPRING, FADE_TIMING, Reanimated defaults) and the pure curves of the loops.
enum RecapAnim {
    /// SF POP_SPRING: damping 11, stiffness 150, mass 0.9 (overshoots a little: a bounce).
    static let popSpring = Animation.interpolatingSpring(mass: 0.9, stiffness: 150, damping: 11, initialVelocity: 0)
    /// Reanimated ZoomIn.springify().damping(11).stiffness(150).
    static let zoomSpring = Animation.interpolatingSpring(mass: 1, stiffness: 150, damping: 11, initialVelocity: 0)
    /// FADE_TIMING and FadeIn: 320 ms, Reanimated's default ease-in-out quad.
    static let fade = StatsMotion.inOutQuad(0.32)

    static func inQuad(_ x: Double) -> Double { x * x }
    static func outQuad(_ x: Double) -> Double { 1 - (1 - x) * (1 - x) }
    static func inOutQuad(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
    static func outCubic(_ x: Double) -> Double { 1 - pow(1 - x, 3) }

    /// SF useSpin: degrees after `t` seconds. With a spin-up the first turn (ease-out cubic) takes `spinUp`, then the
    /// loop goes from 360 to 720 in two periods (as SF's withRepeat from the spun-up value); without, 360 per period.
    static func spin(_ t: Double, period: Double, spinUp: Double = 0) -> Double {
        guard period > 0 else { return 0 }
        if spinUp > 0 {
            if t < spinUp { return 360 * outCubic(t / spinUp) }
            let loop = ((t - spinUp) / (period * 2)).truncatingRemainder(dividingBy: 1)
            return 360 + 360 * loop
        }
        return 360 * (t / period).truncatingRemainder(dividingBy: 1)
    }

    /// A withSequence of withTiming steps (ease-in-out quad each) from `from`, held at the last value at the end.
    static func steps(_ t: Double, from: Double, _ frames: [(value: Double, duration: Double)]) -> Double {
        var start = from
        var elapsed = t
        for f in frames {
            if elapsed < f.duration {
                let x = f.duration > 0 ? elapsed / f.duration : 1
                return start + (f.value - start) * inOutQuad(x)
            }
            elapsed -= f.duration
            start = f.value
        }
        return start
    }
}

/// Seconds since the view appeared, redrawn every frame unless `paused` (the loops of the cards: SF withRepeat).
struct RecapLoop<Content: View>: View {
    let paused: Bool
    let content: (Double) -> Content
    @State private var start = Date.now

    init(paused: Bool, @ViewBuilder content: @escaping (Double) -> Content) {
        self.paused = paused
        self.content = content
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
            content(paused ? 0 : max(0, context.date.timeIntervalSince(start)))
        }
    }
}

// MARK: - entrances

/// Movement of a 0…1 progress (SF useAppearStyle and the cards' own animated styles): opacity `p × gain`, scale from
/// `scaleFrom`, vertical scale from `scaleYFrom`, turn and offset from their `From` to their `To` values. With fade
/// transitions only the opacity follows `p`; the rest sits at its final value.
struct RecapMotionStyle {
    var gain: Double = 1.5
    var scaleFrom: Double = 1
    var scaleYFrom: Double = 1
    var turnFrom: Double = 0
    var turnTo: Double = 0
    var offsetFrom: CGSize = .zero
    var offsetTo: CGSize = .zero
    var anchor: UnitPoint = .center

    /// SF useAppearStyle(v, transitions, from, turn).
    static func appear(from: Double = 0.6, turn: Double = 0) -> RecapMotionStyle {
        RecapMotionStyle(gain: 1.5, scaleFrom: from, turnFrom: turn)
    }
}

struct RecapMotion: ViewModifier, Animatable {
    var p: Double
    let style: RecapMotionStyle
    let fade: Bool

    nonisolated var animatableData: Double {
        get { p }
        set { p = newValue }
    }

    func body(content: Content) -> some View {
        let q = fade ? 1 : p
        let scale = style.scaleFrom + (1 - style.scaleFrom) * q
        let scaleY = style.scaleYFrom + (1 - style.scaleYFrom) * q
        let turn = style.turnFrom * (1 - q) + style.turnTo * q
        let x = style.offsetFrom.width * (1 - q) + style.offsetTo.width * q
        let y = style.offsetFrom.height * (1 - q) + style.offsetTo.height * q
        let alpha = fade ? p : p * style.gain
        content
            .scaleEffect(x: scale, y: scale * scaleY, anchor: style.anchor)
            .rotationEffect(.degrees(turn), anchor: style.anchor)
            .offset(x: x, y: y)
            .opacity(min(1, max(0, alpha)))
    }
}

/// SF useAppear + a style: a 0 → 1 value after `delay` ms, a spring (slight overshoot) with full transitions, 320 ms
/// with fade.
struct RecapAppear: ViewModifier {
    let delay: Double
    let style: RecapMotionStyle
    @Environment(\.musicTransitions) private var transitions
    @State private var p = 0.0

    func body(content: Content) -> some View {
        content
            .modifier(RecapMotion(p: p, style: style, fade: transitions == .fade))
            .onAppear {
                guard p == 0 else { return }
                let base = transitions == .fade ? RecapAnim.fade : RecapAnim.popSpring
                withAnimation(base.delay(delay / 1000)) { p = 1 }
            }
    }
}

/// SF `rise`: fades in rising 22 pt (520 ms) after `delay` ms; FadeInLeft variant with `dx`. Fade: 320 ms fade only.
struct RecapRise: ViewModifier {
    let delay: Double
    var dx: CGFloat = 0
    var dy: CGFloat = 22
    var duration: Double = 0.52
    @Environment(\.musicTransitions) private var transitions
    @State private var shown = false

    func body(content: Content) -> some View {
        let moving = transitions == .full && !shown
        content
            .offset(x: moving ? dx : 0, y: moving ? dy : 0)
            .opacity(shown ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                let base = transitions == .fade ? RecapAnim.fade : StatsMotion.inOutQuad(duration)
                withAnimation(base.delay(delay / 1000)) { shown = true }
            }
    }
}

/// SF `popIn`: zooms in from nothing with the spring after `delay` ms; fade: 320 ms fade only.
struct RecapPop: ViewModifier {
    let delay: Double
    @Environment(\.musicTransitions) private var transitions
    @State private var shown = false

    func body(content: Content) -> some View {
        let fade = transitions == .fade
        content
            .scaleEffect(fade || shown ? 1 : 0.001)
            .opacity(!fade || shown ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                let base = fade ? RecapAnim.fade : RecapAnim.zoomSpring
                withAnimation(base.delay(delay / 1000)) { shown = true }
            }
    }
}

extension View {
    func recapRise(_ delay: Double = 0) -> some View { modifier(RecapRise(delay: delay)) }
    func recapPop(_ delay: Double = 0) -> some View { modifier(RecapPop(delay: delay)) }
    func recapAppear(_ delay: Double, _ style: RecapMotionStyle) -> some View { modifier(RecapAppear(delay: delay, style: style)) }
}

// MARK: - shared pieces

/// Card title (36/900, tracking −1), rising in.
struct RecapTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.sf(36, weight: .black))
            .tracking(-1)
            .foregroundStyle(RecapStyle.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .recapRise(0)
    }
}

/// Light chip with a hairline border (SF styles.chip / rankRowFirst).
struct RecapChipBackground: ViewModifier {
    let radius: CGFloat
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(RecapStyle.chip, in: shape)
            .overlay(shape.strokeBorder(RecapStyle.chipBorder, lineWidth: 1 / max(1, displayScale)))
    }
}

/// Small centred chip with a text (14/700).
struct RecapChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.sf(14, weight: .bold))
            .foregroundStyle(RecapStyle.text)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .modifier(RecapChipBackground(radius: 16))
    }
}

/// Round photo of an artist; without a photo a monogram with the initial (SF ArtistAvatar).
struct RecapAvatar: View {
    let name: String
    let url: String?
    let size: CGFloat

    private var initial: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? ""
    }

    var body: some View {
        if let url {
            SFArtwork(url: url, size: size, radius: size / 2)
        } else {
            Circle()
                .fill(SFTheme.fill(.dark))
                .frame(width: size, height: size)
                .overlay {
                    Text(initial)
                        .font(.system(size: (size * 0.4).rounded(), weight: .semibold))
                        .foregroundStyle(SFTheme.secondaryText(.dark))
                }
        }
    }
}

/// Common card layout (SF styles.card / center / footer): title, a centred middle taking the space, a centred footer.
struct RecapCard<Center: View, Footer: View>: View {
    let title: String
    let center: Center
    let footer: Footer

    init(title: String, @ViewBuilder center: () -> Center, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.center = center()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 10) {
            RecapTitle(text: title)
            VStack(spacing: 12) { center }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 6) { footer }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
        }
        .padding(.top, 6)
    }
}

/// Footer texts of the cards (SF heroName, heroNameSmall, detail, detailStrong, small).
enum RecapFont {
    static func hero(_ text: String, small: Bool = false) -> some View {
        Text(text)
            .font(.sf(small ? 30 : 40, weight: .black))
            .tracking(small ? -0.8 : -1.2)
            .foregroundStyle(RecapStyle.text)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(small ? 1 : 0.6)
    }

    static func detail(_ text: String, lines: Int? = nil) -> some View {
        Text(text)
            .font(.sf(16, weight: .semibold))
            .foregroundStyle(RecapStyle.soft)
            .multilineTextAlignment(.center)
            .lineLimit(lines)
    }

    static func strong(_ text: String) -> some View {
        Text(text)
            .font(.sf(20, weight: .heavy))
            .tracking(-0.3)
            .foregroundStyle(RecapStyle.text)
            .multilineTextAlignment(.center)
    }

    static func small(_ text: String, lines: Int? = 2) -> some View {
        Text(text)
            .font(.sf(14, weight: .semibold))
            .foregroundStyle(RecapStyle.soft)
            .multilineTextAlignment(.center)
            .lineLimit(lines)
    }

    /// SF styles.unit (22/800).
    static func unit(_ text: String) -> some View {
        Text(text)
            .font(.sf(22, weight: .heavy))
            .tracking(-0.3)
            .foregroundStyle(RecapStyle.soft)
            .multilineTextAlignment(.center)
    }
}

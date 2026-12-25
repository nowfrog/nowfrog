import SwiftUI
import UIKit
import NowfrogCore

/// A theme's colours and type as SwiftUI sees them (the theme itself lives in NowfrogCore).
struct WrappedStyle {
    let theme: any WrappedTheme

    var background: Color { Color(hex: theme.palette.background) }
    var ink: Color { Color(hex: theme.palette.ink) }
    var accent: Color { Color(hex: theme.palette.accent) }
    var muted: Color { Color(hex: theme.palette.muted) }
    var paper: Color { Color(hex: theme.palette.paper) }
    var paperInk: Color { Color(hex: theme.palette.paperInk) }

    var design: Font.Design {
        switch theme.typeface {
        case .serif: return .serif
        case .rounded: return .rounded
        case .monospaced: return .monospaced
        case .standard: return .default
        }
    }

    /// Fixed sizes scaled with Dynamic Type up to a point (the stories are posters, not documents). Big semibold text
    /// is a headline: it takes the theme's headline weight; every size takes its width (SF only).
    func font(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        let w = size >= 24 && weight == .semibold ? headlineWeight : weight
        return .system(size: size, weight: w, design: design).width(width)
    }

    // MARK: Lettering (`WrappedTheme.lettering`)

    var lettering: WrappedLettering { theme.lettering }
    var italicHeadlines: Bool { lettering.italicHeadlines }
    /// Capitals for the headlines (a manifesto, an inscription), else as written.
    var headlineCase: Text.Case? { lettering.uppercaseHeadlines ? .uppercase : nil }
    var eyebrowTracking: CGFloat { CGFloat(lettering.eyebrowTracking) }

    var headlineWeight: Font.Weight {
        switch lettering.headlineWeight {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        }
    }

    var width: Font.Width {
        switch lettering.width {
        case .standard: return .standard
        case .condensed: return .condensed
        case .compressed: return .compressed
        case .expanded: return .expanded
        }
    }
}

/// A painting filling its frame with the subject (`focusX`, `focusY`) kept on screen, slowly drifting closer (Ken
/// Burns) while `moving` (from the start each time it starts moving, back to still at once when it stops); still with
/// Reduce Motion. The image comes decoded from `WrappedPaintingCache` when it is there.
struct WrappedPaintingView: View {
    let painting: WrappedPainting
    var moving = true
    /// Seconds of one drift.
    var duration: Double = 9
    /// Only the painting decoded ahead (the story): nothing over the theme's background until it is ready, then it
    /// fades in. Never a decode on the main thread in the middle of the story.
    var preparedOnly = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        GeometryReader { geo in
            let cache = WrappedPaintingCache.shared
            let image = cache.image(painting.asset) ?? (preparedOnly ? nil : UIImage(named: painting.asset))
            let waiting = image == nil && preparedOnly && !cache.isMissing(painting.asset)
            ZStack {
                if waiting {
                    Color.clear
                } else if let image {
                    let fitted = Self.fill(image.size, in: geo.size, focus: CGPoint(x: painting.focusX, y: painting.focusY))
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.size.width, height: fitted.size.height)
                        .position(x: fitted.center.x, y: fitted.center.y)
                        .scaleEffect(drift ? 1.12 : 1.0, anchor: UnitPoint(x: painting.focusX, y: painting.focusY))
                        .offset(x: drift ? -geo.size.width * 0.02 : 0, y: drift ? -geo.size.height * 0.012 : 0)
                        .transition(.opacity)
                } else {
                    // no image in the bundle: the theme's colours alone
                    LinearGradient(colors: [Color(hex: 0x2E3A55), Color(hex: 0x141A26)], startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(.easeOut(duration: 0.25), value: waiting)
        }
        .onAppear { start() }
        .onChange(of: moving) { start() }
        .accessibilityHidden(true)
    }

    private func start() {
        guard moving, !reduceMotion else {
            // back to still at once (the page is off screen by now)
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { drift = false }
            return
        }
        guard !drift else { return }
        withAnimation(.easeInOut(duration: duration)) { drift = true }
    }

    /// The image scaled to cover `box`, placed so the focus point sits as near the middle as the edges allow.
    static func fill(_ image: CGSize, in box: CGSize, focus: CGPoint) -> (size: CGSize, center: CGPoint) {
        guard image.width > 0, image.height > 0, box.width > 0, box.height > 0 else { return (box, CGPoint(x: box.width / 2, y: box.height / 2)) }
        let scale = max(box.width / image.width, box.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        // where the focus would be with the image's top-left at 0,0; shift it to the middle, clamped to the edges
        let fx = focus.x * size.width, fy = focus.y * size.height
        let originX = min(0, max(box.width - size.width, box.width / 2 - fx))
        let originY = min(0, max(box.height - size.height, box.height / 2 - fy))
        return (size, CGPoint(x: originX + size.width / 2, y: originY + size.height / 2))
    }
}

/// A number that counts up when it appears (`value` animates through the frames); plain with Reduce Motion.
struct WrappedCountingText: View, Animatable {
    var value: Double
    let format: (Int) -> String

    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(format(Int(value.rounded())))
            .monospacedDigit()
    }
}

/// The headline: a leading number ("412 episodes", "4,200 pages") counts up each time its page becomes `active`
/// (back to 0 at once when it stops being), the rest stays.
struct WrappedHeadline: View {
    let text: String
    let font: Font
    let color: Color
    let animate: Bool
    var active = true
    @State private var shown: Double = 0

    var body: some View {
        let parts = Self.split(text)
        Group {
            if let number = parts.number {
                WrappedCountingText(value: shown) { "\(parts.prefix)\(WrappedFormat.number($0))\(parts.suffix)" }
                    .onAppear { count(to: number) }
                    .onChange(of: active) { count(to: number) }
                    .accessibilityLabel(text)
            } else {
                Text(text)
            }
        }
        .font(font)
        .foregroundStyle(color)
        .multilineTextAlignment(.leading)
        .lineLimit(3)
        .minimumScaleFactor(0.6)
    }

    private func count(to number: Int) {
        guard animate else {
            shown = Double(number)
            return
        }
        guard active else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { shown = 0 }
            return
        }
        shown = 0
        withAnimation(.easeOut(duration: 1.3)) { shown = Double(number) }
    }

    /// "+1,234 followers" → ("+", 1234, " followers"); no number at the start → nil.
    static func split(_ s: String) -> (prefix: String, number: Int?, suffix: String) {
        var prefix = ""
        var rest = Substring(s)
        if let first = rest.first, first == "+" || first == "-" {
            prefix = String(first)
            rest = rest.dropFirst()
        }
        let digits = rest.prefix { $0.isNumber || $0 == "," }
        let clean = digits.filter(\.isNumber)
        guard !clean.isEmpty, let n = Int(clean) else { return ("", nil, s) }
        return (prefix, n, String(rest.dropFirst(digits.count)))
    }
}

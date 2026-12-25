import SwiftUI
import UIKit
import WidgetKit
import NowfrogCore

// The new widget kinds (Now, Weeks of life, Time today, Poster, Frog, Tap counters, Now playing, Presence ticker,
// Shelf, Backlog wheel and the Lock Screen gauges) take every visual token from `NewLook`: colours, type, corners and
// the container background. It reads the current `WidgetTheme` (the four styles); when the themes change, this file is
// the one to point at them.

struct NewLook: Sendable {
    let theme: WidgetTheme

    init(_ theme: WidgetTheme) {
        self.theme = theme
    }

    static let classic = NewLook(.classic)

    // MARK: Kind of look

    var isCyber: Bool { theme.isCyber }
    /// Text only: covers become titled cards.
    var textOnly: Bool { theme.isMinimal }
    var isPoster: Bool { theme.isPoster }
    var fullColor: Bool { theme.fullColor }
    var glows: Bool { theme.glows }
    var colorScheme: ColorScheme { theme.colorScheme }

    // MARK: Colours

    var primary: Color { theme.primary }
    var secondary: Color { theme.secondary }
    var tertiary: Color { theme.tertiary }
    /// Times and highlights.
    var accent: Color { theme.accent }
    /// Small labels on the right of a row.
    var tag: Color { theme.tag }
    var warn: Color { theme.warn }
    /// Section labels.
    var label: Color { theme.label }
    var hairline: Color { theme.hairline }
    var chip: Color { theme.chip }
    /// The empty part of a gauge or a bar.
    var track: Color { theme.paper ? Paper.ink.opacity(0.1) : Color.white.opacity(0.14) }
    /// Going well, going up.
    var good: Color { theme.paper ? Paper.ink : (isCyber ? Neon.cyan : WidgetPalette.accent) }
    /// Going down, too much.
    var bad: Color { theme.paper ? Paper.warn : (isCyber ? Neon.magenta : WidgetPalette.warn) }
    /// The second highlight (Cyberpunk yellow).
    var spark: Color { theme.paper ? Paper.ink.opacity(0.7) : (isCyber ? Neon.yellow : Color.white) }
    /// Text over a picture.
    var onPicture: Color { .white }
    var onPictureSecondary: Color { Color.white.opacity(0.8) }
    /// The dark end of the gradient over a picture.
    var shade: Color { isCyber ? Neon.ink : .black }

    func level(_ l: TimeGauge.Level) -> Color {
        switch l {
        case .low: return good
        case .mid: return isCyber ? Neon.yellow : (theme.paper ? Paper.ink : Color(red: 0.98, green: 0.80, blue: 0.25))
        case .high: return isCyber ? Neon.magenta : WidgetPalette.warn
        case .over: return bad
        }
    }

    /// A stable colour for a title (book spines, covers without a picture).
    func tint(_ title: String) -> Color {
        if theme.paper { return Paper.ink.opacity(0.75) }
        if isCyber { return [Neon.magenta, Neon.cyan, Neon.yellow][abs(title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % 3] }
        return WidgetPalette.tint(title)
    }

    func hex(_ s: String?) -> Color? { WidgetPalette.hex(s) }

    // MARK: Type

    func display(_ size: CGFloat) -> Font { theme.display(size) }
    func title(_ size: CGFloat) -> Font { theme.title(size) }
    func body(_ size: CGFloat) -> Font { theme.label(size) }
    func caps(_ size: CGFloat) -> Font { theme.caps(size) }
    /// Numbers that tick (timers, counts): monospaced digits.
    func number(_ size: CGFloat) -> Font { theme.display(size).monospacedDigit() }

    // MARK: Words and shapes

    func kicker(_ text: String) -> String { theme.kicker(text) }
    func headline(_ text: String) -> String { isCyber ? text.uppercased() : text }
    var corner: CGFloat { isCyber ? 3 : 12 }
    var smallCorner: CGFloat { isCyber ? 2 : 6 }
    var tracking: CGFloat { isCyber ? 1.4 : 0.8 }

    // MARK: Background

    @ViewBuilder func background(hero: WidgetItem?) -> some View {
        ThemeBackground(theme: theme, hero: hero)
    }
}

extension EnvironmentValues {
    @Entry var newLook: NewLook = .classic
}

extension View {
    /// The look's glow (Cyberpunk in full colour only).
    @ViewBuilder func newGlow(_ color: Color, _ look: NewLook, radius: CGFloat = 5) -> some View {
        if look.glows {
            self.shadow(color: color.opacity(0.7), radius: radius)
        } else {
            self
        }
    }
}

/// Every new widget's frame: the look in the environment and its container background. The content keeps the
/// system's margins unless the widget turned them off for a full-bleed picture (then it pads itself by `NewInset`).
struct NewShell<Content: View>: View {
    let style: WidgetStyleOption
    var hero: WidgetItem?
    @ViewBuilder let content: Content
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let theme = WidgetTheme(style: style, fullColor: mode == .fullColor)
        let look = NewLook(theme)
        content
            .containerBackground(for: .widget) { look.background(hero: hero) }
            .environment(\.newLook, look)
            .environment(\.widgetTheme, theme)
            .environment(\.colorScheme, look.colorScheme)
    }
}

/// Padding of a full-bleed widget's text and buttons: at least 16 pt from every edge, more on the big sizes, so
/// nothing sits in the rounded corners.
enum NewInset {
    static func edge(_ family: WidgetFamily) -> CGFloat {
        switch family {
        case .systemSmall: return 16
        case .systemMedium: return 18
        default: return 20
        }
    }
}

/// A small section label: "// next_up" in Cyberpunk, "NEXT UP" otherwise.
struct NewKicker: View {
    let text: String
    var symbol: String?
    var color: Color?
    @Environment(\.newLook) private var look

    var body: some View {
        HStack(spacing: 4) {
            if let symbol, !look.isCyber { Image(systemName: symbol) }
            Text(look.kicker(text))
        }
        .font(look.caps(10))
        .tracking(look.tracking)
        .lineLimit(1)
        .foregroundStyle(color ?? look.label)
        .newGlow(color ?? look.label, look, radius: 3)
        .widgetAccentable()
    }
}

/// A picture from the App Group, or a tinted tile with a symbol (and the title) when there is none.
struct NewCover: View {
    let image: String?
    let title: String
    var symbol = "photo"
    var corner: CGFloat?
    var showsTitle = true
    @Environment(\.newLook) private var look

    var body: some View {
        let radius = corner ?? look.corner
        Rectangle()
            .fill(LinearGradient(colors: [look.tint(title), look.tint(title).opacity(0.45)], startPoint: .topLeading,
                                 endPoint: .bottomTrailing))
            .overlay {
                if let ui = WidgetImageFile.load(image) {
                    Image(uiImage: ui)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .scaledToFill()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                        if showsTitle {
                            Text(title)
                                .font(look.title(11))
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.7)
                        }
                    }
                    .foregroundStyle(look.onPicture)
                    .padding(6)
                    .widgetAccentable()
                }
            }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }

    static func symbol(_ kind: WidgetItem.Kind) -> String {
        switch kind {
        case .episode: return "tv"
        case .movie: return "film"
        case .book: return "book.closed"
        case .game: return "gamecontroller"
        case .track, .playlist: return "music.note"
        }
    }
}

/// A full-bleed picture with the shade under the text (full colour only).
struct NewBleed: View {
    let image: String?
    let title: String
    var symbol = "photo"
    @Environment(\.newLook) private var look

    var body: some View {
        ZStack {
            NewCover(image: image, title: title, symbol: symbol, corner: 0, showsTitle: false)
            if look.fullColor {
                LinearGradient(colors: [look.shade.opacity(0.15), look.shade.opacity(0.35), look.shade.opacity(0.92)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

/// A bar from 0 to 1 in the look's colours.
struct NewBar: View {
    let value: Double
    var color: Color?
    var height: CGFloat = 4
    @Environment(\.newLook) private var look

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(look.track)
                Capsule()
                    .fill(color ?? look.accent)
                    .frame(width: max(height, min(1, max(0, value)) * geo.size.width))
                    .opacity(value > 0 ? 1 : 0)
                    .newGlow(color ?? look.accent, look, radius: 3)
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

/// Before the app's first snapshot (the gallery shows sample content instead).
struct NewOpenApp: View {
    let symbol: String
    @Environment(\.newLook) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(look.accent)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text(look.headline("Open nowfrog"))
                .font(look.display(17))
                .foregroundStyle(look.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text("This widget fills in after the app runs once.")
                .font(look.body(11))
                .foregroundStyle(look.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A widget with nothing to show yet.
struct NewEmpty: View {
    let title: String
    let symbol: String
    let text: String
    @Environment(\.newLook) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NewKicker(text: title, symbol: symbol)
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(look.tertiary)
                .widgetAccentable()
            Text(text)
                .font(look.title(13))
                .foregroundStyle(look.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

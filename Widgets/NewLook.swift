import SwiftUI
import UIKit
import WidgetKit
import NowfrogCore

// The new widget kinds (Now, Weeks of life, Time today, Poster, Frog, Tap counters, Now playing, Presence ticker,
// Shelf, Backlog wheel and the Lock Screen gauges) draw the same themes as every other widget (`WidgetTheme.swift`):
// `NewShell` wraps them in `ThemedWidget` (the widget's own theme in Edit Widget, else the app's default) and
// `NewLook` reads the resulting `\.widgetTheme`, giving the new layouts the roles they ask for (good, bad, track,
// the colours over a picture) on top of the theme's colours, type and words.

struct NewLook: Sendable {
    let theme: WidgetTheme

    init(_ theme: WidgetTheme) {
        self.theme = theme
    }

    static let classic = NewLook(.classic)

    // MARK: Kind of look

    var isCyber: Bool { theme.isCyber }
    /// Text only (E-ink, Minimal): covers become titled cards.
    var textOnly: Bool { theme.textOnly }
    var isPoster: Bool { theme.posterLayout }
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
    /// The theme's page colour (the glyph on a filled button).
    var page: Color { theme.fullColor ? theme.pageColor : .black }
    /// The glyph on a button filled with `accent` (cut out of it in the tinted modes: `.knockout`).
    var onAccent: Color { theme.fullColor ? theme.pageColor : .black }
    /// The empty part of a gauge or a bar.
    var track: Color { theme.paper ? theme.primary.opacity(0.1) : Color.white.opacity(0.14) }
    /// Going well, going up.
    var good: Color { theme.paper ? theme.primary : theme.accent }
    /// Going down, too much.
    var bad: Color { theme.warn }
    /// The second highlight (Cyberpunk yellow).
    var spark: Color { theme.paper ? theme.primary.opacity(0.7) : (isCyber && fullColor ? Neon.yellow : theme.highlight) }
    /// Text over a picture.
    var onPicture: Color { .white }
    var onPictureSecondary: Color { Color.white.opacity(0.8) }
    /// The dark end of the gradient over a picture.
    var shade: Color { theme.scrim }

    func level(_ l: TimeGauge.Level) -> Color {
        switch l {
        case .low: return good
        case .mid:
            guard fullColor else { return .white }
            if theme.paper { return theme.primary }
            return isCyber ? Neon.yellow : theme.highlight
        case .high: return isCyber && fullColor ? Neon.magenta : theme.warn
        case .over: return bad
        }
    }

    /// A stable colour for a title (book spines, covers without a picture): the theme's cycle, the title's own tint
    /// where the theme keeps colours.
    func tint(_ title: String) -> Color {
        if theme.paper { return theme.primary.opacity(0.75) }
        let sum = abs(title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) })
        return theme.cycle(sum, own: WidgetPalette.tint(title))
    }

    func hex(_ s: String?) -> Color? { WidgetPalette.hex(s) }

    // MARK: Type

    func display(_ size: CGFloat) -> Font { theme.display(size) }
    /// A long name set big (the wide faces set it smaller or narrower).
    func heading(_ size: CGFloat) -> Font { theme.heading(size) }
    func title(_ size: CGFloat) -> Font { theme.title(size) }
    func body(_ size: CGFloat) -> Font { theme.label(size) }
    func caps(_ size: CGFloat) -> Font { theme.caps(size) }
    /// Numbers that tick (timers, counts): monospaced digits.
    func number(_ size: CGFloat) -> Font { theme.display(size).monospacedDigit() }

    // MARK: Words and shapes

    func kicker(_ text: String) -> String { theme.kicker(text) }
    /// A title the theme's way (capitals where it writes them).
    func headline(_ text: String) -> String { theme.titleText(text) }
    var corner: CGFloat { theme.corner(12) }
    var smallCorner: CGFloat { theme.corner(6) }
    var tracking: CGFloat { theme.tracking(1) }
}

extension EnvironmentValues {
    @Entry var newLook: NewLook = .classic
}

extension View {
    /// The theme's glow (the glowing themes in full colour only), in the colour asked for in Cyberpunk.
    @ViewBuilder func newGlow(_ color: Color, _ look: NewLook, radius: CGFloat = 5) -> some View {
        self.neonGlow(color, look.theme, radius: radius)
    }
}

/// Every new Home Screen widget's frame: `ThemedWidget` (the theme, its background and decorations, `widgetInsets`)
/// with `NewLook` in the environment. Widgets that keep the system margins get their content laid out by
/// `MeasuredPage` (inset by `widgetInsets`, so nothing sits in the rounded corners); the full-bleed ones (a picture
/// edge to edge, margins off) draw to the edges and pad their own text by `widgetInsets`.
struct NewShell<Content: View>: View {
    let theme: WidgetThemeID
    var hero: WidgetItem?
    var date = Date()
    var isFullBleed = false
    @ViewBuilder let content: Content

    var body: some View {
        ThemedWidget(theme: theme, hero: hero, date: date, marginsApplied: !isFullBleed) {
            NewLookScope(isFullBleed: isFullBleed) { content }
        }
    }
}

/// Reads the theme `ThemedWidget` put into the environment and hands the new layouts their `NewLook`.
private struct NewLookScope<Content: View>: View {
    let isFullBleed: Bool
    @ViewBuilder let content: Content
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        Group {
            if isFullBleed {
                content
            } else {
                MeasuredPage { size in
                    content.frame(width: size.width, height: size.height)
                }
            }
        }
        .environment(\.newLook, NewLook(theme))
    }
}

/// A small section label the theme's way: "// next_up" in Cyberpunk, "$ next_up" in Terminal, "NEXT UP" otherwise.
struct NewKicker: View {
    let text: String
    var symbol: String?
    var color: Color?
    @Environment(\.newLook) private var look

    var body: some View {
        HStack(spacing: 4) {
            if let symbol, look.theme.traits.symbols { ThemeSymbol(name: symbol, size: 10) }
            OneOf(WidgetLabels.variants(text).map(look.kicker)) { Text($0).lineLimit(1).minimumScaleFactor(0.85) }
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
                .lineLimit(4)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

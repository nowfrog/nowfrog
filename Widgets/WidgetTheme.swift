import SwiftUI
import WidgetKit
import NowfrogCore

// The looks every widget can take. The pure half of a theme (its id, name, traits, colours and words) is
// `WidgetThemeInfo` in NowfrogCore (`WidgetThemes`); the drawing half is a `WidgetThemeStyle` here (fonts, the page
// behind the content, decorations over it, the Lock Screen's type), found through `WidgetThemeRegistry`.
// The layouts never ask "which theme is this": they read `WidgetTheme` from the environment (`\.widgetTheme`), its
// colours, fonts, words and traits, and the shared pieces below (`ThemedProgress`, `ThemeRule`, `ThemeSymbol`,
// `CheckMark`, `EventMarker`, `.themedPill`) draw each trait.
//
// Adding a theme:
//   1. a `WidgetThemeID` case and its `WidgetThemes.info` entry in NowfrogCore (traits, palette, words);
//   2. a type conforming to `WidgetThemeStyle` (WidgetThemeStyles.swift);
//   3. its line in `WidgetThemeRegistry.style(for:)` and in `WidgetStyleOption` (the Edit Widget menu).
// The compiler points at every switch that needs the new case.
//
// In the tinted and clear Home Screen modes the system drops the background and tints the content by its alpha: every
// theme then draws light neutral text (`fullColor == false`), no glows, no scanlines; covers stay in full colour,
// dimmed where text sits on them, and a glyph on a filled button is cut out of it (`.knockout`) rather than drawn in
// a colour the tint would erase.
//
// Light and Dark Mode: the paper and glass themes follow the system appearance (`WidgetThemes.followsAppearance`, a
// palette for each), the screen themes stay dark. `ThemedWidget` reads the system's `colorScheme` and builds the
// theme for it.

// MARK: - Theme protocol and registry

/// The roles a layout asks fonts for.
enum WidgetFontRole: Sendable {
    /// Big numbers, dates and short words.
    case display
    /// A long name set big (a show, a book, a game, an event or a reminder as the hero): the wide faces are set
    /// smaller or narrower so it wraps like the system font (`WidgetThemes.sizeScale`).
    case headline
    /// Row titles.
    case title
    /// Secondary text, times.
    case label
    /// Small capitals: section labels, tags.
    case caps
}

/// The Lock Screen's text roles (monochrome: the system tints them).
enum WidgetLockRole: Sendable {
    case headline, caption, value
}

/// What a theme's background and decorations may depend on.
struct WidgetThemeContext {
    let theme: WidgetTheme
    /// The widget's hero (its cover is the backdrop of Classic and Poster).
    let hero: WidgetItem?
    /// The timeline entry's date (Aurora's sky, Impressionist's painting of the day).
    let date: Date
    let family: WidgetFamily
}

/// The drawing half of a theme. Everything has a default but `id`, `font` and `background`.
protocol WidgetThemeStyle: Sendable {
    var id: WidgetThemeID { get }
    /// The font for `role` at the size a layout asks for (a style may scale it to its face's proportions).
    func font(_ role: WidgetFontRole, size: CGFloat) -> Font
    /// The page behind the content, full-bleed (the container background).
    @MainActor func background(_ context: WidgetThemeContext) -> AnyView
    /// Drawn over the whole widget, never taking taps (scanlines, HUD brackets); nil for none.
    @MainActor func decoration(_ context: WidgetThemeContext) -> AnyView?
    /// The Lock Screen's fonts.
    func lockFont(_ role: WidgetLockRole) -> Font
}

extension WidgetThemeStyle {
    @MainActor func decoration(_ context: WidgetThemeContext) -> AnyView? { nil }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return .headline
        case .caption: return .caption
        case .value: return .system(size: 20, weight: .bold, design: .rounded)
        }
    }
}

/// Every theme's style, by id. `WidgetThemeRegistry.all` is the Edit Widget order (the new themes, then the 1.0.0 ones).
enum WidgetThemeRegistry {
    static func style(for id: WidgetThemeID) -> any WidgetThemeStyle {
        switch id {
        case .liquidGlass: return LiquidGlassStyle()
        case .cyberpunk: return CyberpunkStyle()
        case .notebook: return NotebookStyle()
        case .terminal: return TerminalStyle()
        case .swiss: return SwissStyle()
        case .pixel: return PixelStyle()
        case .aurora: return AuroraStyle()
        case .impressionist: return ImpressionistStyle()
        case .eink: return EInkStyle()
        case .classic: return ClassicStyle()
        case .minimal: return MinimalStyle()
        case .poster: return PosterStyle()
        }
    }

    static var all: [any WidgetThemeStyle] { WidgetThemeID.allCases.map(style(for:)) }

    /// The theme a widget draws: its own choice in Edit Widget, else the app's default (Settings › Widgets), else
    /// Liquid Glass.
    static func resolve(_ option: WidgetStyleOption) -> WidgetThemeID {
        WidgetThemes.resolve(widget: option.themeID, appDefault: WidgetContainer.defaultThemeID())
    }
}

// MARK: - The theme a view reads

/// The resolved theme of one widget render: the style, its Core info, and whether the system draws it in full colour.
struct WidgetTheme: Sendable {
    let id: WidgetThemeID
    /// False in the tinted and clear Home Screen modes.
    let fullColor: Bool
    let info: WidgetThemeInfo
    let style: any WidgetThemeStyle

    /// The system appearance it is drawn for (the screen themes look the same in both).
    let appearance: WidgetAppearance
    /// The colours for `appearance`.
    let palette: WidgetThemePalette

    init(_ id: WidgetThemeID, fullColor: Bool, appearance: WidgetAppearance = .dark) {
        self.id = id
        self.fullColor = fullColor
        self.appearance = appearance
        self.info = WidgetThemes.info(id)
        self.style = WidgetThemeRegistry.style(for: id)
        self.palette = WidgetThemes.palette(id, appearance)
    }

    static let classic = WidgetTheme(.classic, fullColor: true)

    /// The same theme for text laid over a picture under a dark veil: its Dark Mode colours (light ink).
    var overPicture: WidgetTheme {
        WidgetTheme(id, fullColor: fullColor, appearance: .dark)
    }

    /// The page's colour in full colour (the glyph on a filled button, text on a solid pill).
    var pageColor: Color { Color(hex: palette.background) }

    var traits: WidgetThemeTraits { info.traits }
    var words: WidgetThemeWords { info.words }

    var isCyber: Bool { id == .cyberpunk }
    /// Covers as titled cards (E-ink, Minimal).
    var textOnly: Bool { traits.textOnly }
    /// The Poster layout.
    var posterLayout: Bool { traits.posterLayout }
    /// Neon glows: only in full colour.
    var glows: Bool { traits.glows && fullColor }
    var scanlines: Bool { traits.scanlines && fullColor }
    /// Dark ink on a light page, only in full colour (tinted modes draw on the wallpaper).
    var paper: Bool { WidgetThemes.isLightPage(id, appearance) && fullColor }
    /// The page is light in this appearance (whatever the rendering mode).
    var lightPage: Bool { WidgetThemes.isLightPage(id, appearance) }
    /// A blinking-cursor block after headers (Terminal; static: widgets do not animate in place).
    var showsCursor: Bool { id == .terminal }

    var colorScheme: ColorScheme { paper ? .light : .dark }

    /// How a date header reads: the screen themes "THURSDAY" over "24.12", the paper ones a quiet weekday over a heavy
    /// date, the others a big weekday over the date.
    enum Header { case numeric, dateFirst, weekdayFirst }

    /// The screen themes (Cyberpunk, Terminal, Pixel): lit HUD labels, bracketed tags.
    var isScreen: Bool { header == .numeric }

    var header: Header {
        switch id {
        case .cyberpunk, .terminal, .pixel: return .numeric
        case .notebook, .swiss, .eink, .minimal: return .dateFirst
        case .liquidGlass, .aurora, .impressionist, .classic, .poster: return .weekdayFirst
        }
    }

    /// The dark veil under text laid over a cover: the page's own colour on dark themes, black on the light ones.
    var scrim: Color { lightPage ? .black : Color(hex: palette.background) }

    // MARK: Colours

    private func c(_ hex: UInt32, _ opacity: Double = 1) -> Color { Color(hex: hex).opacity(opacity) }

    var background: Color { fullColor ? c(palette.background) : .clear }
    var primary: Color { fullColor ? c(palette.primary) : .white }
    var secondary: Color { fullColor ? c(palette.secondary) : .white.opacity(0.68) }
    var tertiary: Color { fullColor ? c(palette.tertiary) : .white.opacity(0.45) }
    /// Times and "lit" text.
    var accent: Color { fullColor ? c(palette.accent) : .white }
    /// Times, subtitles and other metadata: lit (`accent`) in the screen themes, `secondary` otherwise.
    var meta: Color {
        switch id {
        case .cyberpunk, .terminal, .pixel: return accent
        default: return secondary
        }
    }
    /// Counts, emphasised tags, the glow behind titles.
    var highlight: Color { fullColor ? c(palette.highlight) : .white }
    /// Due labels and tags.
    var tag: Color { fullColor ? c(palette.tag) : .white.opacity(0.68) }
    var warn: Color { fullColor ? c(palette.warn) : .white }
    /// Section labels ("// watch", "WATCH").
    var label: Color { fullColor ? c(palette.label) : .white.opacity(0.68) }
    var hairline: Color { fullColor ? c(palette.hairline, paper ? 0.12 : 0.12) : .white.opacity(0.12) }
    /// A soft fill behind pills and boxes.
    var chip: Color { paper ? c(palette.primary, 0.07) : .white.opacity(0.14) }
    /// An event without a calendar colour.
    var eventDefault: Color { fullColor ? c(palette.event) : .white }

    /// An event's calendar colour (`#RRGGBB`), or the theme's; ink only in E-ink and Swiss keeps red and black.
    func eventColor(_ hex: String?) -> Color {
        switch id {
        case .eink, .terminal: return eventDefault
        default: return WidgetPalette.hex(hex) ?? eventDefault
        }
    }

    /// The colour of a glow: the one asked for in Cyberpunk, the theme's own lit colour otherwise.
    func glowColor(_ preferred: Color) -> Color { isCyber ? preferred : accent }

    /// A counter's or a cell's colour: the theme's cycle (Cyberpunk's neon trio, Pixel's palette), ink on paper, the
    /// item's own colour otherwise.
    func cycle(_ index: Int, own: Color? = nil) -> Color {
        guard fullColor else { return .white }
        switch id {
        case .cyberpunk: return [c(0xF5F2FF), c(0x00F0FF), c(0xF8E602), c(0xFF2BD6)][abs(index) % 4]
        case .pixel: return [c(0x73EFF7), c(0xFFCD75), c(0xA7F070), c(0xEF7D57)][abs(index) % 4]
        case .terminal: return primary
        case .swiss: return index % 2 == 0 ? primary : accent
        case .eink, .minimal, .notebook: return primary
        case .liquidGlass, .aurora, .impressionist, .classic, .poster: return own ?? primary
        }
    }

    // MARK: Type

    func display(_ size: CGFloat) -> Font { style.font(.display, size: size) }
    /// A long name set big (titles of shows, books, games, events).
    func heading(_ size: CGFloat) -> Font { style.font(.headline, size: size) }
    func title(_ size: CGFloat) -> Font { style.font(.title, size: size) }
    func label(_ size: CGFloat) -> Font { style.font(.label, size: size) }
    func caps(_ size: CGFloat) -> Font { style.font(.caps, size: size) }

    /// Letter spacing for small capitals, `base` scaled by the theme.
    func tracking(_ base: CGFloat = 1) -> CGFloat { base * CGFloat(traits.capsTracking) }

    // MARK: Words

    func kicker(_ text: String) -> String { WidgetThemes.kicker(text, id) }
    func tagText(_ text: String) -> String { WidgetThemes.tag(text, id) }
    func titleText(_ text: String) -> String { WidgetThemes.title(text, id) }
    func count(_ n: Int) -> String { WidgetThemes.count(n, id) }
    func prompt(_ text: String) -> String { WidgetThemes.prompt(text, id) }
    func path(_ section: String, title: String) -> String { WidgetThemes.path(section, title: title, id) }

    /// The largest radius a cover or card of `corner` may have here.
    func corner(_ corner: CGFloat) -> CGFloat {
        traits.cornerCap.map { min(corner, CGFloat($0)) } ?? corner
    }
}

extension Color {
    /// 0xRRGGBB.
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

extension EnvironmentValues {
    @Entry var widgetTheme: WidgetTheme = .classic
}

/// Cyberpunk's neon, used by its style and kept for the views that name it.
enum Neon {
    static let magenta = Color(hex: 0xFF2BD6)
    static let cyan = Color(hex: 0x00F0FF)
    static let yellow = Color(hex: 0xF8E602)
    static let ink = Color(hex: 0x07060D)
    static let text = Color(hex: 0xF5F2FF)
}

extension View {
    /// A glow in the glowing themes, full colour only.
    @ViewBuilder func neonGlow(_ color: Color, _ theme: WidgetTheme, radius: CGFloat = 6) -> some View {
        if theme.glows {
            self.shadow(color: theme.glowColor(color).opacity(0.75), radius: radius)
        } else {
            self
        }
    }

    /// The chromatic glitch of a Cyberpunk cover: a thin cyan and magenta offset.
    @ViewBuilder func chromatic(_ theme: WidgetTheme) -> some View {
        if theme.glows && theme.isCyber {
            self
                .shadow(color: Neon.cyan.opacity(0.75), radius: 0, x: 2, y: 0)
                .shadow(color: Neon.magenta.opacity(0.75), radius: 0, x: -2, y: 0)
        } else {
            self
        }
    }

    /// A small pill around a count or a tag, drawn the theme's way: a soft chip, an outline, a solid block or glass.
    @ViewBuilder func themedPill(_ theme: WidgetTheme, color: Color, horizontal: CGFloat = 8, vertical: CGFloat = 4) -> some View {
        let padded = self.padding(.horizontal, horizontal).padding(.vertical, vertical)
        switch theme.traits.pill {
        case .chip:
            padded.foregroundStyle(color).background(theme.chip, in: .capsule)
        case .outlined:
            padded.foregroundStyle(color)
                .overlay(RoundedRectangle(cornerRadius: theme.corner(6), style: .continuous).strokeBorder(color, lineWidth: 1))
        case .solid:
            padded.foregroundStyle(theme.fullColor ? theme.pageColor : theme.primary)
                .background(theme.fullColor ? color : theme.chip, in: .rect)
        case .glass:
            padded.foregroundStyle(color)
                .background {
                    Capsule().fill(theme.paper ? theme.primary.opacity(0.07) : .white.opacity(theme.fullColor ? 0.16 : 0.12))
                        .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(theme.paper ? 0.9 : 0.55),
                                                                                (theme.paper ? theme.primary : .white).opacity(0.08)],
                                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
                }
        }
    }
}

// MARK: - Background and decorations

/// The theme's container background (dropped by the system in the tinted and clear modes).
struct ThemeBackground: View {
    let theme: WidgetTheme
    /// The cover behind Classic (blurred) and Poster pages without a cover of their own.
    let hero: WidgetItem?
    var date = Date()
    /// Draws the theme's decorations too: when the content keeps the system margins it never covers the background,
    /// so they go here; full-bleed pages draw them over their content instead (`ThemeDecoration`).
    var decorated = false
    @Environment(\.shownFamily) private var family

    var body: some View {
        let context = WidgetThemeContext(theme: theme, hero: hero, date: date, family: family)
        ZStack {
            theme.style.background(context)
            if decorated, let decor = theme.style.decoration(context) {
                decor.allowsHitTesting(false)
            }
        }
    }
}

/// The theme's decorations over a full-bleed page.
struct ThemeDecoration: View {
    let theme: WidgetTheme
    var date = Date()
    @Environment(\.shownFamily) private var family

    var body: some View {
        if let decor = theme.style.decoration(WidgetThemeContext(theme: theme, hero: nil, date: date, family: family)) {
            decor.allowsHitTesting(false)
        }
    }
}

/// Horizontal lines every `spacing` pt: CRT scanlines, notebook rules.
struct Scanlines: Shape {
    var spacing: CGFloat = 3
    var lineHeight: CGFloat = 1
    var offset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        var p = Path()
        var y = rect.minY + offset
        while y < rect.maxY {
            p.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: lineHeight))
            y += spacing
        }
        return p
    }
}

/// A grid of dots every `spacing` pt (Pixel's screen).
struct DotGrid: Shape {
    var spacing: CGFloat = 4
    var dot: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        var p = Path()
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX
            while x < rect.maxX {
                p.addRect(CGRect(x: x, y: y, width: dot, height: dot))
                x += spacing
            }
            y += spacing
        }
        return p
    }
}

/// Two HUD corner brackets, top-left and bottom-right, concentric with the widget's rounded corners
/// (`ContainerRelativeShape`) `WidgetInsets.decorationInset` inside the border, so they follow the curve instead of
/// cutting into it, and stay outside the content.
struct HUDCorners: View {
    var color: Color = Neon.cyan
    var lineWidth: CGFloat = 2

    var body: some View {
        let arm = CGFloat(WidgetInsets.decorationArm)
        ContainerRelativeShape()
            .inset(by: CGFloat(WidgetInsets.decorationInset))
            .strokeBorder(color, lineWidth: lineWidth)
            .mask {
                ZStack {
                    Rectangle()
                        .frame(width: arm, height: arm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    Rectangle()
                        .frame(width: arm, height: arm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
    }
}

/// A thin rule under a header: neon, a hairline, a thick bar or dashes, as the theme draws it.
struct ThemeRule: View {
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        switch theme.traits.rule {
        case .neon:
            LinearGradient(colors: [theme.highlight, theme.accent, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: 1)
                .neonGlow(theme.highlight, theme, radius: 3)
        case .hairline:
            theme.hairline.frame(height: 1)
        case .thick:
            theme.primary.frame(height: 3)
        case .dashed:
            Rectangle()
                .stroke(theme.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(height: 1)
        }
    }
}

/// Progress 0…1 as the theme draws it: the system bar, a capsule, a neon bar, pixel blocks, an ASCII bar, a sharp
/// bar or an outlined e-ink bar.
struct ThemedProgress: View {
    let value: Double
    var height: CGFloat = 4
    @Environment(\.widgetTheme) private var theme

    private var v: Double { max(0, min(1, value)) }

    var body: some View {
        switch theme.traits.progress {
        case .system:
            ProgressView(value: v)
                .tint(theme.warn)
                .widgetAccentable()
        case .ascii:
            let n = Int((v * 10).rounded())
            Text("[" + String(repeating: "#", count: n) + String(repeating: ".", count: 10 - n) + "]")
                .font(theme.label(10))
                .foregroundStyle(theme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(height: max(height, 9), alignment: .leading)
                .widgetAccentable()
        case .blocks:
            HStack(spacing: 1) {
                ForEach(0..<10, id: \.self) { i in
                    Rectangle()
                        .fill(Double(i) < (v * 10).rounded() ? theme.accent : theme.primary.opacity(0.15))
                }
            }
            .frame(height: max(height, 4))
            .widgetAccentable()
        case .capsule, .neon, .bar, .outline:
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(track)
                    Rectangle()
                        .fill(fill)
                        .frame(width: v * geo.size.width)
                        .neonGlow(theme.accent, theme, radius: 4)
                        .widgetAccentable()
                }
            }
            .frame(height: theme.traits.progress == .bar ? max(height, 4) : height)
            .clipShape(.rect(cornerRadius: theme.traits.progress == .capsule ? height / 2 : 0))
            .overlay {
                if theme.traits.progress == .outline {
                    Rectangle().strokeBorder(theme.primary, lineWidth: 1)
                }
            }
        }
    }

    private var track: Color {
        if theme.traits.progress == .outline { return .clear }
        return theme.paper ? theme.primary.opacity(0.1) : Color.white.opacity(0.12)
    }

    private var fill: AnyShapeStyle {
        switch theme.traits.progress {
        case .neon: return AnyShapeStyle(LinearGradient(colors: [theme.highlight, theme.accent], startPoint: .leading,
                                                        endPoint: .trailing))
        case .bar: return AnyShapeStyle(theme.accent)
        default: return AnyShapeStyle(theme.primary)
        }
    }
}

/// A big title the themes draw differently: neon in Cyberpunk, capitals where the theme writes them.
/// `role` `.display` for numbers and short words (they shrink rather than truncate), `.headline` for names (they wrap
/// over `lines`, shrinking a little first).
struct DisplayText: View {
    let text: String
    var size: CGFloat
    var lines = 1
    var color: Color?
    var role = WidgetFontRole.display
    @Environment(\.widgetTheme) private var theme

    init(_ text: String, size: CGFloat, lines: Int = 1, color: Color? = nil, role: WidgetFontRole = .display) {
        self.text = text
        self.size = size
        self.lines = lines
        self.color = color
        self.role = role
    }

    var body: some View {
        Text(theme.titleText(text))
            .font(role == .headline ? theme.heading(size) : theme.display(size))
            .foregroundStyle(color ?? theme.primary)
            .lineLimit(lines)
            .minimumScaleFactor(role == .headline ? 0.75 : 0.4)
            .neonGlow(theme.highlight, theme, radius: 8)
            .widgetAccentable()
    }
}

/// The terminal's cursor after a header: a block in the lit colour (static).
struct CursorMark: View {
    var size: CGFloat = 12
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if theme.showsCursor {
            Rectangle()
                .fill(theme.accent)
                .frame(width: size * 0.55, height: size)
                .neonGlow(theme.accent, theme, radius: 4)
                .widgetAccentable()
                .accessibilityHidden(true)
        }
    }
}

/// An icon: the SF Symbol, or the matching 8×8 pixel glyph in Pixel.
struct ThemeSymbol: View {
    let name: String
    var size: CGFloat = 12
    var weight: Font.Weight = .semibold
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if theme.traits.pixelIcons {
            PixelGlyph(name: name)
                .frame(width: size, height: size)
        } else {
            Image(systemName: name)
                .font(.system(size: size, weight: weight))
        }
    }
}

/// A reminder's check box: a circle, a (glowing) square, "[ ]" or a pixel box.
struct CheckMark: View {
    let size: CGFloat
    let color: Color
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        switch theme.traits.check {
        case .circle:
            Image(systemName: "circle")
                .font(.system(size: size + 3, weight: .medium))
                .foregroundStyle(color)
                .widgetAccentable()
        case .square:
            Rectangle()
                .strokeBorder(color, lineWidth: 1.5)
                .frame(width: size, height: size)
                .neonGlow(color, theme, radius: 5)
                .frame(width: size + 3, height: size + 3)
                .widgetAccentable()
        case .bracket:
            Text("[ ]")
                .font(theme.label(size))
                .foregroundStyle(color)
                .fixedSize()
                .frame(height: size + 3)
                .widgetAccentable()
        case .pixel:
            Rectangle()
                .strokeBorder(color, lineWidth: 2)
                .frame(width: size, height: size)
                .frame(width: size + 3, height: size + 3)
                .widgetAccentable()
        }
    }
}

/// The calendar colour beside an event: a capsule, an outlined square or a bar.
struct EventMarker: View {
    let color: Color
    let size: CGFloat
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        switch theme.traits.marker {
        case .capsule:
            Capsule()
                .fill(theme.paper ? color.opacity(0.85) : color)
                .frame(width: 4, height: size + 6)
                .widgetAccentable()
        case .square:
            Rectangle()
                .strokeBorder(color, lineWidth: 1.5)
                .frame(width: size - 1, height: size - 1)
                .neonGlow(color, theme, radius: 4)
                .widgetAccentable()
        case .bar:
            Rectangle()
                .fill(color)
                .frame(width: 3, height: size + 4)
                .widgetAccentable()
        }
    }
}

/// A full-bleed cover with its title on top (the Poster layout, and the small "poster crop" of the other themes).
struct PosterPage<Extra: View>: View {
    let item: WidgetItem?
    let kicker: String
    let title: String
    var subtitle: String?
    var titleSize: CGFloat = 26
    var titleLines = 3
    var useBackdrop = false
    @ViewBuilder var extra: Extra
    @Environment(\.widgetTheme) private var theme
    @Environment(\.widgetInsets) private var insets

    var body: some View {
        // no picture: the kind's symbol on its own line at the top, the text below it, never on it
        let missing = item.map { !theme.textOnly && CoverArt.isMissing($0, useBackdrop: useBackdrop) } ?? false
        ZStack(alignment: .bottomLeading) {
            if let item {
                CoverArt(item: item, useBackdrop: useBackdrop, corner: 0, showsTitleWhenMissing: false,
                         showsSymbolWhenMissing: false)
            }
            if theme.fullColor {
                // the veil in the page's dark colour (black on the light pages), so white type always reads
                LinearGradient(colors: [.clear, .black.opacity(0.25), theme.overPicture.scrim.opacity(0.9)],
                               startPoint: .top, endPoint: .bottom)
            }
            VStack(alignment: .leading, spacing: 3) {
                if missing, let item {
                    ThemeSymbol(name: CoverArt.symbol(item.kind), size: 20)
                        .foregroundStyle(.white.opacity(0.9))
                        .widgetAccentable()
                    Spacer(minLength: 4)
                }
                OneOf(WidgetLabels.variants(theme.kicker(kicker))) { k in
                    Text(k)
                        .font(theme.caps(10))
                        .tracking(theme.tracking(1.6))
                        .foregroundStyle(theme.isCyber ? Neon.magenta : Color.white.opacity(0.8))
                        .lineLimit(1)
                }
                .widgetAccentable()
                Text(theme.titleText(title))
                    .font(theme.posterLayout ? .system(size: titleSize, weight: .black) : theme.heading(titleSize))
                    .foregroundStyle(.white)
                    .lineLimit(titleLines)
                    .minimumScaleFactor(0.7)
                    .neonGlow(theme.highlight, theme, radius: 8)
                    .layoutPriority(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(theme.label(12))
                        .foregroundStyle(theme.isCyber ? Neon.cyan : Color.white.opacity(0.8))
                        .lineLimit(1)
                }
                extra
            }
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: missing ? CGFloat.infinity : nil, alignment: .bottomLeading)
        }
        .environment(\.widgetTheme, theme.overPicture)
        .environment(\.colorScheme, .dark)
    }
}

extension PosterPage where Extra == EmptyView {
    init(item: WidgetItem?, kicker: String, title: String, subtitle: String? = nil, titleSize: CGFloat = 26,
         titleLines: Int = 3, useBackdrop: Bool = false) {
        self.init(item: item, kicker: kicker, title: title, subtitle: subtitle, titleSize: titleSize, titleLines: titleLines,
                  useBackdrop: useBackdrop, extra: { EmptyView() })
    }
}

// MARK: - Fitting

/// The first of `options` that fits (a long label, then shorter ones): labels give way instead of truncating. The
/// last option is drawn whatever happens.
struct OneOf<Content: View>: View {
    let options: [String]
    @ViewBuilder let content: (String) -> Content

    init(_ options: [String], @ViewBuilder content: @escaping (String) -> Content) {
        self.options = options.isEmpty ? [""] : options
        self.content = content
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(options.enumerated()), id: \.offset) { pair in
                content(pair.element)
            }
        }
    }
}

/// A name in a narrow column, wrapped over `lines` at the first of `sizes` at which its longest word fits the column
/// whole: a word too wide for the column would otherwise be broken inside ("Everythi / ng") rather than shrunk. The
/// last size is drawn whatever happens.
struct FittingTitle: View {
    let text: String
    var lines = 2
    let sizes: [CGFloat]
    let font: (CGFloat) -> Font

    var body: some View {
        // a letter-spaced name ("R O C K S T A R") is one word: one line, shrunk to fit, never broken between letters
        let spaced = WidgetLabels.isLetterSpaced(text)
        let word = WidgetLabels.longestWord(text)
        ViewThatFits(in: .horizontal) {
            ForEach(Array(sizes.enumerated()), id: \.offset) { pair in
                // the candidate's ideal width is the longest word's (the name itself asks for none), so it "fits"
                // exactly when that word fits the column; laid out, the name takes the whole column
                ZStack(alignment: .topLeading) {
                    Text(word).font(font(pair.element)).lineLimit(1).fixedSize().hidden()
                    Text(text)
                        .font(font(pair.element))
                        .lineLimit(spaced ? 1 : lines)
                        .minimumScaleFactor(spaced ? 0.4 : 1)
                        .multilineTextAlignment(.leading)
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }
}

extension View {
    /// In the tinted and clear modes, cuts this glyph out of the shape behind it (the system tints by alpha, so a dark
    /// glyph on a filled button would vanish); full colour draws it as is.
    @ViewBuilder func knockout(_ theme: WidgetTheme) -> some View {
        if theme.fullColor {
            self
        } else {
            self.blendMode(.destinationOut)
        }
    }
}

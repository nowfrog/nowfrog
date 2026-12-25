import SwiftUI
import WidgetKit
import NowfrogCore

// The four looks every Home Screen widget can take (`WidgetStyleOption`, chosen in Edit Widget):
// - Cyberpunk (default): near-black, magenta / cyan / yellow neon, SF Mono text, a wide heavy display face for big
//   numbers and titles, HUD corner brackets, faint scanlines, covers with a thin magenta/cyan offset (chromatic
//   glitch), neon progress bars, "// next_up" labels.
// - Classic: the original look (dark, rounded type, the blurred hero behind).
// - Minimal: light paper, text only (covers become titled paper cards).
// - Poster: a huge cover with the title on top.
// The shared pieces read the theme from the environment, so the same layouts draw every style. In the tinted and
// clear Home Screen modes the system drops the background and tints the content: no glows, no scanlines, light text,
// covers stay in full colour.

enum Neon {
    static let magenta = Color(red: 1.0, green: 0x2B / 255, blue: 0xD6 / 255)
    static let cyan = Color(red: 0, green: 0xF0 / 255, blue: 1.0)
    static let yellow = Color(red: 0xF8 / 255, green: 0xE6 / 255, blue: 0x02 / 255)
    static let ink = Color(red: 0x07 / 255, green: 0x06 / 255, blue: 0x0D / 255)
    static let text = Color(red: 0.96, green: 0.95, blue: 1.0)
}

enum Paper {
    static let background = Color(red: 0xF4 / 255, green: 0xF1 / 255, blue: 0xEA / 255)
    static let ink = Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255)
    static let warn = Color(red: 0xD9 / 255, green: 0x4A / 255, blue: 0x1F / 255)
}

struct WidgetTheme: Sendable {
    var style: WidgetStyleOption
    /// False in the tinted and clear Home Screen modes.
    var fullColor: Bool

    static let classic = WidgetTheme(style: .classic, fullColor: true)

    var isCyber: Bool { style == .cyberpunk }
    var isMinimal: Bool { style == .minimal }
    var isPoster: Bool { style == .poster }
    var isClassic: Bool { style == .classic }
    /// Neon glows and scanlines: only in full colour.
    var glows: Bool { isCyber && fullColor }
    /// Dark ink on paper only in full colour (tinted modes draw on the wallpaper).
    var paper: Bool { isMinimal && fullColor }

    var colorScheme: ColorScheme { paper ? .light : .dark }

    // MARK: Colours

    var primary: Color { paper ? Paper.ink : (isCyber ? Neon.text : .white) }
    var secondary: Color { paper ? Paper.ink.opacity(0.55) : (isCyber ? Neon.text.opacity(0.62) : WidgetPalette.secondary) }
    var tertiary: Color { paper ? Paper.ink.opacity(0.38) : (isCyber ? Neon.text.opacity(0.42) : WidgetPalette.tertiary) }
    /// Times, "glow" text: cyan in Cyberpunk.
    var accent: Color { paper ? Paper.ink : (isCyber ? Neon.cyan : WidgetPalette.accent) }
    /// Due labels and tags: yellow in Cyberpunk.
    var tag: Color { paper ? Paper.ink.opacity(0.45) : (isCyber ? Neon.yellow : WidgetPalette.secondary) }
    /// Overdue: magenta in Cyberpunk.
    var warn: Color { paper ? Paper.warn : (isCyber ? Neon.magenta : WidgetPalette.warn) }
    /// Section labels ("// watch").
    var label: Color { paper ? Paper.ink.opacity(0.45) : (isCyber ? Neon.magenta : WidgetPalette.secondary) }
    var hairline: Color { paper ? Paper.ink.opacity(0.1) : .white.opacity(isCyber ? 0.09 : 0.12) }
    /// A soft fill behind pills and boxes.
    var chip: Color { paper ? Paper.ink.opacity(0.06) : .white.opacity(0.14) }

    /// A counter's or a cell's colour: the neon trio in Cyberpunk, ink on paper, its own colour otherwise.
    func cycle(_ index: Int, own: Color? = nil) -> Color {
        if isCyber { return [Neon.text, Neon.cyan, Neon.yellow, Neon.magenta][abs(index) % 4] }
        if paper { return Paper.ink }
        return own ?? .white
    }

    // MARK: Type

    /// Big numbers and titles: a wide heavy face in Cyberpunk.
    func display(_ size: CGFloat) -> Font {
        switch style {
        case .cyberpunk: return .system(size: size, weight: .heavy).width(.expanded)
        case .classic: return WidgetFonts.display(size)
        case .minimal: return .system(size: size, weight: .heavy)
        case .poster: return .system(size: size, weight: .black)
        }
    }

    func title(_ size: CGFloat) -> Font {
        switch style {
        case .cyberpunk: return .system(size: size, weight: .semibold).monospaced()
        case .classic: return WidgetFonts.title(size)
        case .minimal: return .system(size: size, weight: .medium)
        case .poster: return .system(size: size, weight: .semibold)
        }
    }

    func label(_ size: CGFloat) -> Font {
        switch style {
        case .cyberpunk: return .system(size: size, weight: .regular).monospaced()
        case .classic: return WidgetFonts.label(size)
        case .minimal: return .system(size: size, weight: .regular)
        case .poster: return .system(size: size, weight: .medium)
        }
    }

    func caps(_ size: CGFloat) -> Font {
        switch style {
        case .cyberpunk: return .system(size: size, weight: .bold).monospaced()
        case .classic: return WidgetFonts.caps(size)
        case .minimal: return .system(size: size, weight: .semibold)
        case .poster: return .system(size: size, weight: .heavy)
        }
    }

    // MARK: Words

    /// A section label: "// next_up" in Cyberpunk, "UP NEXT" otherwise.
    func kicker(_ text: String) -> String {
        if isCyber { return "// " + text.lowercased().replacingOccurrences(of: " ", with: "_") }
        return text.uppercased()
    }

    /// A small tag on the right of a row ("TODAY", "18:00"): capitals in Cyberpunk.
    func tagText(_ text: String) -> String { isCyber ? text.uppercased() : text }
}

extension EnvironmentValues {
    @Entry var widgetTheme: WidgetTheme = .classic
}

extension View {
    /// A neon glow in Cyberpunk, full colour only.
    @ViewBuilder func neonGlow(_ color: Color, _ theme: WidgetTheme, radius: CGFloat = 6) -> some View {
        if theme.glows {
            self.shadow(color: color.opacity(0.75), radius: radius)
        } else {
            self
        }
    }

    /// The chromatic glitch of a Cyberpunk cover: a thin cyan and magenta offset.
    @ViewBuilder func chromatic(_ theme: WidgetTheme) -> some View {
        if theme.glows {
            self
                .shadow(color: Neon.cyan.opacity(0.75), radius: 0, x: 2, y: 0)
                .shadow(color: Neon.magenta.opacity(0.75), radius: 0, x: -2, y: 0)
        } else {
            self
        }
    }
}

// MARK: - Background and decorations

/// Each style's container background (dropped by the system in the tinted and clear modes).
struct ThemeBackground: View {
    let theme: WidgetTheme
    /// The cover behind Classic (blurred) and Poster pages without a cover of their own.
    let hero: WidgetItem?
    /// Draws the style's decorations (the Cyberpunk brackets) too: when the content keeps the system margins it never
    /// covers the background, so they go here; full-bleed pages draw them over their content instead.
    var decorated = false

    var body: some View {
        switch theme.style {
        case .classic:
            HeroBackdrop(item: hero)
        case .cyberpunk:
            ZStack {
                Neon.ink
                RadialGradient(colors: [Neon.magenta.opacity(0.22), .clear], center: .topTrailing, startRadius: 0,
                               endRadius: 240)
                LinearGradient(colors: [.clear, .clear, Neon.cyan.opacity(0.07)], startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                if decorated { CyberDecor(theme: theme) }
            }
        case .minimal:
            Paper.background
        case .poster:
            ZStack {
                LinearGradient(colors: [WidgetPalette.deep, WidgetPalette.ink], startPoint: .top, endPoint: .bottom)
                if let image = WidgetImageFile.load(hero?.image ?? hero?.backdrop) {
                    Color.clear
                        .overlay {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                    LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                }
            }
        }
    }
}

/// Horizontal lines every 3 pt: the CRT scanlines.
struct Scanlines: Shape {
    var spacing: CGFloat = 3

    func path(in rect: CGRect) -> Path {
        var p = Path()
        var y = rect.minY
        while y < rect.maxY {
            p.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: 1))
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

/// The Cyberpunk decorations: scanlines (full colour only) and the corner brackets. Drawn over the whole widget: over
/// the content on full-bleed pages, in the container background otherwise. Never takes taps.
struct CyberDecor: View {
    let theme: WidgetTheme

    var body: some View {
        if theme.isCyber {
            ZStack {
                if theme.glows {
                    Scanlines().fill(Color.white.opacity(0.035))
                }
                HUDCorners()
                    .neonGlow(Neon.cyan, theme, radius: 4)
            }
            .allowsHitTesting(false)
        }
    }
}

/// A thin neon line under a header (Cyberpunk), a hairline otherwise.
struct ThemeRule: View {
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if theme.isCyber {
            LinearGradient(colors: [Neon.magenta, Neon.cyan, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: 1)
                .neonGlow(Neon.magenta, theme, radius: 3)
        } else {
            theme.hairline.frame(height: 1)
        }
    }
}

/// Progress 0…1: a neon bar in Cyberpunk, the system bar in Classic, a plain bar otherwise.
struct ThemedProgress: View {
    let value: Double
    var height: CGFloat = 4
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if theme.isClassic {
            ProgressView(value: value)
                .tint(WidgetPalette.warn)
                .widgetAccentable()
        } else {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(theme.paper ? Paper.ink.opacity(0.1) : Color.white.opacity(0.1))
                    Rectangle()
                        .fill(fill)
                        .frame(width: max(0, min(1, value)) * geo.size.width)
                        .neonGlow(Neon.cyan, theme, radius: 4)
                        .widgetAccentable()
                }
            }
            .frame(height: height)
            .clipShape(.rect(cornerRadius: theme.isCyber ? 0 : height / 2))
        }
    }

    private var fill: AnyShapeStyle {
        if theme.isCyber {
            return AnyShapeStyle(LinearGradient(colors: [Neon.magenta, Neon.cyan], startPoint: .leading, endPoint: .trailing))
        }
        return AnyShapeStyle(theme.paper ? Paper.ink : Color.white)
    }
}

/// A big title the styles draw differently: neon in Cyberpunk.
struct DisplayText: View {
    let text: String
    var size: CGFloat
    var lines = 1
    var color: Color?
    @Environment(\.widgetTheme) private var theme

    init(_ text: String, size: CGFloat, lines: Int = 1, color: Color? = nil) {
        self.text = text
        self.size = size
        self.lines = lines
        self.color = color
    }

    var body: some View {
        Text(theme.isCyber ? text.uppercased() : text)
            .font(theme.display(size))
            .foregroundStyle(color ?? theme.primary)
            .lineLimit(lines)
            .minimumScaleFactor(0.6)
            .neonGlow(Neon.magenta, theme, radius: 8)
            .widgetAccentable()
    }
}

/// A full-bleed cover with its title on top (the Poster style, and the small "poster crop" of the other styles).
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
        ZStack(alignment: .bottomLeading) {
            if let item {
                CoverArt(item: item, useBackdrop: useBackdrop, corner: 0, showsTitleWhenMissing: false)
            }
            if theme.fullColor {
                LinearGradient(colors: [.clear, .black.opacity(0.25), (theme.isCyber ? Neon.ink : Color.black).opacity(0.9)],
                               startPoint: .top, endPoint: .bottom)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(theme.kicker(kicker))
                    .font(theme.caps(10))
                    .tracking(theme.isCyber ? 1.6 : 1.4)
                    .foregroundStyle(theme.isCyber ? Neon.magenta : Color.white.opacity(0.8))
                    .lineLimit(1)
                    .widgetAccentable()
                Text(theme.isCyber ? title.uppercased() : title)
                    .font(theme.isPoster ? .system(size: titleSize, weight: .black) : theme.display(titleSize))
                    .foregroundStyle(.white)
                    .lineLimit(titleLines)
                    .minimumScaleFactor(0.55)
                    .neonGlow(Neon.magenta, theme, radius: 8)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(theme.label(12))
                        .foregroundStyle(theme.isCyber ? Neon.cyan : Color.white.opacity(0.8))
                        .lineLimit(1)
                }
                extra
            }
            .padding(insets)
        }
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

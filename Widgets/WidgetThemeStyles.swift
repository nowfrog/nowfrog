import SwiftUI
import UIKit
import WidgetKit
import NowfrogCore

// One `WidgetThemeStyle` per theme: its fonts, the page behind the content, the decorations over it and the Lock
// Screen's type. Colours, traits and words are in NowfrogCore (`WidgetThemes.info`). Bundled fonts (SIL OFL 1.1, in
// Widgets/Fonts with their licenses, listed under UIAppFonts): Patrick Hand (Notebook), VT323 (Terminal, Pixel's text),
// Press Start 2P (Pixel's titles). A missing font falls back to the system's.

extension Bundle {
    /// The bundle holding the widgets' fonts and pictures: the extension's, or the preview renderer's test bundle.
    static var widgetResources: Bundle { Bundle(for: WidgetResourcesToken.self) }
}

private final class WidgetResourcesToken {}

enum BundledFont {
    static let hand = "PatrickHand-Regular"
    static let crt = "VT323-Regular"
    static let pixel = "PressStart2P-Regular"

    static func font(_ name: String, _ size: CGFloat) -> Font { .custom(name, fixedSize: size) }
}

extension WidgetFontRole {
    var core: WidgetTextRole {
        switch self {
        case .display: return .display
        case .headline: return .headline
        case .title: return .title
        case .label: return .label
        case .caps: return .caps
        }
    }
}

extension WidgetThemeStyle {
    /// `size` scaled to the theme's face for `role` (`WidgetThemes.sizeScale`, tested in NowfrogCore).
    func scaled(_ role: WidgetFontRole, _ size: CGFloat) -> CGFloat {
        size * CGFloat(WidgetThemes.sizeScale(id, role.core))
    }
}

// MARK: - Liquid Glass (default)

/// Clear layered glass: a deep tinted pane with a light sheen and soft refractions; in the clear and tinted Home
/// Screen modes the system's own glass takes over (the background is dropped).
struct LiquidGlassStyle: WidgetThemeStyle {
    let id = WidgetThemeID.liquidGlass

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: size, weight: .bold, design: .rounded)
        case .title: return .system(size: size, weight: .semibold, design: .rounded)
        case .label: return .system(size: size, weight: .medium, design: .rounded)
        case .caps: return .system(size: size, weight: .bold, design: .rounded)
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        let light = context.theme.lightPage
        return AnyView(ZStack {
            if light {
                // frosted white glass
                LinearGradient(colors: [Color(hex: 0xF6F9FD), Color(hex: 0xDCE4EE)], startPoint: .topLeading,
                               endPoint: .bottomTrailing)
            } else {
                LinearGradient(colors: [Color(hex: 0x2B3B55), Color(hex: 0x16202F)], startPoint: .topLeading,
                               endPoint: .bottomTrailing)
            }
            if let image = WidgetImageFile.load(context.hero?.image ?? context.hero?.backdrop, maxPixel: WidgetImageSizing.blurredPixels) {
                Color.clear
                    .overlay {
                        Image(uiImage: image).resizable().scaledToFill()
                            .blur(radius: 36, opaque: true)
                            .saturation(1.4)
                            .opacity(light ? 0.28 : 0.55)
                    }
                    .clipped()
                // in Dark Mode a light cover would wash the glass out under white text: keep the glass dark
                if !light { Color(hex: 0x0E1520).opacity(0.42) }
            }
            // refractions
            Circle().fill(Color(hex: light ? 0x7FC8FF : 0x9FE8FF).opacity(light ? 0.18 : 0.22)).frame(width: 180).blur(radius: 50)
                .offset(x: -70, y: -60)
            Circle().fill(Color(hex: light ? 0xB9A4FF : 0xC9B8FF).opacity(light ? 0.16 : 0.20)).frame(width: 200).blur(radius: 60)
                .offset(x: 90, y: 80)
            // the pane: frosted, lighter at the top (milkier in Light Mode, so dark text stays clear of the colours)
            LinearGradient(colors: [.white.opacity(light ? 0.55 : 0.14), .white.opacity(light ? 0.35 : 0.03)],
                           startPoint: .top, endPoint: .bottom)
            // the sheen along the rim, concentric with the corners
            ContainerRelativeShape()
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05), .white.opacity(0.25)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return .system(.headline, design: .rounded)
        case .caption: return .system(.caption, design: .rounded)
        case .value: return .system(size: 20, weight: .bold, design: .rounded)
        }
    }
}

// MARK: - Cyberpunk

/// Near-black, magenta / cyan / yellow neon, SF Mono, a wide heavy display face, a neon horizon grid, HUD corner
/// brackets and faint scanlines.
struct CyberpunkStyle: WidgetThemeStyle {
    let id = WidgetThemeID.cyberpunk

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display: return .system(size: size, weight: .heavy).width(.expanded)
        // names run long: the standard width, a little smaller
        case .headline: return .system(size: scaled(role, size), weight: .heavy)
        case .title: return .system(size: size, weight: .semibold).monospaced()
        case .label: return .system(size: size, weight: .regular).monospaced()
        case .caps: return .system(size: size, weight: .bold).monospaced()
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(ZStack {
            Neon.ink
            RadialGradient(colors: [Neon.magenta.opacity(0.22), .clear], center: .topTrailing, startRadius: 0, endRadius: 240)
            LinearGradient(colors: [.clear, .clear, Neon.cyan.opacity(0.07)], startPoint: .topLeading, endPoint: .bottomTrailing)
            // the horizon grid, low and faint
            GeometryReader { geo in
                Scanlines(spacing: 9, lineHeight: 0.5)
                    .fill(Neon.magenta.opacity(0.10))
                    .frame(height: geo.size.height * 0.32)
                    .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        })
    }

    @MainActor func decoration(_ context: WidgetThemeContext) -> AnyView? {
        AnyView(ZStack {
            if context.theme.scanlines {
                Scanlines().fill(Color.white.opacity(0.035))
            }
            HUDCorners(color: Neon.cyan)
                .neonGlow(Neon.cyan, context.theme, radius: 4)
                .widgetAccentable()
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return .system(size: 15, weight: .bold).monospaced()
        case .caption: return .system(size: 12, weight: .regular).monospaced()
        case .value: return .system(size: 19, weight: .heavy).width(.expanded)
        }
    }
}

// MARK: - Notebook

/// Ivory paper, light blue rules, a red margin line, handwriting (Patrick Hand), ink-blue text.
struct NotebookStyle: WidgetThemeStyle {
    let id = WidgetThemeID.notebook

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        BundledFont.font(BundledFont.hand, scaled(role, size))
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        let light = context.theme.lightPage
        return AnyView(ZStack(alignment: .topLeading) {
            // ivory paper, or dark paper in Dark Mode
            Color(hex: light ? 0xFBF7EC : 0x22211D)
            // ruled lines, the first under the header
            Scanlines(spacing: 22, lineHeight: 0.75, offset: 34).fill(Color(hex: light ? 0x8FB3E0 : 0x4F6A90).opacity(0.45))
            // the margin: a red line close to the left edge
            Rectangle().fill(Color(hex: light ? 0xC8402F : 0xE0705E).opacity(0.45)).frame(width: 1).padding(.leading, 9)
            // paper grain
            LinearGradient(colors: light ? [Color(hex: 0xF3ECDA).opacity(0.0), Color(hex: 0xEFE6CF).opacity(0.6)]
                                         : [Color(hex: 0x2A2823).opacity(0.0), Color(hex: 0x1A1916).opacity(0.6)],
                           startPoint: .top, endPoint: .bottom)
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return BundledFont.font(BundledFont.hand, 18)
        case .caption: return BundledFont.font(BundledFont.hand, 14)
        case .value: return BundledFont.font(BundledFont.hand, 22)
        }
    }
}

// MARK: - Terminal

/// Green phosphor on black (VT323), a faint glow in the middle of the tube, scanlines, a static block cursor after
/// headers. The cursor does not blink: a widget is a still picture between timeline entries, and the SDKs this builds
/// with have no in-place widget animation for it.
struct TerminalStyle: WidgetThemeStyle {
    let id = WidgetThemeID.terminal

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        BundledFont.font(BundledFont.crt, scaled(role, size))
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(ZStack {
            Color(hex: 0x030A04)
            RadialGradient(colors: [Color(hex: 0x41FF6E).opacity(0.12), .clear], center: .center, startRadius: 0, endRadius: 260)
        })
    }

    @MainActor func decoration(_ context: WidgetThemeContext) -> AnyView? {
        guard context.theme.scanlines else { return nil }
        return AnyView(ZStack {
            Scanlines(spacing: 3, lineHeight: 1).fill(Color.black.opacity(0.28))
            // the tube's dark corners
            RadialGradient(colors: [.clear, .black.opacity(0.35)], center: .center, startRadius: 120, endRadius: 320)
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return BundledFont.font(BundledFont.crt, 20)
        case .caption: return BundledFont.font(BundledFont.crt, 16)
        case .value: return BundledFont.font(BundledFont.crt, 26)
        }
    }
}

// MARK: - Swiss

/// Swiss / Bauhaus: white, huge heavy grotesque type, a rigid grid, one red bar; black and red only.
struct SwissStyle: WidgetThemeStyle {
    let id = WidgetThemeID.swiss

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: scaled(role, size), weight: .black).width(.condensed)
        case .title: return .system(size: size, weight: .bold)
        case .label: return .system(size: size, weight: .medium)
        case .caps: return .system(size: size, weight: .heavy)
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        let light = context.theme.lightPage
        return AnyView(ZStack(alignment: .topLeading) {
            // white, or inverted to black in Dark Mode
            light ? Color.white : Color(hex: 0x0A0A0A)
            // the grid: thirds, barely there
            GeometryReader { geo in
                Path { p in
                    for i in 1..<3 {
                        let x = geo.size.width * CGFloat(i) / 3
                        p.addRect(CGRect(x: x, y: 0, width: 0.5, height: geo.size.height))
                    }
                }
                .fill((light ? Color.black : Color.white).opacity(0.07))
            }
            // the red bar on the left edge
            Rectangle().fill(Color(hex: 0xE30613)).frame(width: 6)
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return .system(size: 16, weight: .black)
        case .caption: return .system(size: 12, weight: .medium)
        case .value: return .system(size: 22, weight: .black).width(.condensed)
        }
    }
}

// MARK: - Pixel

/// 8-bit: a dark console palette, a dot-matrix screen, Press Start 2P titles, VT323 text, pixel icons, block bars.
struct PixelStyle: WidgetThemeStyle {
    let id = WidgetThemeID.pixel

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        // Press Start 2P is wide and tall: about two thirds of a system size takes the same room
        case .display, .headline: return BundledFont.font(BundledFont.pixel, max(6, scaled(role, size).rounded()))
        case .caps: return BundledFont.font(BundledFont.pixel, max(6, scaled(role, size).rounded()))
        case .title, .label: return BundledFont.font(BundledFont.crt, scaled(role, size))
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(ZStack {
            Color(hex: 0x1A1C2C)
            DotGrid(spacing: 4, dot: 1).fill(Color.white.opacity(0.05))
            LinearGradient(colors: [Color(hex: 0x29366F).opacity(0.5), .clear], startPoint: .top, endPoint: .center)
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return BundledFont.font(BundledFont.pixel, 10)
        case .caption: return BundledFont.font(BundledFont.crt, 16)
        case .value: return BundledFont.font(BundledFont.pixel, 14)
        }
    }
}

// MARK: - Aurora

/// A sky that follows the time of day (`WidgetAurora`, an entry every hour), with soft glowing lights and frosted pills.
struct AuroraStyle: WidgetThemeStyle {
    let id = WidgetThemeID.aurora

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: size, weight: .bold)
        case .title: return .system(size: size, weight: .semibold)
        case .label: return .system(size: size, weight: .regular)
        case .caps: return .system(size: size, weight: .semibold)
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        let s = WidgetAurora.stops(at: context.date, calendar: .autoupdatingCurrent)
        return AnyView(ZStack {
            LinearGradient(colors: s.all.map(Color.init(hex:)), startPoint: .topLeading, endPoint: .bottomTrailing)
            Ellipse().fill(Color(hex: s.bottom).opacity(0.7)).frame(width: 260, height: 120).blur(radius: 45)
                .rotationEffect(.degrees(-18)).offset(x: 40, y: -40)
            Ellipse().fill(Color(hex: s.top).opacity(0.6)).frame(width: 240, height: 110).blur(radius: 50)
                .rotationEffect(.degrees(12)).offset(x: -60, y: 70)
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.25)], startPoint: .top, endPoint: .bottom)
        })
    }
}

// MARK: - Impressionist

/// This year's Wrapped painting (a different one each day, small copies in the widget's asset catalog) behind a dark
/// veil, serif type in warm paper white.
struct ImpressionistStyle: WidgetThemeStyle {
    let id = WidgetThemeID.impressionist

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: size, weight: .semibold, design: .serif)
        case .title: return .system(size: size, weight: .medium, design: .serif)
        case .label: return .system(size: size, weight: .regular, design: .serif)
        case .caps: return .system(size: size, weight: .semibold, design: .serif)
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        let painting = WidgetImpressionist.painting(on: context.date, calendar: .autoupdatingCurrent)
        return AnyView(ZStack {
            Color(hex: 0x2A2A30)
            if let painting, let image = UIImage(named: WidgetImpressionist.assetName(painting), in: .widgetResources, with: nil) {
                Color.clear
                    .overlay {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                    .clipped()
            }
            // the veil: darker in Dark Mode (`WidgetThemes.veil`)
            LinearGradient(colors: WidgetThemes.veil(.impressionist, context.theme.appearance).map { Color.black.opacity($0) },
                           startPoint: .top, endPoint: .bottom)
        })
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return .system(.headline, design: .serif)
        case .caption: return .system(.caption, design: .serif)
        case .value: return .system(size: 20, weight: .semibold, design: .serif)
        }
    }
}

// MARK: - E-ink

/// Black on white, text only, a book face, hairlines; nothing in colour.
struct EInkStyle: WidgetThemeStyle {
    let id = WidgetThemeID.eink

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: size, weight: .bold, design: .serif)
        case .title: return .system(size: size, weight: .regular, design: .serif)
        case .label: return .system(size: size, weight: .regular, design: .serif)
        case .caps: return .system(size: size, weight: .semibold)
        }
    }

    /// White paper, or a dark e-reader (near-black) in Dark Mode.
    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(Color(hex: context.theme.palette.background))
    }

    func lockFont(_ role: WidgetLockRole) -> Font {
        switch role {
        case .headline: return .system(.headline, design: .serif)
        case .caption: return .system(.caption, design: .serif)
        case .value: return .system(size: 20, weight: .bold, design: .serif)
        }
    }
}

// MARK: - The 1.0.0 looks

/// The original look: dark, rounded type, the hero's cover blurred behind.
struct ClassicStyle: WidgetThemeStyle {
    let id = WidgetThemeID.classic

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return WidgetFonts.display(size)
        case .title: return WidgetFonts.title(size)
        case .label: return WidgetFonts.label(size)
        case .caps: return WidgetFonts.caps(size)
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(HeroBackdrop(item: context.hero, light: context.theme.lightPage))
    }
}

/// Light paper, text only.
struct MinimalStyle: WidgetThemeStyle {
    let id = WidgetThemeID.minimal

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: size, weight: .heavy)
        case .title: return .system(size: size, weight: .medium)
        case .label: return .system(size: size, weight: .regular)
        case .caps: return .system(size: size, weight: .semibold)
        }
    }

    /// Light paper, or its dark counterpart in Dark Mode.
    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(Color(hex: context.theme.palette.background))
    }
}

/// A huge cover with the title on top; the cover dimmed behind the pages without one of their own.
struct PosterStyle: WidgetThemeStyle {
    let id = WidgetThemeID.poster

    func font(_ role: WidgetFontRole, size: CGFloat) -> Font {
        switch role {
        case .display, .headline: return .system(size: size, weight: .black)
        case .title: return .system(size: size, weight: .semibold)
        case .label: return .system(size: size, weight: .medium)
        case .caps: return .system(size: size, weight: .heavy)
        }
    }

    @MainActor func background(_ context: WidgetThemeContext) -> AnyView {
        AnyView(ZStack {
            LinearGradient(colors: [WidgetPalette.deep, WidgetPalette.ink], startPoint: .top, endPoint: .bottom)
            if let image = WidgetImageFile.load(context.hero?.image ?? context.hero?.backdrop, maxPixel: 600) {
                Color.clear
                    .overlay {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                    .clipped()
                LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
            }
        })
    }
}

// MARK: - Pixel icons

/// An 8×8 pixel glyph for the symbols the widgets use (a plain block for the others), drawn as rectangles so it tints
/// like a symbol.
struct PixelGlyph: Shape {
    let name: String

    func path(in rect: CGRect) -> Path {
        let rows = Self.bitmap(name)
        let cell = min(rect.width, rect.height) / 8
        let x0 = rect.midX - cell * 4, y0 = rect.midY - cell * 4
        var p = Path()
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() where ch == "#" {
                p.addRect(CGRect(x: x0 + CGFloat(x) * cell, y: y0 + CGFloat(y) * cell, width: cell, height: cell))
            }
        }
        return p
    }

    static func bitmap(_ name: String) -> [String] {
        switch name {
        case "tv", "play.tv":
            return ["#......#", ".#....#.", "########", "#......#", "#..##..#", "#..###.#", "#......#", "########"]
        case "film":
            return ["########", "#.#..#.#", "########", "#......#", "#......#", "########", "#.#..#.#", "########"]
        case "book", "book.closed":
            return [".######.", "#......#", "#.####.#", "#......#", "#.####.#", "#......#", "########", ".######."]
        case "gamecontroller":
            return ["........", ".######.", "#......#", "#.#..#.#", "###..#.#", "#.#....#", "#......#", ".##..##."]
        case "music.note":
            return ["...#####", "...#...#", "...#...#", "...#...#", ".###.###", "####.###", "####....", ".##....."]
        case "checklist", "checkmark", "checkmark.circle":
            return ["........", ".......#", "......##", "#....##.", "##..##..", ".####...", "..##....", "........"]
        case "calendar":
            return [".#....#.", "########", "#......#", "########", "#.#.#.##", "########", "#.#.#.##", "########"]
        case "plusminus":
            return ["...#....", "...#....", ".#####..", "...#....", "...#....", "........", ".######.", "........"]
        case "sparkles", "sun.max.fill":
            return ["...#....", "...#....", ".#####..", "#######.", ".#####..", "...#...#", "...#..##", "......#."]
        case "exclamationmark.circle.fill":
            return ["..####..", ".##..##.", "##.##.##", "##.##.##", "##.##.##", "##....##", ".##.###.", "..####.."]
        case "pin":
            return ["..####..", ".######.", ".######.", "..####..", "...##...", "...##...", "...#....", "...#...."]
        default:
            return ["........", ".######.", ".#....#.", ".#.##.#.", ".#.##.#.", ".#....#.", ".######.", "........"]
        }
    }
}

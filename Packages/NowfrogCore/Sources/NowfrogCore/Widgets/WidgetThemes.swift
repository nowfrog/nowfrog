import Foundation

/// The widgets' looks: the pure half (ids, names, traits, colours, words), shared by the app (the default theme
/// picker in Settings › Widgets) and the widget extension, which pairs each id with its SwiftUI drawing
/// (`WidgetThemeStyle` in the widget target). Adding a theme: a case here (its raw value is stored in widget
/// configurations and in the app setting, so never rename one), its entry in `WidgetThemes.info`, then its style in
/// the widget target.
public enum WidgetThemeID: String, CaseIterable, Codable, Sendable {
    case liquidGlass, cyberpunk, notebook, terminal, swiss, pixel, aurora, impressionist, eink
    /// The first looks (1.0.0), kept for the widgets already set to them.
    case classic, minimal, poster
}

/// What a layout needs to know about a theme, without drawing anything.
public struct WidgetThemeTraits: Equatable, Sendable {
    /// Covers become titled cards, no pictures (E-ink, Minimal).
    public var textOnly = false
    /// The Poster layout: a huge cover with the title on top, on every kind.
    public var posterLayout = false
    /// Dark ink on a light page (in full colour).
    public var lightPage = false
    /// Titles and big words in capitals.
    public var uppercase = false
    /// Counts written "03".
    public var zeroPadded = false
    /// SF Symbols beside labels (false: words only; Pixel draws its own pixel icons).
    public var symbols = true
    public var pixelIcons = false
    /// Neon glows (full colour only).
    public var glows = false
    /// CRT scanlines over the page (full colour only).
    public var scanlines = false
    /// The largest corner radius a cover or a card may have (nil: as asked).
    public var cornerCap: Double?
    public var check = Check.circle
    public var marker = Marker.capsule
    public var pill = Pill.chip
    public var progress = Progress.capsule
    public var rule = Rule.hairline
    /// Extra letter spacing for small capitals, in points.
    public var capsTracking = 0.8
    /// The page's background is chosen by time of day (Aurora), so the timeline needs an entry every hour.
    public var changesByHour = false

    public enum Check: String, Sendable { case circle, square, bracket, pixel }
    public enum Marker: String, Sendable { case capsule, square, bar }
    public enum Pill: String, Sendable { case chip, outlined, solid, glass }
    public enum Progress: String, Sendable { case system, capsule, neon, blocks, ascii, bar, outline }
    public enum Rule: String, Sendable { case hairline, neon, thick, dashed }

    public init() {}
}

/// A theme's colours as 0xRRGGBB, for the full-colour rendering, in its base appearance (`WidgetThemes.palette(_:_:)`
/// gives the Light or Dark Mode one). (The tinted and clear Home Screen modes ignore them: the system tints the
/// content.)
public struct WidgetThemePalette: Equatable, Sendable {
    /// What the page looks like behind the text (the average of a picture or a gradient).
    public var background: UInt32
    public var primary: UInt32
    public var secondary: UInt32
    public var tertiary: UInt32
    /// Times and other "lit" text.
    public var accent: UInt32
    /// A second highlight: counts, the glow behind titles.
    public var highlight: UInt32
    /// Due labels and tags.
    public var tag: UInt32
    public var warn: UInt32
    /// Section labels.
    public var label: UInt32
    /// Lines and pill fills are drawn from `primary` at low opacity, except where a theme says otherwise.
    public var hairline: UInt32
    /// Events without a calendar colour.
    public var event: UInt32

    public init(background: UInt32, primary: UInt32, secondary: UInt32, tertiary: UInt32, accent: UInt32,
                highlight: UInt32, tag: UInt32, warn: UInt32, label: UInt32, hairline: UInt32, event: UInt32) {
        self.background = background; self.primary = primary; self.secondary = secondary; self.tertiary = tertiary
        self.accent = accent; self.highlight = highlight; self.tag = tag; self.warn = warn; self.label = label
        self.hairline = hairline; self.event = event
    }

    /// Relative luminance (WCAG) of a 0xRRGGBB colour.
    public static func luminance(_ c: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let s = Double(v & 0xff) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c >> 16) + 0.7152 * channel(c >> 8) + 0.0722 * channel(c)
    }

    /// The WCAG contrast ratio between two colours (1…21).
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

/// The words a theme puts on the page.
public struct WidgetThemeWords: Equatable, Sendable {
    public var allClear = "All clear"
    public var allClearToday = "All clear today"
    public var openApp = "Open nowfrog"
    public var markDone = "Done"
    /// Reminder rows say "Overdue" instead of the date when late.
    public var saysOverdue = false
    public var remindersTitle = "Reminders"
    public var agendaTitle = "Agenda"

    public init() {}
}

public struct WidgetThemeInfo: Equatable, Sendable {
    public var id: WidgetThemeID
    /// "Liquid Glass".
    public var name: String
    /// One line in the picker.
    public var summary: String
    public var traits: WidgetThemeTraits
    public var palette: WidgetThemePalette
    public var words: WidgetThemeWords
    /// Kept for widgets already using it; listed after the others.
    public var isLegacy: Bool
}

/// An OFL font bundled with the widgets, credited in Settings › Widgets.
public struct WidgetFontCredit: Equatable, Sendable {
    /// The PostScript name `Font.custom` takes.
    public var postScriptName: String
    public var file: String
    public var family: String
    public var author: String
    public var license: String
    public var licenseFile: String
    public var url: String
}

public enum WidgetThemes {
    /// The default when the app has no setting: Liquid Glass.
    public static let defaultTheme = WidgetThemeID.liquidGlass

    /// The App Group defaults key of the app's default theme (Settings › Widgets).
    public static let defaultsKey = "widgets.theme"

    /// The new themes first, then the 1.0.0 ones.
    public static var all: [WidgetThemeInfo] { WidgetThemeID.allCases.map(info) }

    /// What the picker lists, in order.
    public static var current: [WidgetThemeInfo] { all.filter { !$0.isLegacy } }
    public static var legacy: [WidgetThemeInfo] { all.filter(\.isLegacy) }

    /// A stored id back to a theme; nil for an unknown or empty one.
    public static func theme(id: String?) -> WidgetThemeID? {
        guard let id, !id.isEmpty else { return nil }
        return WidgetThemeID(rawValue: id)
    }

    /// The theme a widget draws: its own choice, else the app's default, else Liquid Glass.
    public static func resolve(widget: WidgetThemeID?, appDefault: String?) -> WidgetThemeID {
        widget ?? theme(id: appDefault) ?? defaultTheme
    }

    // MARK: Words

    /// A section label: "// next_up" (Cyberpunk), "$ next_up" (Terminal), "> NEXT UP" (Pixel), "Next up" (Notebook,
    /// Swiss, Impressionist), "UP NEXT"-style capitals otherwise.
    public static func kicker(_ text: String, _ id: WidgetThemeID) -> String {
        let snake = text.lowercased().replacingOccurrences(of: " ", with: "_")
        switch id {
        case .cyberpunk: return "// " + snake
        case .terminal: return "$ " + snake
        case .pixel: return "> " + text.uppercased()
        case .notebook, .swiss, .impressionist: return text
        case .liquidGlass, .aurora, .eink, .classic, .minimal, .poster: return text.uppercased()
        }
    }

    /// A tag on the right of a row ("TODAY", "18:00").
    public static func tag(_ text: String, _ id: WidgetThemeID) -> String {
        switch id {
        case .cyberpunk, .pixel: return text.uppercased()
        case .terminal: return text.lowercased()
        default: return text
        }
    }

    /// A title as the theme writes it.
    public static func title(_ text: String, _ id: WidgetThemeID) -> String {
        info(id).traits.uppercase ? text.uppercased() : text
    }

    /// A count: "03" where the theme pads, "3" otherwise.
    public static func count(_ n: Int, _ id: WidgetThemeID) -> String {
        info(id).traits.zeroPadded && n >= 0 && n < 10 ? "0\(n)" : "\(n)"
    }

    /// A line typed at a prompt: "> ALL CLEAR" (Cyberpunk, Pixel), "> all clear_" (Terminal), as is otherwise.
    public static func prompt(_ text: String, _ id: WidgetThemeID) -> String {
        switch id {
        case .cyberpunk, .pixel: return "> " + text.uppercased()
        case .terminal: return "> " + text.lowercased()
        default: return text
        }
    }

    /// The header path of a list kind: "nowfrog://reminders" (Cyberpunk), "~/reminders" (Terminal), the title
    /// otherwise.
    public static func path(_ section: String, title: String, _ id: WidgetThemeID) -> String {
        switch id {
        case .cyberpunk: return "nowfrog://" + section
        case .terminal: return "~/" + section
        default: return title
        }
    }

    // MARK: Fonts

    public static let fonts: [WidgetFontCredit] = [
        WidgetFontCredit(postScriptName: "PatrickHand-Regular", file: "PatrickHand-Regular.ttf", family: "Patrick Hand",
                         author: "Patrick Wagesreiter", license: "SIL Open Font License 1.1",
                         licenseFile: "PatrickHand-OFL.txt", url: "https://fonts.google.com/specimen/Patrick+Hand"),
        WidgetFontCredit(postScriptName: "VT323-Regular", file: "VT323-Regular.ttf", family: "VT323",
                         author: "Peter Hull (The VT323 Project Authors)", license: "SIL Open Font License 1.1",
                         licenseFile: "VT323-OFL.txt", url: "https://fonts.google.com/specimen/VT323"),
        WidgetFontCredit(postScriptName: "PressStart2P-Regular", file: "PressStart2P-Regular.ttf", family: "Press Start 2P",
                         author: "CodeMan38 (The Press Start 2P Project Authors)", license: "SIL Open Font License 1.1",
                         licenseFile: "PressStart2P-OFL.txt", url: "https://fonts.google.com/specimen/Press+Start+2P"),
    ]

    /// The bundled fonts a theme uses (for the credits next to it).
    public static func fonts(for id: WidgetThemeID) -> [WidgetFontCredit] {
        switch id {
        case .notebook: return fonts.filter { $0.family == "Patrick Hand" }
        case .terminal: return fonts.filter { $0.family == "VT323" }
        case .pixel: return fonts.filter { $0.family == "Press Start 2P" || $0.family == "VT323" }
        default: return []
        }
    }

    // MARK: The themes

    public static func info(_ id: WidgetThemeID) -> WidgetThemeInfo {
        var t = WidgetThemeTraits()
        var w = WidgetThemeWords()
        let name: String
        let summary: String
        let palette: WidgetThemePalette
        switch id {
        case .liquidGlass:
            name = "Liquid Glass"
            summary = "Clear, layered glass that lets the Home Screen through."
            t.pill = .glass
            t.cornerCap = nil
            palette = WidgetThemePalette(background: 0x1E2A3A, primary: 0xFFFFFF, secondary: 0xD6E0EE, tertiary: 0xA9B6C8,
                                         accent: 0x9FE8FF, highlight: 0xC9B8FF, tag: 0xD6E0EE, warn: 0xFFB27A,
                                         label: 0xC4D0E0, hairline: 0xFFFFFF, event: 0x7FD4FF)
        case .cyberpunk:
            name = "Cyberpunk"
            summary = "Neon magenta and cyan on black, HUD brackets, scanlines."
            t.uppercase = true; t.zeroPadded = true; t.symbols = false; t.glows = true; t.scanlines = true
            t.cornerCap = 4; t.check = .square; t.marker = .square; t.pill = .outlined; t.progress = .neon; t.rule = .neon
            t.capsTracking = 1.4
            w.allClear = "> ALL CLEAR"; w.allClearToday = "> ALL CLEAR"; w.openApp = "BOOT NOWFROG"; w.markDone = "MARK DONE"
            w.saysOverdue = true; w.remindersTitle = "Task_queue"; w.agendaTitle = "Schedule"
            palette = WidgetThemePalette(background: 0x07060D, primary: 0xF5F2FF, secondary: 0xA9A6B5, tertiary: 0x7A7784,
                                         accent: 0x00F0FF, highlight: 0xFF2BD6, tag: 0xF8E602, warn: 0xFF2BD6,
                                         label: 0xFF2BD6, hairline: 0xFFFFFF, event: 0xFF2BD6)
        case .notebook:
            name = "Notebook"
            summary = "Ivory paper, ruled lines and handwriting."
            t.lightPage = true; t.cornerCap = 3; t.check = .square; t.marker = .bar; t.pill = .outlined
            t.progress = .bar; t.rule = .dashed; t.capsTracking = 0.3
            w.allClearToday = "Nothing left today!"
            palette = WidgetThemePalette(background: 0xFBF7EC, primary: 0x1F2A44, secondary: 0x4A5675, tertiary: 0x5F6A86,
                                         accent: 0x2853B8, highlight: 0xC8402F, tag: 0x4A5675, warn: 0xC8402F,
                                         label: 0xC8402F, hairline: 0x8FB3E0, event: 0x2853B8)
        case .terminal:
            name = "Terminal"
            summary = "Green phosphor on black, like an old CRT."
            t.zeroPadded = true; t.symbols = false; t.glows = true; t.scanlines = true; t.cornerCap = 0
            t.check = .bracket; t.marker = .bar; t.pill = .outlined; t.progress = .ascii; t.rule = .dashed; t.capsTracking = 0.5
            w.allClear = "> all clear"; w.allClearToday = "> all clear"; w.openApp = "$ nowfrog --start"; w.markDone = "[ done ]"
            w.saysOverdue = true; w.remindersTitle = "todo.txt"; w.agendaTitle = "cal"
            palette = WidgetThemePalette(background: 0x030A04, primary: 0x41FF6E, secondary: 0x2FC452, tertiary: 0x1F8A39,
                                         accent: 0x8BFFA6, highlight: 0x41FF6E, tag: 0xB8FF6B, warn: 0xFFB000,
                                         label: 0x2FC452, hairline: 0x41FF6E, event: 0x41FF6E)
        case .swiss:
            name = "Swiss"
            summary = "Huge type on a rigid grid: red, black and white."
            t.lightPage = true; t.symbols = false; t.cornerCap = 0; t.check = .square; t.marker = .bar; t.pill = .solid
            t.progress = .bar; t.rule = .thick; t.capsTracking = 0
            palette = WidgetThemePalette(background: 0xFFFFFF, primary: 0x0A0A0A, secondary: 0x3A3A3A, tertiary: 0x707070,
                                         accent: 0xE30613, highlight: 0xE30613, tag: 0x0A0A0A, warn: 0xE30613,
                                         label: 0xE30613, hairline: 0x0A0A0A, event: 0xE30613)
        case .pixel:
            name = "Pixel"
            summary = "8-bit: a pixel font, pixel icons and block bars."
            t.uppercase = true; t.zeroPadded = true; t.symbols = true; t.pixelIcons = true; t.cornerCap = 0
            t.check = .pixel; t.marker = .square; t.pill = .outlined; t.progress = .blocks; t.rule = .dashed
            t.capsTracking = 0
            w.allClear = "> ALL CLEAR!"; w.allClearToday = "> STAGE CLEAR!"; w.openApp = "PRESS START"; w.markDone = "OK!"
            w.remindersTitle = "Quests"; w.agendaTitle = "Schedule"
            palette = WidgetThemePalette(background: 0x1A1C2C, primary: 0xF4F4F4, secondary: 0x94B0C2, tertiary: 0x7C91A8,
                                         accent: 0x73EFF7, highlight: 0xFFCD75, tag: 0xFFCD75, warn: 0xEF7D57,
                                         label: 0xA7F070, hairline: 0x94B0C2, event: 0x41A6F6)
        case .aurora:
            name = "Aurora"
            summary = "Soft gradients that follow the time of day."
            t.pill = .glass; t.changesByHour = true
            palette = WidgetThemePalette(background: 0x1B2450, primary: 0xFFFFFF, secondary: 0xE4E2F5, tertiary: 0xB7B4D6,
                                         accent: 0xB8FFE8, highlight: 0xFFD6F0, tag: 0xE4E2F5, warn: 0xFFC48A,
                                         label: 0xE9E4FF, hairline: 0xFFFFFF, event: 0xB8FFE8)
        case .impressionist:
            name = "Impressionist"
            summary = "This year's Wrapped painting behind your day."
            t.cornerCap = 6; t.capsTracking = 0.6
            palette = WidgetThemePalette(background: 0x2A2A30, primary: 0xFBF6EC, secondary: 0xE6DECF, tertiary: 0xC9C2B4,
                                         accent: 0xF2C48D, highlight: 0xF2A65A, tag: 0xE6DECF, warn: 0xF2A65A,
                                         label: 0xF2C48D, hairline: 0xFBF6EC, event: 0xF2A65A)
        case .eink:
            name = "E-ink"
            summary = "Black on white, text only, like an e-reader."
            t.textOnly = true; t.lightPage = true; t.symbols = false; t.cornerCap = 2; t.check = .square; t.marker = .bar
            t.pill = .outlined; t.progress = .outline; t.rule = .hairline; t.capsTracking = 1
            palette = WidgetThemePalette(background: 0xFFFFFF, primary: 0x000000, secondary: 0x333333, tertiary: 0x595959,
                                         accent: 0x000000, highlight: 0x000000, tag: 0x333333, warn: 0x000000,
                                         label: 0x333333, hairline: 0x000000, event: 0x000000)
        case .classic:
            name = "Classic"
            summary = "The first look: dark, rounded type, the cover blurred behind."
            t.progress = .system
            palette = WidgetThemePalette(background: 0x15171E, primary: 0xFFFFFF, secondary: 0xC0C1C3, tertiary: 0x8E9093,
                                         accent: 0x5CC778, highlight: 0x5CC778, tag: 0xC0C1C3, warn: 0xFF9E42,
                                         label: 0xC0C1C3, hairline: 0xFFFFFF, event: 0x5CC778)
        case .minimal:
            name = "Minimal"
            summary = "Light paper, text only."
            t.textOnly = true; t.lightPage = true; t.cornerCap = 8; t.progress = .capsule
            palette = WidgetThemePalette(background: 0xF4F1EA, primary: 0x111111, secondary: 0x55534F, tertiary: 0x66645F,
                                         accent: 0x111111, highlight: 0x111111, tag: 0x5E5C58, warn: 0xB33A12,
                                         label: 0x5E5C58, hairline: 0x111111, event: 0x2F8A4A)
        case .poster:
            name = "Poster"
            summary = "A huge cover with the title on top."
            t.posterLayout = true
            palette = WidgetThemePalette(background: 0x15171E, primary: 0xFFFFFF, secondary: 0xC0C1C3, tertiary: 0x8E9093,
                                         accent: 0x5CC778, highlight: 0x5CC778, tag: 0xC0C1C3, warn: 0xFF9E42,
                                         label: 0xC0C1C3, hairline: 0xFFFFFF, event: 0x5CC778)
        }
        let legacy: Bool
        switch id {
        case .classic, .minimal, .poster: legacy = true
        default: legacy = false
        }
        return WidgetThemeInfo(id: id, name: name, summary: summary, traits: t, palette: palette, words: w, isLegacy: legacy)
    }
}

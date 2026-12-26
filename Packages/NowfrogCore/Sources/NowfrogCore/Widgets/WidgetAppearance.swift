import Foundation

/// The system appearance a widget is drawn for (Light or Dark Mode on the phone).
public enum WidgetAppearance: String, CaseIterable, Sendable {
    case light, dark
}

/// The roles text is set in, for the type metrics below (the widget target's `WidgetFontRole` maps onto these).
public enum WidgetTextRole: String, CaseIterable, Sendable {
    /// Big numbers, dates and short words.
    case display
    /// A long name set big: a show, a book, a game, an event or a reminder as a hero.
    case headline
    /// Row titles.
    case title
    /// Secondary text, times.
    case label
    /// Small capitals: section labels, tags.
    case caps
}

// The light and dark looks of every theme, and how wide its type runs.
//
// Light pages (Notebook, Swiss, E-ink, Minimal) and the glass ones (Liquid Glass, Classic) follow the system
// appearance: each has a palette for Light Mode and one for Dark Mode. The screen themes (Cyberpunk, Terminal, Pixel),
// Aurora and Poster are dark whatever the appearance; Impressionist keeps its painting and only darkens the veil over
// it in Dark Mode. Every text colour keeps at least 4.5:1 against its page (WCAG AA), primary at least 7:1.
extension WidgetThemes {
    // MARK: Appearance

    /// True when the theme has its own Light and Dark Mode looks.
    public static func followsAppearance(_ id: WidgetThemeID) -> Bool {
        switch id {
        case .liquidGlass, .classic, .minimal, .swiss, .notebook, .eink: return true
        case .cyberpunk, .terminal, .pixel, .aurora, .impressionist, .poster: return false
        }
    }

    /// The appearance `WidgetThemeInfo.palette` is drawn for: light for the paper themes, dark for the others.
    public static func baseAppearance(_ id: WidgetThemeID) -> WidgetAppearance {
        info(id).traits.lightPage ? .light : .dark
    }

    /// The appearance the theme is drawn in when the system is in `system`.
    public static func appearance(_ id: WidgetThemeID, system: WidgetAppearance) -> WidgetAppearance {
        followsAppearance(id) ? system : baseAppearance(id)
    }

    /// Dark ink on a light page in this appearance (full colour).
    public static func isLightPage(_ id: WidgetThemeID, _ system: WidgetAppearance) -> Bool {
        appearance(id, system: system) == .light
    }

    /// The theme's colours in `system` appearance.
    public static func palette(_ id: WidgetThemeID, _ system: WidgetAppearance) -> WidgetThemePalette {
        let shown = appearance(id, system: system)
        if shown == baseAppearance(id) { return info(id).palette }
        switch (id, shown) {
        case (.liquidGlass, .light):
            // frosted white glass, ink-blue text
            return WidgetThemePalette(background: 0xE6ECF4, primary: 0x0E1726, secondary: 0x334052, tertiary: 0x4C5869,
                                      accent: 0x0B5CBF, highlight: 0x5B36C2, tag: 0x334052, warn: 0xA34200,
                                      label: 0x3A4759, hairline: 0x0E1726, event: 0x0B5CBF)
        case (.classic, .light):
            // the cover blurred behind a light veil
            return WidgetThemePalette(background: 0xEEEFF2, primary: 0x111216, secondary: 0x404248, tertiary: 0x585A61,
                                      accent: 0x136C34, highlight: 0x136C34, tag: 0x404248, warn: 0xA84300,
                                      label: 0x404248, hairline: 0x111216, event: 0x136C34)
        case (.minimal, .dark):
            return WidgetThemePalette(background: 0x161513, primary: 0xF2EFE8, secondary: 0xB8B5AE, tertiary: 0x928F89,
                                      accent: 0xF2EFE8, highlight: 0xF2EFE8, tag: 0xA8A59F, warn: 0xFF8A5C,
                                      label: 0xA8A59F, hairline: 0xFFFFFF, event: 0x6FD08A)
        case (.swiss, .dark):
            // inverted: white type on black, the red lifted to keep its contrast
            return WidgetThemePalette(background: 0x0A0A0A, primary: 0xFFFFFF, secondary: 0xC9C9C9, tertiary: 0x9C9C9C,
                                      accent: 0xFF3B30, highlight: 0xFF3B30, tag: 0xFFFFFF, warn: 0xFF3B30,
                                      label: 0xFF3B30, hairline: 0xFFFFFF, event: 0xFF3B30)
        case (.notebook, .dark):
            // dark paper, light ink
            return WidgetThemePalette(background: 0x22211D, primary: 0xF1EAD8, secondary: 0xD2C9B4, tertiary: 0xA89F8B,
                                      accent: 0x9DBDFF, highlight: 0xFF8F7A, tag: 0xD2C9B4, warn: 0xFF8F7A,
                                      label: 0xFF8F7A, hairline: 0x6F8DB8, event: 0x9DBDFF)
        case (.eink, .dark):
            // a dark e-reader: light grey on near-black
            return WidgetThemePalette(background: 0x0F0F0F, primary: 0xDADADA, secondary: 0xB5B5B5, tertiary: 0x8E8E8E,
                                      accent: 0xDADADA, highlight: 0xDADADA, tag: 0xB5B5B5, warn: 0xDADADA,
                                      label: 0xB5B5B5, hairline: 0xDADADA, event: 0xDADADA)
        default:
            return info(id).palette
        }
    }

    /// The text colours of a palette (every one is drawn as text somewhere), for the contrast checks.
    public static func textColors(_ p: WidgetThemePalette) -> [(name: String, color: UInt32)] {
        [("primary", p.primary), ("secondary", p.secondary), ("tertiary", p.tertiary), ("accent", p.accent),
         ("tag", p.tag), ("warn", p.warn), ("label", p.label)]
    }

    /// The veil over a picture behind the whole page (Impressionist's painting), top, middle and bottom opacities of
    /// black: darker in Dark Mode.
    public static func veil(_ id: WidgetThemeID, _ system: WidgetAppearance) -> [Double] {
        switch (id, system) {
        case (.impressionist, .dark): return [0.6, 0.74, 0.86]
        case (.impressionist, .light): return [0.45, 0.62, 0.78]
        default: return [0.35, 0.55, 0.75]
        }
    }

    // MARK: Type metrics

    /// How much a theme scales the size a layout asks for, per role, so its face takes about the room the system
    /// font would (Press Start 2P is a square block per letter, VT323 is narrow and small, Patrick Hand light).
    public static func sizeScale(_ id: WidgetThemeID, _ role: WidgetTextRole) -> Double {
        switch id {
        case .pixel:
            switch role {
            case .display: return 0.62
            // long names: smaller still, so a title wraps like the system font's instead of running out of room
            case .headline: return 0.56
            case .caps: return 0.7
            case .title, .label: return 1.3
            }
        case .terminal: return 1.3
        case .notebook:
            switch role {
            case .display, .caps, .headline: return 1.15
            case .title: return 1.12
            case .label: return 1.1
            }
        case .swiss: return role == .display || role == .headline ? 1.12 : 1
        case .cyberpunk:
            // the wide display face is for numbers and dates; long names use the standard width, a little smaller
            return role == .headline ? 0.88 : 1
        default: return 1
        }
    }

    /// The average advance of a theme's face for `role`, as a fraction of the font size, for mixed-case text
    /// (measured on the bundled fonts; estimates of SF's for the system faces).
    public static func glyphWidth(_ id: WidgetThemeID, _ role: WidgetTextRole) -> Double {
        switch id {
        case .pixel: return role == .title || role == .label ? 0.40 : 1.0
        case .terminal: return 0.40
        case .notebook: return 0.37
        case .cyberpunk:
            switch role {
            case .display: return 0.68 // heavy, expanded
            case .headline: return 0.55 // heavy
            case .title, .label, .caps: return 0.60 // SF Mono
            }
        case .swiss: return role == .display || role == .headline ? 0.43 : 0.52 // condensed black
        case .eink, .impressionist: return 0.52 // serif
        default:
            switch role {
            case .display, .headline, .caps: return 0.55
            case .title: return 0.52
            case .label: return 0.50
            }
        }
    }

    /// True when the theme writes `role` in capitals (wider in a proportional face).
    public static func setsCapitals(_ id: WidgetThemeID, _ role: WidgetTextRole) -> Bool {
        switch role {
        case .caps: return true
        case .display, .headline: return info(id).traits.uppercase
        case .title, .label: return false
        }
    }

    /// About how wide `text` runs at `size` in the theme's face for `role`, in points.
    public static func estimatedWidth(_ text: String, size: Double, _ id: WidgetThemeID, _ role: WidgetTextRole) -> Double {
        let monospaced = id == .pixel || id == .terminal || (id == .cyberpunk && role != .display && role != .headline)
        let capitals = setsCapitals(id, role) && !monospaced ? 1.25 : 1
        return Double(text.count) * size * sizeScale(id, role) * glyphWidth(id, role) * capitals
    }

    /// About how tall one line of the theme's face for `role` is at `size`, in points (ascent plus descent: Patrick
    /// Hand runs tall, VT323 and Press Start 2P are exactly one em, SF about 1.19).
    public static func estimatedLineHeight(size: Double, _ id: WidgetThemeID, _ role: WidgetTextRole) -> Double {
        let face: Double
        switch id {
        case .notebook: face = 1.36
        case .terminal: face = 1.0
        case .pixel: face = 1.0
        default: face = 1.19
        }
        return (size * sizeScale(id, role) * face).rounded(.up)
    }

    /// How many lines `text` needs at `size` in a box `width` wide (word wrapping is estimated: a line holds what fits
    /// of its width, less a little for the ragged edge).
    public static func estimatedLines(_ text: String, width: Double, size: Double, _ id: WidgetThemeID,
                                      _ role: WidgetTextRole) -> Int {
        guard width > 0, !text.isEmpty else { return text.isEmpty ? 0 : 1 }
        let usable = width * 0.9
        return max(1, Int((estimatedWidth(text, size: size, id, role) / usable).rounded(.up)))
    }
}

/// Labels that give way before the values next to them: the longest wording first, then shorter ones down to the
/// essential, so a layout shows the first that fits (`ViewThatFits`) instead of truncating.
public enum WidgetLabels {
    /// The longest word of a name ("Xenoblade Chronicles 2: Torna" → "Chronicles"): a caption's size has to let it fit
    /// its column, or the line would break inside it ("Everythi / ng"). Empty for an empty name.
    /// A letter-spaced name ("R O C K S T A R") counts as one word, the whole name: it must not wrap between its letters.
    public static func longestWord(_ text: String) -> String {
        if isLetterSpaced(text) { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return words(text).max(by: { $0.count < $1.count }) ?? ""
    }

    /// A name written with a space between its letters ("R O C K S T A R", "A N E M O I A", "S U M M E R 2 4"): three
    /// or more parts, nearly all of them a single character. It reads as one word, so it keeps to one line and shrinks
    /// to fit rather than breaking between letters.
    public static func isLetterSpaced(_ text: String) -> Bool {
        let parts = words(text)
        guard parts.count >= 3 else { return false }
        let single = parts.filter { $0.count == 1 }.count
        // "R O C K  S T A R" or "W E E K E N D 24": a stray longer part is still letter spacing
        return single * 4 >= parts.count * 3 && parts.allSatisfy { $0.count <= 3 }
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\u{00A0}" }).map(String.init)
    }

    /// "Reading · 42%" → ["Reading · 42%", "42%"]; "Next up · Tonight's pick" → [… , "Next up"]; "Tonight's pick" →
    /// [… , "Tonight"]; anything else as is. Never empty, longest first, no duplicates.
    public static func variants(_ label: String) -> [String] {
        var out = [label]
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !out.contains(t) { out.append(t) }
        }
        let parts = label.components(separatedBy: " · ")
        if parts.count > 1 {
            // a number or a percentage says more than the word before it ("Reading · 42%" → "42%")
            if let last = parts.last, last.contains(where: \.isNumber) {
                add(last)
            } else {
                add(parts[0])
            }
        }
        if let short = shortWords[label] ?? parts.first.flatMap({ shortWords[$0] }) { add(short) }
        return out
    }

    /// Shorter words for the longer kickers and tags.
    static let shortWords: [String: String] = [
        "Tonight's pick": "Tonight",
        "Tonight's film": "Tonight",
        "Next episode": "Next",
        "Last played": "Played",
        "This week": "Week",
        "Good morning": "Morning",
        "Weeks of life": "Life",
        "Make the frog happy": "To do",
        "Also waiting": "Also",
    ]

    /// "Riunione · 10:00" when both fit, the value alone otherwise: the value is never the part that truncates.
    public static func pair(_ label: String, _ value: String) -> [String] {
        label.isEmpty ? [value] : [label + " · " + value, value]
    }
}

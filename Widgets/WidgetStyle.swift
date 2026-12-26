import SwiftUI
import UIKit
import ImageIO
import os
import WidgetKit
import NowfrogCore

// Shared pieces every theme draws (`WidgetTheme.swift` has the themes). In the tinted and clear Home Screen modes the
// system drops the container background and tints the content: covers ask for full colour
// (`widgetAccentedRenderingMode(.fullColor)`) so they never turn into blank tiles, and a cover without a picture is a
// titled tile drawn with shapes and text, which tint well.

enum WidgetPalette {
    static let ink = Color(red: 0.06, green: 0.07, blue: 0.09)
    static let deep = Color(red: 0.10, green: 0.11, blue: 0.15)
    static let accent = Color(red: 0.36, green: 0.78, blue: 0.47) // nowfrog green
    static let warn = Color(red: 1.0, green: 0.62, blue: 0.26)
    static let secondary = Color.white.opacity(0.68)
    static let tertiary = Color.white.opacity(0.45)

    static func hex(_ s: String?) -> Color? {
        guard var t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    /// A stable tint per title for covers without a picture.
    static func tint(_ title: String) -> Color {
        let colors: [Color] = [Color(red: 0.24, green: 0.48, blue: 1.0), Color(red: 0.55, green: 0.32, blue: 0.95),
                               Color(red: 0.95, green: 0.40, blue: 0.35), Color(red: 0.20, green: 0.70, blue: 0.62),
                               Color(red: 0.95, green: 0.64, blue: 0.23)]
        let sum = title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return colors[abs(sum) % colors.count]
    }
}

enum WidgetFonts {
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }
    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
    static func label(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .rounded) }
    static func caps(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded) }
}

/// Pictures from the App Group (`WidgetContainer.imageURL`), decoded by ImageIO straight at the size they are drawn
/// (`WidgetImageSizing`), never the whole file: the extension has about 30 MB, and over it iOS ends it and the widget
/// goes blank. Decoded pictures are kept in a small cache between entries; with too little memory left the widget
/// draws title tiles instead.
enum WidgetImageFile {
    /// The preview renderer's pictures by name (tools/widget-previews); nil on the phone.
    nonisolated(unsafe) static var previewImages: [String: UIImage]?

    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = WidgetImageSizing.cacheBytes
        c.countLimit = WidgetImageSizing.cacheCount
        return c
    }()

    /// At most `maxPixel` on the long side (a background, a fixed-size slot).
    static func load(_ name: String?, maxPixel: Int = WidgetImages.backdropPixels) -> UIImage? {
        if let previewImages { return name.flatMap { previewImages[$0] } }
        guard let name, let source = source(name) else { return nil }
        let long = pixelSize(source).map { max($0.0, $0.1) } ?? maxPixel
        return decode(source, name: name, maxPixel: max(1, min(maxPixel, long, WidgetImageSizing.maxPixels)))
    }

    /// Just big enough to fill `size` points at `scale` (`scaledToFill`).
    static func load(_ name: String?, fill size: CGSize, scale: CGFloat) -> UIImage? {
        if let previewImages { return name.flatMap { previewImages[$0] } }
        guard let name, let source = source(name) else { return nil }
        let (w, h) = pixelSize(source) ?? (WidgetImages.coverPixels, WidgetImages.coverPixels)
        let px = WidgetImageSizing.fillMaxPixel(image: w, h, frame: Double(size.width), Double(size.height), scale: Double(scale))
        return decode(source, name: name, maxPixel: px)
    }

    static func purge() { cache.removeAllObjects() }

    private static func source(_ name: String) -> CGImageSource? {
        guard let url = WidgetContainer.imageURL(name) else { return nil }
        return CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// Read from the header: nothing is decoded.
    private static func pixelSize(_ source: CGImageSource) -> (Int, Int)? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (w, h)
    }

    private static func decode(_ source: CGImageSource, name: String, maxPixel: Int) -> UIImage? {
        let key = "\(name)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let free = os_proc_available_memory()
        if free > 0, free < WidgetImageSizing.minFreeBytes + WidgetImageSizing.cost(maxPixel: maxPixel) {
            cache.removeAllObjects()
            WidgetStore.log("picture skipped (\(maxPixel) px): \(free / 1024) KB free", source: "memory")
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }
}

/// A picture filling its frame, decoded at that frame's size; `placeholder` when there is none.
struct FilledPicture<Placeholder: View>: View {
    let name: String?
    /// Darkens the picture (the tinted and clear modes draw white type on it with no veil).
    var brightness: Double = 0
    @ViewBuilder let placeholder: () -> Placeholder
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geo in
            if let ui = WidgetImageFile.load(name, fill: geo.size, scale: scale) {
                Image(uiImage: ui)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
                    .brightness(brightness)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            } else {
                placeholder()
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}

/// A cover: the picture when there is one, else a tinted tile with the title. Never empty. The text-only themes
/// (E-ink, Minimal) draw a titled card instead; the corner radius is capped by the theme (sharp in Cyberpunk,
/// Terminal, Swiss, Pixel); Cyberpunk adds scanlines and the chromatic offset, Notebook a white photo border.
struct CoverArt: View {
    let item: WidgetItem
    var useBackdrop = false
    var corner: CGFloat = 14
    var showsTitleWhenMissing = true
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if theme.textOnly {
            paperCard
        } else {
            picture
        }
    }

    private var radius: CGFloat { theme.corner(corner) }

    private var picture: some View {
        let name = useBackdrop ? (item.backdrop ?? item.image) : item.image
        // The rectangle takes the size it is offered; the picture fills it and is clipped to it.
        return Rectangle()
            .fill(LinearGradient(colors: [WidgetPalette.tint(item.title), WidgetPalette.tint(item.title).opacity(0.45)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                // tinted and clear modes draw white type on it with no veil: keep the picture dark enough
                FilledPicture(name: name, brightness: theme.fullColor ? 0 : -0.28) {
                    VStack(spacing: 4) {
                        ThemeSymbol(name: Self.symbol(item.kind), size: 18)
                        if showsTitleWhenMissing {
                            Text(item.title)
                                .font(theme.title(12))
                                .multilineTextAlignment(.center)
                                .lineLimit(4)
                                .minimumScaleFactor(0.7)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(6)
                    .widgetAccentable()
                }
            }
            .overlay {
                if theme.scanlines && corner > 0 {
                    Scanlines().fill(Color.black.opacity(0.22))
                }
            }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(border, lineWidth: theme.id == .notebook && corner > 0 ? 2.5 : (theme.id == .pixel ? 2 : 0.5)))
            .chromatic(corner > 0 ? theme : WidgetTheme(.classic, fullColor: false))
    }

    private var border: Color {
        switch theme.id {
        case .notebook: return corner > 0 ? .white : .clear
        case .pixel: return theme.primary.opacity(0.85)
        default: return (theme.paper ? Color.black : Color.white).opacity(0.12)
        }
    }

    /// Text only: the kind's symbol (none where the theme writes words only) and the title on a card.
    private var paperCard: some View {
        RoundedRectangle(cornerRadius: theme.corner(min(corner, 8)), style: .continuous)
            .fill(theme.chip)
            .overlay {
                VStack(alignment: .leading, spacing: 3) {
                    if theme.traits.symbols {
                        ThemeSymbol(name: Self.symbol(item.kind), size: 10)
                            .foregroundStyle(theme.tertiary)
                    }
                    if showsTitleWhenMissing {
                        Text(item.title)
                            .font(theme.title(11))
                            .foregroundStyle(theme.primary)
                            .lineLimit(5)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .overlay(RoundedRectangle(cornerRadius: theme.corner(min(corner, 8)), style: .continuous)
                .strokeBorder(theme.id == .eink ? theme.primary : theme.hairline, lineWidth: 1))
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

/// The blurred backdrop behind a widget: the hero cover, dimmed (in Light Mode under a light veil); a deep gradient
/// (a pale one in Light Mode) without one.
struct HeroBackdrop: View {
    let item: WidgetItem?
    var light = false

    var body: some View {
        ZStack {
            if light {
                LinearGradient(colors: [Color(hex: 0xF7F7F9), Color(hex: 0xE4E5EA)], startPoint: .top, endPoint: .bottom)
            } else {
                LinearGradient(colors: [WidgetPalette.deep, WidgetPalette.ink], startPoint: .top, endPoint: .bottom)
            }
            if let image = WidgetImageFile.load(item?.image ?? item?.backdrop, maxPixel: WidgetImageSizing.blurredPixels) {
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 28, opaque: true)
                            .saturation(1.3)
                            .opacity(0.75)
                    }
                    .clipped()
                if light {
                    LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                } else {
                    LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                }
            }
        }
    }
}

/// A small heading above a shelf: "WATCH", "// watch", "$ watch", "> WATCH"… with its icon where the theme shows icons.
struct ShelfLabel: View {
    let text: String
    var symbol: String?
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            if let symbol, theme.traits.symbols { ThemeSymbol(name: symbol, size: 10) }
            // a long label shortens ("Reading · 42%" → "42%") rather than ending in "…"
            OneOf(WidgetLabels.variants(text).map(theme.kicker)) { Text($0).lineLimit(1) }
        }
        .font(theme.caps(10))
        .tracking(theme.tracking())
        .lineLimit(1)
        .foregroundStyle(theme.label)
        .neonGlow(Neon.magenta, theme, radius: 4)
        .widgetAccentable()
    }
}

/// Opens a `nowfrog://` link (already filtered by `WidgetPrivacy`).
struct WidgetLink<Content: View>: View {
    let link: String
    @ViewBuilder let content: Content

    var body: some View {
        if let url = URL(string: link) {
            Link(destination: url) { content }
        } else {
            content
        }
    }
}

enum WidgetText {
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// "24.12", the Cyberpunk date.
    static func numericDate(_ d: Date) -> String {
        let c = Calendar.autoupdatingCurrent.dateComponents([.day, .month], from: d)
        return String(format: "%02d.%02d", c.day ?? 0, c.month ?? 0)
    }

    /// "1.2K", "12".
    static func compact(_ v: Double) -> String { v.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) }

    /// "+12", "−3", "±0".
    static func signed(_ v: Double) -> String { (v > 0 ? "+" : v < 0 ? "−" : "±") + compact(abs(v)) }

    /// "Today", "Tomorrow", "Fri", "28 Dec".
    static func day(_ d: Date, now: Date) -> String {
        let cal = Calendar.autoupdatingCurrent
        if cal.isDate(d, inSameDayAs: now) { return "Today" }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { return "Tomorrow" }
        if let w = cal.date(byAdding: .day, value: 6, to: cal.startOfDay(for: now)), d < w {
            return d.formatted(.dateTime.weekday(.abbreviated))
        }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }

    /// Today "All day", "Now" or the time; another day always with its day: "Tomorrow", "Wed", "30 Dec" (and the
    /// time for a timed event). `WidgetWording.eventWhen`.
    static func eventTime(_ e: WidgetEvent, now: Date) -> String {
        WidgetWording.eventWhen(start: e.start, end: e.end, isAllDay: e.isAllDay, now: now, calendar: .autoupdatingCurrent,
                                time: time, weekday: { $0.formatted(.dateTime.weekday(.abbreviated)) },
                                date: { $0.formatted(.dateTime.day().month(.abbreviated)) })
    }

    /// The right side of a reminder row: nil without a date (no "No date" noise); overdue shows by colour.
    static func due(_ r: WidgetReminder, now: Date) -> String? {
        WidgetWording.reminderDue(r, now: now, calendar: .autoupdatingCurrent, time: time,
                                  weekday: { $0.formatted(.dateTime.weekday(.abbreviated)) },
                                  date: { $0.formatted(.dateTime.day().month(.abbreviated)) })
    }

    static func renewal(_ r: WidgetRenewal, now: Date) -> String {
        let cal = Calendar.autoupdatingCurrent
        if cal.isDate(r.date, inSameDayAs: now) { return "today" }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(r.date, inSameDayAs: t) { return "tomorrow" }
        return r.date.formatted(.dateTime.weekday(.abbreviated))
    }

    static func next(_ n: WidgetMoment.Next, now: Date) -> String {
        if let d = n.date, d > now { return time(d) + " " + n.title }
        return n.title
    }

    /// "S13 · E1 · The Title · 21:00" for an episode; the subtitle (year, author, platform) for the rest.
    static func subtitle(_ item: WidgetItem, now: Date) -> String {
        guard item.kind == .episode else { return item.subtitle }
        return WidgetWording.episodeLine(item, now: now, calendar: .autoupdatingCurrent, time: time)
    }
}

/// "All clear": the icon only where the style wants it.
struct AllClearLabelStyle: LabelStyle {
    let showsIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if showsIcon { configuration.icon }
            configuration.title
        }
    }
}

import SwiftUI
import Synchronization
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
/// goes blank. Decoded pictures are kept in a small cache between entries; when memory runs short the cache goes
/// first, and only if that is still not enough does the widget draw a title tile (and ask to be drawn again soon).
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
        let size = pixelSize(source)
        let long = size.map { max($0.0, $0.1) } ?? maxPixel
        return decode(source, name: name, maxPixel: max(1, min(maxPixel, long, WidgetImageSizing.maxPixels)), size: size)
    }

    /// Just big enough to fill `size` points at `scale` (`scaledToFill`).
    static func load(_ name: String?, fill size: CGSize, scale: CGFloat) -> UIImage? {
        if let previewImages { return name.flatMap { previewImages[$0] } }
        guard let name, let source = source(name) else { return nil }
        let pixels = pixelSize(source)
        let (w, h) = pixels ?? (WidgetImages.coverPixels, WidgetImages.coverPixels)
        let px = WidgetImageSizing.fillMaxPixel(image: w, h, frame: Double(size.width), Double(size.height), scale: Double(scale))
        return decode(source, name: name, maxPixel: px, size: pixels)
    }

    /// The picture is there and readable (its header reads): nothing is decoded. Lets a layout keep room for the
    /// symbol a missing picture shows.
    static func isAvailable(_ name: String?) -> Bool {
        if let previewImages { return name.flatMap { previewImages[$0] } != nil }
        guard let name, let source = source(name) else { return false }
        return pixelSize(source) != nil
    }

    static func purge() { cache.removeAllObjects() }

    private static func source(_ name: String) -> CGImageSource? {
        guard let url = WidgetContainer.imageURL(name) else { return nil }
        return CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// Read from the header: nothing is decoded. Nil when the file is missing or can't be read.
    private static func pixelSize(_ source: CGImageSource) -> (Int, Int)? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (w, h)
    }

    private static func decode(_ source: CGImageSource, name: String, maxPixel: Int, size: (Int, Int)?) -> UIImage? {
        let key = "\(name)@\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let size else {
            // no header: the file is gone or locked (`WidgetPictureCheck` says which, in the timeline's log line)
            WidgetPictureCheck.noteUnreadable(name)
            return nil
        }
        let cost = WidgetImageSizing.cost(maxPixel: maxPixel, width: size.0, height: size.1)
        if !WidgetImageSizing.canDecode(free: Int(os_proc_available_memory()), cost: cost) {
            // the cached pictures first: they are what fills the memory between entries
            cache.removeAllObjects()
            let free = Int(os_proc_available_memory())
            guard WidgetImageSizing.canDecode(free: free, cost: cost) else {
                WidgetPictureCheck.noteMemorySkip(name, free: free, maxPixel: maxPixel)
                return nil
            }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            WidgetPictureCheck.noteUnreadable(name)
            return nil
        }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }
}

/// What kept pictures from being drawn, for the log and for the timelines. A timeline whose pictures are there but
/// unreadable asks to be made again soon (`retryAfter`); a picture skipped for memory, or unreadable while an entry
/// was drawn, asks WidgetKit for a redraw (at most hourly): a title tile never stays once the picture can be drawn.
enum WidgetPictureCheck {
    private struct State: Sendable {
        var lastRedraw: Date?
        var loggedAt: [String: Date] = [:]
    }

    private static let state = Mutex(State())

    /// A timeline whose pictures could not all be drawn is made again after this.
    static let retryAfter: TimeInterval = 20 * 60

    static func noteMemorySkip(_ name: String, free: Int, maxPixel: Int) {
        let now = Date()
        let log = state.withLock { s in once(&s, "memory", now) }
        if log { WidgetStore.log("picture skipped (\(maxPixel) px, \(name)): \(free / 1024) KB free", source: "memory") }
        // ask to be drawn again once the memory is back (throttled; WidgetKit may also refuse)
        requestRedraw(now)
    }

    static func noteUnreadable(_ name: String) {
        let now = Date()
        let log = state.withLock { s in once(&s, "unreadable", now) }
        if log { WidgetStore.log("picture not readable while drawing: \(describe(name))", source: "pictures") }
        // a locked file reads again once the phone is unlocked: draw again later (throttled)
        if WidgetContainer.imageURL(name).map({ FileManager.default.fileExists(atPath: $0.path) }) == true { requestRedraw(now) }
    }

    /// One log line per kind of problem every 10 minutes.
    private static func once(_ s: inout State, _ kind: String, _ now: Date) -> Bool {
        if let last = s.loggedAt[kind], now.timeIntervalSince(last) < 600 { return false }
        s.loggedAt[kind] = now
        return true
    }

    /// The picture's state on disk: missing, or its protection class.
    static func describe(_ name: String) -> String {
        guard let url = WidgetContainer.imageURL(name) else { return "\(name) (no App Group)" }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "\(name) missing" }
        let protection = (attrs[.protectionKey] as? FileProtectionType)?.rawValue ?? "default"
        return "\(name) there (\(protection))"
    }

    /// Before a timeline is made, the pictures it names that can't be drawn now (at most `limit` looked at; reading a
    /// header decodes nothing): `locked` are there but unreadable (the timeline asks again soon), `missing` are not
    /// there yet (the app reloads the widgets when it adds them). Logged once per kind of problem.
    static func check(_ names: Set<String>, kind: String, limit: Int = 48) -> (locked: [String], missing: [String]) {
        var locked: [String] = [], missing: [String] = []
        for name in names.sorted().prefix(limit) where !WidgetImageFile.isAvailable(name) {
            if WidgetImageFile.previewImages != nil {
                missing.append(name)
                continue
            }
            let exists = WidgetContainer.imageURL(name).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if exists { locked.append(name) } else { missing.append(name) }
        }
        guard !locked.isEmpty || !missing.isEmpty, WidgetImageFile.previewImages == nil else { return (locked, missing) }
        let now = Date()
        let log = state.withLock { s in once(&s, "check-" + kind, now) }
        if log {
            let sample = (locked.first ?? missing.first).map(describe) ?? ""
            WidgetStore.log("\(kind): \(locked.count) pictures unreadable, \(missing.count) missing of \(names.count) (\(sample))",
                            source: "pictures")
        }
        return (locked, missing)
    }

    /// Asks WidgetKit to draw the widgets again in two minutes, at most once an hour (each reload spends budget).
    private static func requestRedraw(_ now: Date) {
        let go = state.withLock { s -> Bool in
            if let last = s.lastRedraw, now.timeIntervalSince(last) < 3600, now >= last { return false }
            s.lastRedraw = now
            return true
        }
        guard go, WidgetImageFile.previewImages == nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            WidgetStore.log("asking for a redraw after a picture was skipped", source: "memory")
            WidgetCenter.shared.reloadAllTimelines()
        }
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
    /// False where text is drawn over the cover: the caller then shows the symbol in its own text column
    /// (`CoverArt.isMissing`), so it can never land on the text.
    var showsSymbolWhenMissing = true
    @Environment(\.widgetTheme) private var theme

    /// The picture this cover would draw is not there (or can't be read): the title tile shows instead.
    static func isMissing(_ item: WidgetItem, useBackdrop: Bool = false) -> Bool {
        !WidgetImageFile.isAvailable(useBackdrop ? (item.backdrop ?? item.image) : item.image)
    }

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
                        if showsSymbolWhenMissing {
                            ThemeSymbol(name: Self.symbol(item.kind), size: 18)
                        }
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

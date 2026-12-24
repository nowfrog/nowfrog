import SwiftUI
import UIKit
import WidgetKit
import NowfrogCore

// The widgets' look: dark, covers first, a blurred backdrop taken from the hero cover, rounded corners, big rounded
// type. In the tinted and clear Home Screen modes the system drops the container background and tints the content:
// covers ask for full colour (`widgetAccentedRenderingMode(.fullColor)`) so they never turn into blank tiles, and
// a cover without a picture is a titled tile drawn with shapes and text, which tint well.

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

/// Pictures from the App Group (`WidgetContainer.imageURL`), decoded once per render.
enum WidgetImageFile {
    static func load(_ name: String?) -> UIImage? {
        guard let url = WidgetContainer.imageURL(name) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}

/// A cover: the picture when there is one, else a tinted tile with the title. Never empty.
struct CoverArt: View {
    let item: WidgetItem
    var useBackdrop = false
    var corner: CGFloat = 14
    var showsTitleWhenMissing = true

    var body: some View {
        let image = WidgetImageFile.load(useBackdrop ? (item.backdrop ?? item.image) : item.image)
        // The rectangle takes the size it is offered; the picture fills it and is clipped to it.
        Rectangle()
            .fill(LinearGradient(colors: [WidgetPalette.tint(item.title), WidgetPalette.tint(item.title).opacity(0.45)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .scaledToFill()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: Self.symbol(item.kind))
                            .font(.system(size: 18, weight: .semibold))
                        if showsTitleWhenMissing {
                            Text(item.title)
                                .font(WidgetFonts.title(12))
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.7)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(6)
                    .widgetAccentable()
                }
            }
            .clipShape(.rect(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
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

/// The blurred backdrop behind a widget: the hero cover, dimmed; a deep gradient without one.
struct HeroBackdrop: View {
    let item: WidgetItem?

    var body: some View {
        ZStack {
            LinearGradient(colors: [WidgetPalette.deep, WidgetPalette.ink], startPoint: .top, endPoint: .bottom)
            if let image = WidgetImageFile.load(item?.image ?? item?.backdrop) {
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
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

/// A small heading above a shelf: "WATCH", "READ"…
struct ShelfLabel: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            Text(text.uppercased())
        }
        .font(WidgetFonts.caps(10))
        .tracking(0.8)
        .lineLimit(1)
        .foregroundStyle(WidgetPalette.secondary)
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

    static func eventTime(_ e: WidgetEvent, now: Date) -> String {
        if e.isAllDay { return "All day" }
        if e.start <= now && e.end > now { return "Now" }
        let cal = Calendar.autoupdatingCurrent
        if cal.isDate(e.start, inSameDayAs: now) { return time(e.start) }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(e.start, inSameDayAs: tomorrow) {
            return "Tomorrow " + time(e.start)
        }
        return e.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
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

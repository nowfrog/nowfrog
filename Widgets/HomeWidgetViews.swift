import AppIntents
import SwiftUI
import WidgetKit
import NowfrogCore

// Every Home Screen size measures itself (`MeasuredPage`) and asks `WidgetLayout` how much of each block fits, so the
// content never runs taller than the widget: the date header stays pinned at the top, the agenda comes first, the
// hero banner and the covers shrink or go, the footer goes first. The heights below are estimates of what these views
// draw; anything they miss is absorbed by the hero (lowest layout priority) and, last, clipped at the bottom.

enum WidgetMetrics {
    /// One agenda row (13 pt title, 19 pt colour capsule / check circle).
    static let row: CGFloat = 19
    /// `DayHeader` for a given `big` size (weekday line plus date line).
    static func header(_ big: CGFloat) -> CGFloat { (big * 1.19 + big * 0.55 * 1.19).rounded(.up) }
    /// `ShelfLabel` plus the 6 pt under it.
    static let shelfLabel: CGFloat = 19
    /// A one-line `FooterLine`.
    static let footer: CGFloat = 14
    /// A cover caption line plus its spacing.
    static let caption: CGFloat = 18
}

// MARK: - Shared pieces

/// "Thursday" over "24 December", and how many reminders are due. Cyberpunk: "THURSDAY" over a neon "24.12";
/// Minimal: a quiet weekday over a heavy date. Same two lines, same height.
struct DayHeader: View {
    let moment: WidgetMoment
    var big: CGFloat = 22
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                if theme.isCyber {
                    Text(moment.date.formatted(.dateTime.weekday(.wide)).uppercased())
                        .font(theme.caps(big * 0.55))
                        .tracking(2)
                        .foregroundStyle(Neon.cyan)
                        .lineLimit(1)
                        .neonGlow(Neon.cyan, theme, radius: 4)
                        .widgetAccentable()
                    Text(WidgetText.numericDate(moment.date))
                        .font(theme.display(big))
                        .foregroundStyle(theme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .neonGlow(Neon.magenta, theme, radius: 8)
                } else if theme.isMinimal {
                    Text(moment.date.formatted(.dateTime.weekday(.wide)))
                        .font(theme.label(big * 0.55))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                    Text(moment.date.formatted(.dateTime.day().month(.wide)))
                        .font(theme.display(big))
                        .foregroundStyle(theme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .widgetAccentable()
                } else {
                    Text(moment.date.formatted(.dateTime.weekday(.wide)))
                        .font(theme.display(big))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .widgetAccentable()
                    Text(moment.date.formatted(.dateTime.day().month(.wide)))
                        .font(theme.label(big * 0.55))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            DuePill(moment: moment)
        }
        .foregroundStyle(theme.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct DuePill: View {
    let moment: WidgetMoment
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if moment.dueCount > 0 {
            let late = moment.overdueCount > 0
            WidgetLink(link: OpenLinkText.section(.reminders)) {
                if theme.isCyber {
                    Text(String(format: "%02d DUE", moment.dueCount))
                        .font(theme.caps(10))
                        .tracking(1)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .foregroundStyle(late ? Neon.magenta : Neon.cyan)
                        .overlay(Rectangle().strokeBorder(late ? Neon.magenta : Neon.cyan, lineWidth: 1))
                        .neonGlow(late ? Neon.magenta : Neon.cyan, theme, radius: 4)
                        .widgetAccentable()
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: late ? "exclamationmark.circle.fill" : "checklist")
                        Text("\(moment.dueCount) due")
                    }
                    .font(theme.title(11))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(late ? theme.warn : theme.primary)
                    .background(theme.chip, in: .capsule)
                    .widgetAccentable()
                }
            }
        }
    }
}

struct EventRow: View {
    let event: WidgetEvent
    let now: Date
    var size: CGFloat = 13
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let color = WidgetPalette.hex(event.colorHex) ?? (theme.isCyber ? Neon.magenta : WidgetPalette.accent)
        WidgetLink(link: event.link) {
            HStack(spacing: 8) {
                if theme.isCyber {
                    Rectangle()
                        .strokeBorder(color, lineWidth: 1.5)
                        .frame(width: size - 1, height: size - 1)
                        .neonGlow(color, theme, radius: 4)
                        .widgetAccentable()
                } else {
                    Capsule()
                        .fill(theme.paper ? color.opacity(0.85) : color)
                        .frame(width: 4, height: size + 6)
                        .widgetAccentable()
                }
                Text(event.title)
                    .font(theme.title(size))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(theme.tagText(WidgetText.eventTime(event, now: now)))
                    .font(theme.label(size - 2))
                    .foregroundStyle(theme.isCyber ? Neon.cyan : theme.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(theme.primary)
        }
    }
}

/// A reminder with its check circle (an interactive intent) and its title (opens it in the app). On the right its
/// time or day, only when it has a date.
struct ReminderRow: View {
    let reminder: WidgetReminder
    let now: Date
    var size: CGFloat = 13
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let overdue = reminder.isOverdue(at: now, calendar: .autoupdatingCurrent)
        let due = overdue && theme.isCyber ? "Overdue" : WidgetText.due(reminder, now: now)
        HStack(spacing: 8) {
            Button(intent: CompleteReminderIntent(id: reminder.id)) {
                checkBox(overdue: overdue)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(reminder.title)")
            WidgetLink(link: reminder.link) {
                HStack(spacing: 4) {
                    Text(reminder.title)
                        .font(theme.title(size))
                        .foregroundStyle(overdue && theme.paper ? Paper.warn : theme.primary)
                        .lineLimit(1)
                    if reminder.flagged {
                        Image(systemName: "flag.fill").font(.system(size: size - 4)).foregroundStyle(theme.warn)
                    }
                    Spacer(minLength: 4)
                    if let due {
                        Text(theme.tagText(due))
                            .font(theme.label(size - 2))
                            .foregroundStyle(overdue ? theme.warn : theme.tag)
                            .lineLimit(1)
                            .fixedSize()
                            .neonGlow(Neon.magenta, overdue ? theme : .classic, radius: 5)
                    }
                }
                .foregroundStyle(theme.primary)
            }
        }
    }

    /// A circle; a glowing square box in Cyberpunk.
    @ViewBuilder private func checkBox(overdue: Bool) -> some View {
        if theme.isCyber {
            let c = overdue ? Neon.magenta : Neon.cyan
            Rectangle()
                .strokeBorder(c, lineWidth: 1.5)
                .frame(width: size, height: size)
                .neonGlow(c, theme, radius: 5)
                .frame(width: size + 3, height: size + 3)
                .widgetAccentable()
        } else {
            Image(systemName: "circle")
                .font(.system(size: size + 3, weight: .medium))
                .foregroundStyle(overdue ? theme.warn : theme.secondary)
                .widgetAccentable()
        }
    }
}

/// Today's events, then the reminders due (then undated ones), up to `limit` rows; "All clear" when empty.
struct AgendaList: View {
    let moment: WidgetMoment
    let limit: Int
    var size: CGFloat = 13
    var spacing: CGFloat = 6
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let limit = max(1, self.limit)
        let events = Array(moment.agenda.prefix(max(1, limit / 2 + limit % 2)))
        let reminderSlots = limit - min(events.count, limit)
        let reminders = Array((moment.dueReminders + moment.undatedReminders).prefix(reminderSlots))
        let spare = limit - events.count - reminders.count
        let more = spare > 0 ? Array(moment.agenda.dropFirst(events.count).prefix(spare)) : []
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(events + more) { EventRow(event: $0, now: moment.date, size: size) }
            ForEach(reminders) { ReminderRow(reminder: $0, now: moment.date, size: size) }
            if events.isEmpty && reminders.isEmpty {
                if let next = moment.nextEvent {
                    EventRow(event: next, now: moment.date, size: size)
                } else {
                    Label(theme.isCyber ? "> ALL CLEAR" : "All clear today", systemImage: "checkmark.circle")
                        .labelStyle(AllClearLabelStyle(showsIcon: !theme.isCyber))
                        .font(theme.title(size))
                        .foregroundStyle(theme.isCyber ? Neon.cyan : theme.secondary)
                        .lineLimit(1)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A cover with its title under it, opening the item. With `height` the cover has exactly that height (2:3).
struct CoverTile: View {
    let item: WidgetItem
    var caption = true
    var corner: CGFloat = 12
    var height: CGFloat?
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let width: CGFloat? = height.map { ($0 * 2 / 3).rounded(.down) }
        WidgetLink(link: item.link) {
            VStack(alignment: .leading, spacing: 4) {
                if let height, let width {
                    CoverArt(item: item, corner: corner)
                        .frame(width: width, height: height)
                } else {
                    CoverArt(item: item, corner: corner)
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                }
                if caption {
                    Text(item.title)
                        .font(theme.title(10))
                        .foregroundStyle(theme.primary)
                        .lineLimit(1)
                }
            }
            .frame(width: width)
        }
    }
}

/// Four equal columns; with `tileHeight` each cover has that height.
struct CoverRow: View {
    let items: [WidgetItem]
    var caption = true
    var tileHeight: CGFloat?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(items.prefix(4))) { item in
                CoverTile(item: item, caption: caption, height: tileHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // keep tiles the same width when there are fewer than four
            ForEach(min(items.count, 4)..<4, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
        }
    }
}

/// Music: stacked artworks, a short one-line kicker ("This week" / "Last played"), the title (up to `titleLines`,
/// shrinking a little before it truncates), then "30 songs" or the artist.
struct MusicStrip: View {
    let music: WidgetMusic
    var size: CGFloat = 40
    var titleLines = 1
    var stack = 3
    var kickerSymbol: String? = "music.note"
    @Environment(\.widgetTheme) private var theme

    let step: CGFloat = 6

    var body: some View {
        let covers = Array(music.items.prefix(max(1, stack)))
        WidgetLink(link: music.link) {
            HStack(alignment: .center, spacing: 8) {
                ZStack(alignment: .leading) {
                    ForEach(Array(covers.enumerated().reversed()), id: \.offset) { pair in
                        CoverArt(item: pair.element, corner: 8, showsTitleWhenMissing: false)
                            .frame(width: size, height: size)
                            .offset(x: CGFloat(pair.offset) * step)
                    }
                }
                .frame(width: size + CGFloat(max(0, covers.count - 1)) * step, height: size, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    ShelfLabel(text: music.isWeekly ? "This week" : "Last played", symbol: kickerSymbol)
                    Text(Self.title(music))
                        .font(theme.title(14))
                        .lineLimit(titleLines)
                        .minimumScaleFactor(0.8)
                    Text(Self.subtitle(music))
                        .font(theme.label(11))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                }
                .foregroundStyle(theme.primary)
                Spacer(minLength: 0)
            }
        }
    }

    /// The playlist's name for the week's mix; the track itself for what was played last.
    static func title(_ m: WidgetMusic) -> String {
        if m.isWeekly { return m.title }
        return m.items.first?.title ?? m.title
    }

    static func subtitle(_ m: WidgetMusic) -> String {
        if m.isWeekly { return m.subtitle }
        if let artist = m.items.first?.subtitle, !artist.isEmpty { return artist }
        return m.subtitle
    }
}

/// Under a hero title: "S13 · E1 · The Title" (or the year, author, platform) and, for an episode, its air time or
/// "New" in a small capsule that never truncates.
struct HeroSubtitle: View {
    let item: WidgetItem
    let now: Date
    var size: CGFloat = 12
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let headline = WidgetWording.episodeHeadline(item)
        let when = WidgetWording.episodeWhen(item, now: now, calendar: .autoupdatingCurrent)
        let whenText = when.map { WidgetWording.episodeWhenText($0, time: WidgetText.time) }
        let isNew = when == .new
        if !headline.isEmpty || whenText != nil {
            HStack(spacing: 6) {
                if !headline.isEmpty {
                    Text(headline)
                        .font(theme.label(size))
                        .foregroundStyle(theme.isCyber ? Neon.cyan : theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .neonGlow(Neon.cyan, theme, radius: 4)
                }
                if let whenText {
                    if theme.isCyber {
                        Text("[\(whenText.uppercased())]")
                            .font(theme.caps(size - 1))
                            .foregroundStyle(Neon.yellow)
                            .lineLimit(1)
                            .fixedSize()
                            .widgetAccentable()
                    } else {
                        Text(whenText)
                            .font(theme.title(size - 1))
                            .foregroundStyle(isNew ? theme.accent : theme.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(theme.chip, in: .capsule)
                            .lineLimit(1)
                            .fixedSize()
                            .widgetAccentable()
                    }
                }
            }
        }
    }
}

/// "12 unread · Netflix Fri · 2 posts"
struct FooterLine: View {
    let moment: WidgetMoment
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let parts = Self.parts(moment)
        if !parts.isEmpty {
            HStack(spacing: 10) {
                ForEach(parts, id: \.text) { p in
                    WidgetLink(link: p.link) {
                        if theme.isCyber {
                            Text(p.text.uppercased()).lineLimit(1)
                        } else {
                            Label(p.text, systemImage: p.symbol).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .font(theme.isCyber ? theme.caps(9.5) : theme.label(11))
            .tracking(theme.isCyber ? 0.8 : 0)
            .foregroundStyle(theme.isCyber ? Neon.cyan.opacity(0.85) : theme.secondary)
            .widgetAccentable()
        }
    }

    struct Part {
        let text: String
        let symbol: String
        let link: String
    }

    static func parts(_ m: WidgetMoment) -> [Part] {
        var out: [Part] = []
        if m.rssUnread > 0 {
            out.append(Part(text: "\(m.rssUnread) unread", symbol: "dot.radiowaves.up.forward", link: OpenLinkText.section(.rss)))
        }
        if let r = m.renewals.first {
            let more = m.renewals.count > 1 ? " +\(m.renewals.count - 1)" : ""
            out.append(Part(text: "\(r.name) \(WidgetText.renewal(r, now: m.date))\(more)", symbol: "arrow.clockwise",
                            link: r.link))
        }
        if m.socialPending > 0 {
            out.append(Part(text: m.socialPending == 1 ? "1 post" : "\(m.socialPending) posts", symbol: "paperplane",
                            link: OpenLinkText.section(.social)))
        }
        return out
    }
}

/// Measures the widget, then lays the content out inset by `widgetInsets` (so nothing touches the rounded corners),
/// pinned top-leading and clipped at the bottom (never at the top).
struct MeasuredPage<Content: View>: View {
    let content: (CGSize) -> Content
    @Environment(\.widgetInsets) private var insets

    init(@ViewBuilder content: @escaping (CGSize) -> Content) {
        self.content = content
    }

    var body: some View {
        GeometryReader { geo in
            content(CGSize(width: max(0, geo.size.width - insets.leading - insets.trailing),
                           height: max(0, geo.size.height - insets.top - insets.bottom)))
                .padding(insets)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .clipped()
        }
    }
}

// MARK: - Small

/// One hero: the next episode (or today's film, the book, the game) filling the widget, title on top.
struct SmallTodayView: View {
    let moment: WidgetMoment
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.widgetTheme) private var theme
    @Environment(\.widgetInsets) private var insets

    var body: some View {
        if let hero = moment.hero, theme.isMinimal {
            // text only: the hero as words on paper
            VStack(alignment: .leading, spacing: 3) {
                ShelfLabel(text: Self.label(hero, now: moment.date))
                Spacer(minLength: 0)
                DisplayText(hero.title, size: 20, lines: 3)
                HeroSubtitle(item: hero, now: moment.date, size: 11)
                if let p = hero.progress { ThemedProgress(value: p, height: 3) }
            }
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .topTrailing) { DuePill(moment: moment).cornerInset(insets, .topTrailing) }
            .widgetURL(URL(string: hero.link))
        } else if let hero = moment.hero {
            ZStack(alignment: .bottomLeading) {
                CoverArt(item: hero, corner: 0, showsTitleWhenMissing: false)
                if mode == .fullColor {
                    LinearGradient(colors: [.clear, .black.opacity(0.25), (theme.isCyber ? Neon.ink : Color.black).opacity(0.88)],
                                   startPoint: .top, endPoint: .bottom)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ShelfLabel(text: Self.label(hero, now: moment.date))
                    Text(theme.isCyber ? hero.title.uppercased() : hero.title)
                        .font(theme.display(theme.isCyber ? 15 : 18))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .neonGlow(Neon.magenta, theme, radius: 8)
                    HeroSubtitle(item: hero, now: moment.date, size: 11)
                }
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .padding(insets)
            }
            .overlay(alignment: .topTrailing) {
                DuePill(moment: moment).cornerInset(insets, .topTrailing)
            }
            .widgetURL(URL(string: hero.link))
        } else {
            MeasuredPage { size in agendaPage(size) }
        }
    }

    private func agendaPage(_ size: CGSize) -> some View {
        let fit = Int(((size.height - WidgetMetrics.header(18) - 8 + 6) / (17 + 6)).rounded(.down))
        return VStack(alignment: .leading, spacing: 8) {
            DayHeader(moment: moment, big: 18)
            AgendaList(moment: moment, limit: min(3, max(1, fit)), size: 12)
        }
    }

    static func label(_ item: WidgetItem, now: Date) -> String {
        switch item.kind {
        case .episode:
            if let a = item.airs, a > now { return "Tonight" }
            return "Up next"
        case .movie: return "Tonight's pick"
        case .book: return item.progress.map { "Reading · \(Int(($0 * 100).rounded()))%" } ?? "Reading"
        case .game: return "Playing"
        case .track, .playlist: return "Listening"
        }
    }
}

// MARK: - Medium

/// A row of covers (next episode, film, book, game) sized to the height left under the header; the agenda when
/// there is none.
struct MediumTodayView: View {
    let moment: WidgetMoment
    @Environment(\.widgetTheme) private var theme

    let gap: CGFloat = 8
    let headerHeight: CGFloat = 19

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private func page(_ size: CGSize) -> some View {
        let row = moment.coverRow(4)
        let column = (size.width - 3 * 8) / 4
        let tile = max(0, min(column * 1.5, size.height - headerHeight - gap - WidgetMetrics.caption)).rounded(.down)
        let fit = Int(((size.height - headerHeight - gap + 6) / (WidgetMetrics.row + 6)).rounded(.down))
        return VStack(alignment: .leading, spacing: gap) {
            HStack(alignment: .firstTextBaseline) {
                Text(theme.isCyber ? WidgetText.numericDate(moment.date) : moment.date.formatted(.dateTime.weekday(.wide).day()))
                    .font(theme.display(15))
                    .foregroundStyle(theme.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .neonGlow(Neon.magenta, theme, radius: 6)
                    .widgetAccentable()
                if let next = moment.next(calendar: .autoupdatingCurrent), !row.isEmpty {
                    WidgetLink(link: next.link) {
                        Text(theme.isCyber ? "> " + WidgetText.next(next, now: moment.date) : WidgetText.next(next, now: moment.date))
                            .font(theme.label(11))
                            .foregroundStyle(theme.isCyber ? Neon.cyan : theme.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                DuePill(moment: moment)
            }
            .frame(height: headerHeight)
            if row.isEmpty {
                AgendaList(moment: moment, limit: min(4, max(1, fit)), size: 13)
            } else {
                CoverRow(items: row, tileHeight: tile)
            }
        }
    }
}

// MARK: - Large

/// The agenda first (as many rows as fit, up to six with covers), then the cover row in the room left (smaller
/// covers, or none), then music or the footer line.
struct LargeTodayView: View {
    let moment: WidgetMoment

    let gap: CGFloat = 10

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private func page(_ size: CGSize) -> some View {
        let row = moment.coverRow(4)
        let column = (size.width - 3 * 8) / 4
        let fullCover = Double((column * 1.5).rounded(.down) + WidgetMetrics.caption)
        var bottom: Double?
        if moment.music != nil {
            bottom = 42
        } else if !FooterLine.parts(moment).isEmpty {
            bottom = Double(WidgetMetrics.footer)
        }
        let agenda = WidgetLayout.Agenda(items: moment.agendaCount, cap: row.isEmpty ? 10 : 6,
                                         rowHeight: Double(WidgetMetrics.row), rowGap: 6)
        let cover: (full: Double, minimum: Double)? = row.isEmpty ? nil : (full: fullCover, minimum: 70)
        let plan = WidgetLayout.large(height: Double(size.height), header: Double(WidgetMetrics.header(22)),
                                      gap: Double(gap), agenda: agenda, cover: cover, bottom: bottom)
        let tile = (CGFloat(plan.coverHeight) - WidgetMetrics.caption).rounded(.down)
        return VStack(alignment: .leading, spacing: gap) {
            DayHeader(moment: moment, big: 22)
            AgendaList(moment: moment, limit: plan.agendaRows, size: 13)
            Spacer(minLength: 0)
            if plan.coverHeight > 0 {
                CoverRow(items: row, tileHeight: tile)
            }
            if plan.showsFooter {
                if let music = moment.music {
                    MusicStrip(music: music, size: 36)
                } else {
                    FooterLine(moment: moment)
                }
            }
        }
    }
}

// MARK: - Extra large portrait (iOS 27, a whole Home Screen page)

/// A magazine page: the date pinned on top, the agenda (it gets the room first), a compact hero banner (taller when
/// the agenda is short), the Watch / Read / Play / Listen shelves in a two-column grid, a footer line.
struct MagazineTodayView: View {
    let moment: WidgetMoment
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.widgetTheme) private var theme

    let gap: CGFloat = 10
    let shelfGap: CGFloat = 12
    let tileGap: CGFloat = 6

    enum Shelf {
        case watch([WidgetItem])
        case read(WidgetItem, more: Int)
        case play([WidgetItem])
        case listen(WidgetMusic)
    }

    /// One shelf cell: its column width and the cover size every shelf uses, so the grid lines up.
    struct Grid {
        let column: CGFloat
        let tileWidth: CGFloat
        let tileHeight: CGFloat
    }

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private func page(_ size: CGSize) -> some View {
        let column = ((size.width - shelfGap) / 2).rounded(.down)
        let tileW = ((column - tileGap * 2) / 3).rounded(.down)
        let grid = Grid(column: column, tileWidth: tileW, tileHeight: (tileW * 1.5).rounded(.down))
        let rows = Self.shelfRows(moment)
        let agenda = WidgetLayout.Agenda(items: moment.agendaCount, cap: 12, rowHeight: Double(WidgetMetrics.row), rowGap: 5)
        let hero: (compact: Double, full: Double, minimum: Double)? = moment.hero == nil ? nil : (compact: 90, full: 150, minimum: 64)
        let shelfHeights = rows.map { _ in Double(WidgetMetrics.shelfLabel + grid.tileHeight) }
        let footer: Double? = FooterLine.parts(moment).isEmpty ? nil : Double(WidgetMetrics.footer)
        let plan = WidgetLayout.magazine(height: Double(size.height), header: Double(WidgetMetrics.header(26)),
                                         gap: Double(gap), agenda: agenda, hero: hero, shelfRows: shelfHeights,
                                         footer: footer)
        let shown = Array(rows.prefix(plan.shelfRows))
        return VStack(alignment: .leading, spacing: gap) {
            DayHeader(moment: moment, big: 26)
            AgendaList(moment: moment, limit: plan.agendaRows, size: 13, spacing: 5)
            if plan.heroHeight > 0, let item = moment.hero {
                heroCard(item, height: CGFloat(plan.heroHeight))
                    .layoutPriority(-1)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { pair in
                shelfRow(pair.element, grid: grid)
            }
            Spacer(minLength: 0)
                .layoutPriority(-2)
            if plan.showsFooter {
                FooterLine(moment: moment)
            }
        }
    }

    /// Shelves with something on them, two per row in a fixed order, so the grid has no holes.
    static func shelfRows(_ m: WidgetMoment) -> [[Shelf]] {
        var all: [Shelf] = []
        let watch = Array(([m.movie].compactMap { $0 } + m.tv).prefix(3))
        if !watch.isEmpty { all.append(.watch(watch)) }
        if let b = m.books.first { all.append(.read(b, more: m.books.count - 1)) }
        if !m.games.isEmpty { all.append(.play(Array(m.games.prefix(3)))) }
        if let music = m.music { all.append(.listen(music)) }
        return stride(from: 0, to: all.count, by: 2).map { Array(all[$0..<min($0 + 2, all.count)]) }
    }

    private func shelfRow(_ cells: [Shelf], grid: Grid) -> some View {
        HStack(alignment: .top, spacing: shelfGap) {
            ForEach(Array(cells.enumerated()), id: \.offset) { cell in
                shelf(cell.element, grid: grid)
            }
            if cells.count == 1 {
                Color.clear.frame(width: grid.column, height: 0)
            }
        }
    }

    private func heroCard(_ item: WidgetItem, height: CGFloat) -> some View {
        let compact = height < 120
        return WidgetLink(link: item.link) {
            ZStack(alignment: .bottomLeading) {
                if theme.isMinimal {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(theme.hairline, lineWidth: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CoverArt(item: item, useBackdrop: true, corner: 18, showsTitleWhenMissing: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if mode == .fullColor && !theme.isMinimal {
                    LinearGradient(colors: [.black.opacity(compact ? 0.25 : 0), (theme.isCyber ? Neon.ink : Color.black).opacity(0.85)],
                                   startPoint: .top, endPoint: .bottom)
                        .clipShape(.rect(cornerRadius: theme.isCyber ? 4 : 18, style: .continuous))
                }
                VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                    ShelfLabel(text: SmallTodayView.label(item, now: moment.date))
                    Text(theme.isCyber ? item.title.uppercased() : item.title)
                        .font(theme.display(compact ? (theme.isCyber ? 16 : 19) : (theme.isCyber ? 20 : 24)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .neonGlow(Neon.magenta, theme, radius: 8)
                    HeroSubtitle(item: item, now: moment.date, size: compact ? 11 : 12)
                }
                .foregroundStyle(theme.isMinimal ? theme.primary : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, compact ? 9 : 14)
            }
            .frame(maxWidth: .infinity, minHeight: min(height, 56), maxHeight: height)
        }
    }

    private func shelfTitle(_ s: Shelf) -> (String, String) {
        switch s {
        case .watch: return ("Watch", "play.tv")
        case .read: return ("Read", "book")
        case .play: return ("Play", "gamecontroller")
        case .listen: return ("Listen", "music.note")
        }
    }

    private func shelf(_ s: Shelf, grid: Grid) -> some View {
        let title = shelfTitle(s)
        return VStack(alignment: .leading, spacing: 6) {
            ShelfLabel(text: title.0, symbol: title.1)
            shelfContent(s, grid: grid)
                .frame(width: grid.column, height: grid.tileHeight, alignment: .topLeading)
        }
        .frame(width: grid.column, alignment: .leading)
    }

    @ViewBuilder
    private func shelfContent(_ s: Shelf, grid: Grid) -> some View {
        switch s {
        case .watch(let items):
            coverStrip(items, grid: grid)
        case .play(let items):
            coverStrip(items, grid: grid)
        case .read(let book, let more):
            bookCard(book, more: more, grid: grid)
        case .listen(let music):
            MusicStrip(music: music, size: min(grid.tileWidth, grid.tileHeight), titleLines: 2, stack: 2, kickerSymbol: nil)
        }
    }

    private func coverStrip(_ items: [WidgetItem], grid: Grid) -> some View {
        HStack(spacing: tileGap) {
            ForEach(items) { CoverTile(item: $0, caption: false, corner: 8, height: grid.tileHeight) }
        }
    }

    /// The book's cover (the size of a Watch tile), its title on up to two lines (long titles end in "…"), the author,
    /// the progress bar; "+1 more" when more books are being read.
    private func bookCard(_ b: WidgetItem, more: Int, grid: Grid) -> some View {
        WidgetLink(link: b.link) {
            HStack(alignment: .top, spacing: 8) {
                CoverArt(item: b, corner: 8, showsTitleWhenMissing: false)
                    .frame(width: grid.tileWidth, height: grid.tileHeight)
                VStack(alignment: .leading, spacing: 2) {
                    Text(b.title)
                        .font(theme.title(12))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                    if !b.subtitle.isEmpty {
                        Text(b.subtitle)
                            .font(theme.label(10))
                            .foregroundStyle(theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if more > 0 {
                        Text("+\(more) more")
                            .font(theme.label(10))
                            .foregroundStyle(theme.tertiary)
                            .lineLimit(1)
                    }
                    if let p = b.progress {
                        ThemedProgress(value: p)
                    }
                }
                .foregroundStyle(theme.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

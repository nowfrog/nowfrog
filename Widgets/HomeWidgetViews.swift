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
    /// A cover caption (up to two lines of 10 pt) plus its spacing.
    static let caption: CGFloat = 30
}

// MARK: - Shared pieces

/// "Thursday" over "24 December", and how many reminders are due. The screen themes (Cyberpunk, Terminal, Pixel):
/// "THURSDAY" over a lit "24.12"; the paper ones (Notebook, Swiss, E-ink, Minimal): a quiet weekday over a heavy date
/// (and a cursor in Terminal). Same two lines, same height.
struct DayHeader: View {
    let moment: WidgetMoment
    var big: CGFloat = 22
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                switch theme.header {
                case .numeric:
                    Text(moment.date.formatted(.dateTime.weekday(.wide)).uppercased())
                        .font(theme.caps(big * 0.55))
                        .tracking(theme.tracking(1.4))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                        .neonGlow(Neon.cyan, theme, radius: 4)
                        .widgetAccentable()
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(WidgetText.numericDate(moment.date))
                            .font(theme.display(big))
                            .foregroundStyle(theme.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .neonGlow(Neon.magenta, theme, radius: 8)
                        CursorMark(size: big * 0.8)
                    }
                case .dateFirst:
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
                case .weekdayFirst:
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
            let outlined = theme.traits.pill == .outlined
            let color = late ? theme.warn : (outlined ? theme.accent : theme.primary)
            WidgetLink(link: OpenLinkText.section(.reminders)) {
                HStack(spacing: 3) {
                    if theme.traits.symbols {
                        ThemeSymbol(name: late ? "exclamationmark.circle.fill" : "checklist", size: 11)
                    }
                    Text(theme.tagText("\(theme.count(moment.dueCount)) due"))
                }
                .font(outlined ? theme.caps(10) : theme.title(11))
                .tracking(outlined ? theme.tracking(0.7) : 0)
                .lineLimit(1)
                .themedPill(theme, color: color, horizontal: outlined ? 6 : 8, vertical: outlined ? 3 : 4)
                .neonGlow(color, theme, radius: 4)
                .widgetAccentable()
            }
        }
    }
}

struct EventRow: View {
    let event: WidgetEvent
    let now: Date
    var size: CGFloat = 13
    /// How far the title may shrink before it truncates (1: never, the Everything page keeps its type size).
    var minScale: CGFloat = 0.85
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let color = theme.eventColor(event.colorHex)
        WidgetLink(link: event.link) {
            HStack(spacing: 8) {
                EventMarker(color: color, size: size)
                Text(event.title)
                    .font(theme.title(size))
                    .lineLimit(1)
                    .minimumScaleFactor(minScale)
                Spacer(minLength: 4)
                Text(theme.tagText(WidgetText.eventTime(event, now: now)))
                    .font(theme.label(size - 2))
                    .foregroundStyle(theme.meta)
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
    var minScale: CGFloat = 0.85
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let overdue = reminder.isOverdue(at: now, calendar: .autoupdatingCurrent)
        let due = overdue && theme.words.saysOverdue ? "Overdue" : WidgetText.due(reminder, now: now)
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
                        .foregroundStyle(overdue && theme.paper ? theme.warn : theme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(minScale)
                    if reminder.flagged {
                        if theme.traits.symbols {
                            ThemeSymbol(name: "flag.fill", size: size - 4).foregroundStyle(theme.warn)
                        } else {
                            Text("!").font(theme.title(size)).foregroundStyle(theme.warn)
                        }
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

    /// The theme's check box: a circle, a (glowing) square, "[ ]" or a pixel box.
    private func checkBox(overdue: Bool) -> some View {
        CheckMark(size: size, color: overdue ? theme.warn : (theme.traits.check == .circle ? theme.secondary : theme.accent))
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
                    Label(theme.words.allClearToday, systemImage: "checkmark.circle")
                        .labelStyle(AllClearLabelStyle(showsIcon: theme.traits.symbols && !theme.traits.pixelIcons))
                        .font(theme.title(size))
                        .foregroundStyle(theme.meta)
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
                    // two lines, a little smaller when a word would not fit the column whole
                    FittingTitle(text: item.title, lines: 2, sizes: [10, 9, 8]) { theme.title($0) }
                        .foregroundStyle(theme.primary)
                        .fixedSize(horizontal: false, vertical: true)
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
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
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
                        .foregroundStyle(theme.meta)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                        .neonGlow(Neon.cyan, theme, radius: 4)
                }
                if let whenText {
                    if theme.isCyber || theme.id == .terminal || theme.id == .pixel {
                        Text("[\(theme.tagText(whenText))]")
                            .font(theme.caps(size - 1))
                            .foregroundStyle(theme.tag)
                            .lineLimit(1)
                            .fixedSize()
                            .widgetAccentable()
                    } else {
                        Text(whenText)
                            .font(theme.title(size - 1))
                            .lineLimit(1)
                            .fixedSize()
                            .themedPill(theme, color: isNew ? theme.accent : theme.primary, horizontal: 6, vertical: 1)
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
                        if theme.traits.symbols {
                            HStack(spacing: 3) {
                                ThemeSymbol(name: p.symbol, size: 10)
                                Text(p.text).lineLimit(1)
                            }
                        } else {
                            Text(theme.tagText(p.text)).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .font(theme.traits.symbols ? theme.label(11) : theme.caps(9.5))
            .tracking(theme.traits.symbols ? 0 : theme.tracking(0.6))
            .foregroundStyle(theme.meta.opacity(0.9))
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
    @Environment(\.shownRenderingMode) private var mode
    @Environment(\.widgetTheme) private var theme
    @Environment(\.widgetInsets) private var insets

    var body: some View {
        if let hero = moment.hero, theme.textOnly {
            // text only: the hero as words on paper
            VStack(alignment: .leading, spacing: 3) {
                ShelfLabel(text: Self.label(hero, now: moment.date))
                Spacer(minLength: 0)
                DisplayText(hero.title, size: 20, lines: 4, role: .headline)
                HeroSubtitle(item: hero, now: moment.date, size: 11)
                if let p = hero.progress { ThemedProgress(value: p, height: 3) }
            }
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .topTrailing) { DuePill(moment: moment).cornerInset(insets, .topTrailing) }
            .widgetURL(URL(string: hero.link))
        } else if let hero = moment.hero {
            // no picture: the kind's symbol on its own line at the top, the text below it, never on it
            let missing = CoverArt.isMissing(hero)
            ZStack(alignment: .bottomLeading) {
                CoverArt(item: hero, corner: 0, showsTitleWhenMissing: false, showsSymbolWhenMissing: false)
                if mode == .fullColor {
                    LinearGradient(colors: [.clear, .black.opacity(0.3), theme.overPicture.scrim.opacity(0.9)],
                                   startPoint: .top, endPoint: .bottom)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if missing {
                        ThemeSymbol(name: CoverArt.symbol(hero.kind), size: 20)
                            .foregroundStyle(.white.opacity(0.9))
                            .widgetAccentable()
                        Spacer(minLength: 4)
                    }
                    ShelfLabel(text: Self.label(hero, now: moment.date))
                    // the name gets three lines (shrinking a little first) before it ends in "…"
                    Text(theme.titleText(hero.title))
                        .font(theme.heading(18))
                        .lineLimit(3)
                        .minimumScaleFactor(0.75)
                        .neonGlow(Neon.magenta, theme, radius: 8)
                        .layoutPriority(1)
                    HeroSubtitle(item: hero, now: moment.date, size: 11)
                }
                .foregroundStyle(.white)
                // over the picture: the theme's dark colours, whatever the page's
                .environment(\.widgetTheme, theme.overPicture)
                .environment(\.colorScheme, .dark)
                .padding(insets)
                .frame(maxWidth: .infinity, maxHeight: missing ? CGFloat.infinity : nil, alignment: .bottomLeading)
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
                Text(theme.header == .numeric ? WidgetText.numericDate(moment.date) : moment.date.formatted(.dateTime.weekday(.wide).day()))
                    .font(theme.display(15))
                    .foregroundStyle(theme.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .neonGlow(Neon.magenta, theme, radius: 6)
                    .widgetAccentable()
                if let next = moment.next(calendar: .autoupdatingCurrent), !row.isEmpty {
                    WidgetLink(link: next.link) {
                        Text(theme.prompt(WidgetText.next(next, now: moment.date)))
                            .font(theme.label(11))
                            .foregroundStyle(theme.meta)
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
    @Environment(\.shownRenderingMode) private var mode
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
                if theme.textOnly {
                    RoundedRectangle(cornerRadius: theme.corner(12), style: .continuous)
                        .strokeBorder(theme.hairline, lineWidth: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CoverArt(item: item, useBackdrop: true, corner: 18, showsTitleWhenMissing: false,
                             showsSymbolWhenMissing: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if mode == .fullColor && !theme.textOnly {
                    LinearGradient(colors: [.black.opacity(compact ? 0.25 : 0), theme.overPicture.scrim.opacity(0.88)],
                                   startPoint: .top, endPoint: .bottom)
                        .clipShape(.rect(cornerRadius: theme.corner(18), style: .continuous))
                }
                VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                    // no picture: the symbol sits in its own space before the kicker, never on the text
                    HStack(spacing: 5) {
                        if !theme.textOnly && CoverArt.isMissing(item, useBackdrop: true) {
                            ThemeSymbol(name: CoverArt.symbol(item.kind), size: 11)
                                .widgetAccentable()
                        }
                        ShelfLabel(text: SmallTodayView.label(item, now: moment.date))
                    }
                    Text(theme.titleText(item.title))
                        .font(theme.heading(compact ? 19 : 24))
                        .lineLimit(compact ? 1 : 2)
                        .minimumScaleFactor(0.75)
                        .neonGlow(Neon.magenta, theme, radius: 8)
                        .layoutPriority(1)
                    HeroSubtitle(item: item, now: moment.date, size: compact ? 11 : 12)
                }
                .foregroundStyle(theme.textOnly ? theme.primary : .white)
                .environment(\.widgetTheme, theme.textOnly ? theme : theme.overPicture)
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
                        .lineLimit(3)
                        .minimumScaleFactor(0.85)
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

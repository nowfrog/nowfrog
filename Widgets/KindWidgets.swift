import SwiftUI
import WidgetKit
import NowfrogCore

// One Home Screen widget per kind of content (each in the gallery on its own, every Home size, every style), plus the
// two extra-large pages (`PageViews.swift`). Every page measures itself and plans its rows with `WidgetLayout`; rows
// and blocks get fixed heights, so the plan is what is drawn: the header is never clipped and the lowest-priority
// parts drop first.

enum HomeKind: String, CaseIterable, Sendable {
    case reminders, agenda, watch, read, play, listen, counters, nextUp, focus, everything

    var kindID: String { "com.nowfrog.widgets." + rawValue }

    var displayName: String {
        switch self {
        case .reminders: return "Reminders"
        case .agenda: return "Agenda"
        case .watch: return "Watch"
        case .read: return "Read"
        case .play: return "Play"
        case .listen: return "Listen"
        case .counters: return "Counters"
        case .nextUp: return "Next up"
        case .focus: return "Focus"
        case .everything: return "Everything"
        }
    }

    var summary: String {
        switch self {
        case .reminders: return "Your open reminders. Check them off right from the widget."
        case .agenda: return "Today's and tomorrow's events."
        case .watch: return "The next episode and tonight's film."
        case .read: return "The books you're reading, with your progress."
        case .play: return "The games you're playing."
        case .listen: return "This week's discoveries or what you played last."
        case .counters: return "Today's counts."
        case .nextUp: return "The next thing: an event, a reminder or an episode."
        case .focus: return "A full page of agenda and reminders, with a small Up Next."
        case .everything: return "Your day at a glance: the agenda, what you're watching, reading and playing, music and a summary."
        }
    }

    var families: [WidgetFamily] {
        switch self {
        case .focus, .everything: return HomeFamilies.page
        default: return HomeFamilies.all
        }
    }

    /// The cover behind the Classic and Poster backgrounds.
    func backdrop(_ m: WidgetMoment) -> WidgetItem? {
        switch self {
        case .watch: return m.tv.first ?? m.movie
        case .read: return m.books.first
        case .play: return m.games.first
        case .listen: return m.music?.items.first
        default: return m.hero
        }
    }

    @MainActor var configuration: some WidgetConfiguration {
        AppIntentConfiguration(kind: kindID, intent: StyleWidgetIntent.self, provider: StyledProvider()) { entry in
            KindWidgetView(kind: self, entry: entry)
        }
        .configurationDisplayName(displayName)
        .description(summary)
        .supportedFamilies(families)
    }

    /// Kinds that can draw a cover edge to edge (the small poster, the Poster style): the system content margins are
    /// off and the text is inset by `widgetInsets`. The others keep the system margins.
    var isFullBleed: Bool {
        switch self {
        case .watch, .read, .play, .listen, .nextUp: return true
        case .reminders, .agenda, .counters, .focus, .everything: return false
        }
    }

    /// `configuration` without the system content margins, for the full-bleed kinds.
    @MainActor var fullBleedConfiguration: some WidgetConfiguration { configuration.contentMarginsDisabled() }
}

struct RemindersWidget: Widget { var body: some WidgetConfiguration { HomeKind.reminders.configuration } }
struct AgendaWidget: Widget { var body: some WidgetConfiguration { HomeKind.agenda.configuration } }
struct WatchWidget: Widget { var body: some WidgetConfiguration { HomeKind.watch.fullBleedConfiguration } }
struct ReadWidget: Widget { var body: some WidgetConfiguration { HomeKind.read.fullBleedConfiguration } }
struct PlayWidget: Widget { var body: some WidgetConfiguration { HomeKind.play.fullBleedConfiguration } }
struct ListenWidget: Widget { var body: some WidgetConfiguration { HomeKind.listen.fullBleedConfiguration } }
struct CountersWidget: Widget { var body: some WidgetConfiguration { HomeKind.counters.configuration } }
struct NextUpWidget: Widget { var body: some WidgetConfiguration { HomeKind.nextUp.fullBleedConfiguration } }
struct FocusWidget: Widget { var body: some WidgetConfiguration { HomeKind.focus.configuration } }
struct EverythingWidget: Widget { var body: some WidgetConfiguration { HomeKind.everything.configuration } }

struct KindWidgetView: View {
    let kind: HomeKind
    let entry: TodayEntry
    @Environment(\.shownFamily) private var family

    var body: some View {
        ThemedWidget(theme: entry.theme, hero: kind.backdrop(entry.moment), date: entry.date, marginsApplied: !kind.isFullBleed) {
            if entry.hasData {
                content
            } else {
                OpenAppPrompt()
            }
        }
    }

    @ViewBuilder private var content: some View {
        let m = entry.moment
        switch kind {
        case .reminders: RemindersKindView(moment: m, family: family)
        case .agenda: AgendaKindView(moment: m, family: family)
        case .watch, .read, .play, .listen: ShelfKindView(kind: kind, moment: m, family: family)
        case .counters: CountersKindView(moment: m, family: family)
        case .nextUp: NextUpKindView(moment: m, family: family)
        case .focus: FocusPageView(moment: m)
        case .everything: EverythingPageView(moment: m)
        }
    }
}

// MARK: - Shared

enum KindMetrics {
    /// The one-line HUD header.
    static let hud: CGFloat = 14
    /// HUD, the big title and the rule under it.
    static let bigHeader: CGFloat = 50
    static let footer: CGFloat = 13

    static func isBig(_ family: WidgetFamily) -> Bool { family == .systemLarge || family.isPage }
}

/// The top line of a kind widget: "// tasks ……… 03" (Cyberpunk), "$ tasks ▌ ……… 03" (Terminal), "REMINDERS ……… 3"
/// otherwise.
struct KindHeader: View {
    let title: String
    var symbol: String?
    var trailing: String?
    var warn = false
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            if theme.isScreen {
                Text(title.contains("://") || title.hasPrefix("~/") ? title : theme.kicker(title))
                    .font(theme.caps(9.5))
                    .tracking(theme.tracking(1.1))
                    .foregroundStyle(theme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .neonGlow(Neon.cyan, theme, radius: 3)
                    .widgetAccentable()
                CursorMark(size: 10)
            } else {
                ShelfLabel(text: title, symbol: symbol)
            }
            Spacer(minLength: 4)
            if let trailing {
                Text(theme.tagText(trailing))
                    .font(theme.caps(10))
                    .tracking(theme.tracking(0.7))
                    .foregroundStyle(warn ? theme.warn : (theme.isScreen ? theme.highlight : theme.secondary))
                    .lineLimit(1)
                    .fixedSize()
                    .widgetAccentable()
            }
        }
        .frame(height: KindMetrics.hud)
    }
}

/// HUD line, a big title ("TASK_QUEUE" in Cyberpunk) and a rule: `KindMetrics.bigHeader` tall.
struct BigKindHeader: View {
    let hud: String
    let title: String
    var symbol: String?
    var trailing: String?
    var warn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            KindHeader(title: hud, symbol: symbol, trailing: trailing, warn: warn)
            DisplayText(title, size: 22)
                .frame(height: 27, alignment: .leading)
            ThemeRule()
        }
        .frame(height: KindMetrics.bigHeader, alignment: .topLeading)
    }
}

/// A one-line status at the bottom: "7 OPEN ▮ 1 OVERDUE".
struct StatusLine: View {
    let parts: [String]
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        Text(theme.isScreen ? theme.tagText(parts.joined(separator: " ▮ ")) : parts.joined(separator: " · "))
            .font(theme.isScreen ? theme.caps(9) : theme.label(11))
            .tracking(theme.isScreen ? theme.tracking(1) : 0)
            .foregroundStyle(theme.isScreen ? theme.accent.opacity(0.75) : theme.secondary)
            .lineLimit(1)
            .frame(height: KindMetrics.footer, alignment: .leading)
            .widgetAccentable()
    }
}

/// Nothing to show for this kind.
struct EmptyKindView: View {
    let title: String
    let symbol: String
    let text: String
    @Environment(\.widgetTheme) private var theme
    @Environment(\.widgetInsets) private var insets

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            KindHeader(title: title, symbol: symbol)
            Spacer(minLength: 0)
            ThemeSymbol(name: symbol, size: 22)
                .foregroundStyle(theme.isScreen ? theme.highlight : theme.tertiary)
                .neonGlow(Neon.magenta, theme)
                .widgetAccentable()
            Text(theme.prompt(text))
                .font(theme.title(13))
                .foregroundStyle(theme.secondary)
                .lineLimit(2)
        }
        .padding(insets)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Reminders

/// Open reminders (due, overdue, then undated) with their check boxes. Small: the count, big, and the first few.
struct RemindersKindView: View {
    let moment: WidgetMoment
    let family: WidgetFamily
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        MeasuredPage { size in
            if family == .systemSmall {
                small(size)
            } else {
                page(size)
            }
        }
    }

    private var rows: [WidgetReminder] { moment.openReminders }
    private var count: Int { moment.dueCount > 0 ? moment.dueCount : rows.count }
    private var countLabel: String { moment.dueCount > 0 ? "due today" : "open" }

    private func small(_ size: CGSize) -> some View {
        let rowH: CGFloat = 17, gap: CGFloat = 4
        let top = KindMetrics.hud + 6 + 44 + 6
        let fit = max(0, Int(((size.height - top + gap) / (rowH + gap)).rounded(.down)))
        return VStack(alignment: .leading, spacing: 6) {
            KindHeader(title: "Tasks", symbol: "checklist", trailing: theme.count(rows.count),
                       warn: moment.overdueCount > 0)
            WidgetLink(link: OpenLinkText.section(.reminders)) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    DisplayText("\(count)", size: 40)
                    Text(theme.tagText(countLabel))
                        .font(theme.caps(10))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                        .neonGlow(Neon.cyan, theme, radius: 4)
                }
                .frame(height: 44, alignment: .bottomLeading)
            }
            VStack(alignment: .leading, spacing: gap) {
                ForEach(Array(rows.prefix(min(3, fit)))) { r in
                    ReminderRow(reminder: r, now: moment.date, size: 12).frame(height: rowH)
                }
            }
        }
    }

    private func page(_ size: CGSize) -> some View {
        let big = KindMetrics.isBig(family)
        let rowH: CGFloat = family.isPage ? 21 : 19
        let gap: CGFloat = big ? 10 : 8
        let header = big ? KindMetrics.bigHeader : KindMetrics.hud
        let plan = WidgetLayout.list(height: Double(size.height), header: Double(header), gap: Double(gap),
                                     rows: .init(items: rows.count, cap: family.isPage ? 18 : 12, rowHeight: Double(rowH),
                                                 rowGap: 5),
                                     footer: big ? Double(KindMetrics.footer) : nil)
        let trailing = big ? WidgetText.numericDate(moment.date) : theme.count(rows.count)
        return VStack(alignment: .leading, spacing: gap) {
            if big {
                BigKindHeader(hud: theme.path("reminders", title: "Reminders"), title: theme.words.remindersTitle,
                              symbol: "checklist", trailing: trailing)
            } else {
                KindHeader(title: "Tasks", symbol: "checklist", trailing: trailing, warn: moment.overdueCount > 0)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(rows.prefix(plan.agendaRows))) { r in
                    ReminderRow(reminder: r, now: moment.date, size: family.isPage ? 14 : 13).frame(height: rowH)
                }
                if rows.isEmpty { AllClearRow().frame(height: rowH) }
            }
            Spacer(minLength: 0)
            if plan.showsFooter {
                StatusLine(parts: statusParts)
            }
        }
    }

    private var statusParts: [String] {
        var parts = ["\(rows.count) open"]
        if moment.overdueCount > 0 { parts.append("\(moment.overdueCount) overdue") }
        if theme.isScreen { parts.insert("sync ok", at: 0) }
        return parts
    }
}

struct AllClearRow: View {
    var size: CGFloat = 13
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        Label(theme.words.allClear, systemImage: "checkmark.circle")
            .labelStyle(AllClearLabelStyle(showsIcon: theme.traits.symbols && !theme.traits.pixelIcons))
            .font(theme.title(size))
            .foregroundStyle(theme.meta)
            .lineLimit(1)
            .neonGlow(Neon.cyan, theme, radius: 4)
    }
}

// MARK: - Agenda

/// Today's events and dated reminders (as the app's Calendar shows them together: overdue reminders on top, then the
/// all-day items, then by time), then tomorrow's under a "Tomorrow" line.
struct AgendaKindView: View {
    let moment: WidgetMoment
    let family: WidgetFamily
    @Environment(\.widgetTheme) private var theme

    enum Line: Identifiable {
        case entry(WidgetAgendaEntry, today: Bool)
        case day(String)

        var id: String {
            switch self {
            case .entry(let e, let today): return (today ? "t:" : "n:") + e.id
            case .day(let d): return "day:" + d
            }
        }
    }

    static func lines(_ m: WidgetMoment) -> [Line] {
        var out = m.agendaWithReminders.map { Line.entry($0, today: true) }
        let tomorrow = m.tomorrowWithReminders
        if !tomorrow.isEmpty {
            out.append(.day("Tomorrow"))
            out += tomorrow.map { Line.entry($0, today: false) }
        }
        return out
    }

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private func page(_ size: CGSize) -> some View {
        let lines = Self.lines(moment)
        let big = KindMetrics.isBig(family)
        let small = family == .systemSmall
        // small: two-line rows (the name over its time), so the name gets the whole width
        let rowH: CGFloat = small ? 30 : (family.isPage ? 21 : 19)
        let gap: CGFloat = big ? 10 : 6
        let header = big ? KindMetrics.bigHeader : KindMetrics.hud
        let plan = WidgetLayout.list(height: Double(size.height), header: Double(header), gap: Double(gap),
                                     rows: .init(items: lines.count, cap: family.isPage ? 18 : 12, rowHeight: Double(rowH),
                                                 rowGap: 5),
                                     footer: nil)
        // today's events and reminders together
        let count = moment.agendaWithReminders.count
        let trailing = "\(count) today"
        var shown = Array(lines.prefix(plan.agendaRows))
        // never end on a lone "Tomorrow" line
        if case .day? = shown.last { shown.removeLast() }
        return VStack(alignment: .leading, spacing: gap) {
            if big {
                BigKindHeader(hud: theme.path("calendar", title: "Agenda"), title: theme.words.agendaTitle,
                              symbol: "calendar", trailing: trailing)
            } else {
                KindHeader(title: "Agenda", symbol: "calendar", trailing: trailing)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(shown) { line in
                    row(line, size: small ? 12 : (family.isPage ? 14 : 13)).frame(height: rowH)
                }
                if shown.isEmpty {
                    if let next = moment.nextEvent {
                        // not today: always with its day ("Tomorrow", "Wed", "30 Dec")
                        AgendaEventLine(event: next, now: moment.date, time: WidgetText.eventTime(next, now: moment.date),
                                        size: small ? 12 : 13, timeWidth: nil, stacked: small)
                            .frame(height: rowH)
                    } else {
                        AllClearRow(size: small ? 12 : 13).frame(height: rowH)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func row(_ line: Line, size: CGFloat) -> some View {
        switch line {
        case .day(let d):
            Text(theme.kicker(d))
                .font(theme.caps(size - 3))
                .tracking(1.2)
                .foregroundStyle(theme.label)
                .frame(maxHeight: .infinity, alignment: .bottomLeading)
                .widgetAccentable()
        case .entry(.event(let e), let today):
            AgendaEventLine(event: e, now: moment.date, time: Self.time(e, today: today, now: moment.date), size: size,
                            stacked: family == .systemSmall)
        case .entry(.reminder(let r, let overdue), _):
            AgendaReminderLine(reminder: r, overdue: overdue, time: Self.time(r, overdue: overdue), size: size,
                               stacked: family == .systemSmall)
        }
    }

    static func time(_ r: WidgetReminder, overdue: Bool) -> String {
        if overdue { return "Overdue" }
        guard let due = r.due, r.hasTime else { return "All day" }
        return WidgetText.time(due)
    }

    static func time(_ e: WidgetEvent, today: Bool, now: Date) -> String {
        if e.isAllDay { return "All day" }
        if today && e.start <= now && e.end > now { return "Now" }
        return WidgetText.time(e.start)
    }
}

/// "10:00  Lab meeting": the time first (cyan in Cyberpunk), the calendar's colour, the title.
struct AgendaEventLine: View {
    let event: WidgetEvent
    let now: Date
    let time: String
    var size: CGFloat = 13
    /// The time column's width; nil sizes it to its text (the next event on another day: "Wed 9:00 AM", "30 Dec").
    var timeWidth: CGFloat? = 0
    /// The small size: the name gets the row's whole width, the time goes under it.
    var stacked = false
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let color = theme.eventColor(event.colorHex)
        WidgetLink(link: event.link) {
            AgendaLineLayout(time: time, timeColor: theme.meta, title: event.title, titleColor: theme.primary, size: size,
                             timeWidth: timeWidth, stacked: stacked) {
                Rectangle()
                    .fill(color)
                    .frame(width: theme.isCyber ? 2 : (theme.id == .swiss ? 5 : 3), height: stacked ? size * 2 + 4 : size + 4)
                    .neonGlow(color, theme, radius: 3)
                    .widgetAccentable()
            }
        }
    }
}

/// A reminder among the events: the same time column, then the theme's check box where an event has its colour bar
/// (in the warning colour when overdue). Tapping opens it in Reminders.
struct AgendaReminderLine: View {
    let reminder: WidgetReminder
    let overdue: Bool
    let time: String
    var size: CGFloat = 13
    var stacked = false
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        WidgetLink(link: reminder.link) {
            AgendaLineLayout(time: time, timeColor: overdue ? theme.warn : theme.meta, title: reminder.title,
                             titleColor: overdue && theme.paper ? theme.warn : theme.primary, size: size, timeWidth: 0,
                             stacked: stacked) {
                CheckMark(size: size - 1, color: overdue ? theme.warn
                                                         : (theme.traits.check == .circle ? theme.secondary : theme.accent))
                    .widgetAccentable()
            }
        }
    }
}

/// An agenda row: time, marker (colour bar or check box), name; stacked (small): marker, then the name over the time.
struct AgendaLineLayout<Marker: View>: View {
    let time: String
    let timeColor: Color
    let title: String
    let titleColor: Color
    let size: CGFloat
    let timeWidth: CGFloat?
    let stacked: Bool
    @ViewBuilder let marker: Marker
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if stacked {
            HStack(spacing: 6) {
                marker
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(theme.title(size))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    timeText
                }
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 8) {
                Group {
                    if let timeWidth {
                        timeText
                            .minimumScaleFactor(0.7)
                            .frame(width: timeWidth > 0 ? timeWidth : size * 4, alignment: .leading)
                    } else {
                        timeText.fixedSize()
                    }
                }
                marker
                Text(title)
                    .font(theme.title(size))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
        }
    }

    private var timeText: some View {
        Text(theme.tagText(time))
            .font(theme.isScreen ? theme.caps(size - 1) : theme.label(size - 1))
            .foregroundStyle(timeColor)
            .lineLimit(1)
            .neonGlow(Neon.cyan, theme, radius: 4)
    }
}

// MARK: - Watch, Read, Play, Listen

/// One shelf: the first item big (a poster on the small size), the next ones as rows on the bigger sizes.
struct ShelfKindView: View {
    let kind: HomeKind
    let moment: WidgetMoment
    let family: WidgetFamily
    @Environment(\.widgetTheme) private var theme

    private var shelf: (items: [WidgetItem], square: Bool) {
        switch kind {
        case .watch: return (moment.tv + [moment.movie].compactMap { $0 }, false)
        case .read: return (moment.books, false)
        case .play: return (moment.games, false)
        case .listen:
            guard let m = moment.music else { return ([], true) }
            let head = WidgetItem(id: "music", kind: m.isWeekly ? .playlist : .track, title: MusicStrip.title(m),
                                  subtitle: MusicStrip.subtitle(m), image: m.items.first?.image, link: m.link)
            return ([head] + (m.isWeekly ? [] : Array(m.items.dropFirst())), true)
        default: return ([], false)
        }
    }

    private var title: (String, String, String) {
        switch kind {
        case .watch: return ("Watch", "play.tv", "Nothing up next")
        case .read: return ("Read", "book", "Not reading anything")
        case .play: return ("Play", "gamecontroller", "Not playing anything")
        default: return ("Listen", "music.note", "Nothing played lately")
        }
    }

    private func kicker(_ item: WidgetItem) -> String {
        if kind == .listen, let m = moment.music { return m.isWeekly ? "This week" : "Last played" }
        return SmallTodayView.label(item, now: moment.date)
    }

    private func subtitle(_ item: WidgetItem) -> String {
        if let p = item.progress, item.kind == .book {
            return [item.subtitle, "\(Int((p * 100).rounded()))%"].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return WidgetText.subtitle(item, now: moment.date)
    }

    private func moreLine(_ item: WidgetItem) -> String {
        item.kind == .movie ? "+ movie: \(item.title)" : "+ \(item.title)"
    }

    var body: some View {
        let content = shelf
        let items = content.items
        let square = content.square
        if let first = items.first {
            let rest = Array(items.dropFirst())
            if theme.posterLayout || (family == .systemSmall && !theme.textOnly) {
                poster(first, rest: rest)
            } else {
                MeasuredPage { size in
                    if KindMetrics.isBig(family) && !rest.isEmpty {
                        bigPage(first, rest: rest, square: square, size: size)
                    } else {
                        band(first, rest: rest, square: square, height: size.height, moreLines: 2)
                    }
                }
            }
        } else {
            EmptyKindView(title: title.0, symbol: title.1, text: title.2)
        }
    }

    // MARK: Poster

    private func poster(_ item: WidgetItem, rest: [WidgetItem]) -> some View {
        let lines = family == .systemSmall ? 0 : (family == .systemMedium ? 1 : (family.isPage ? 5 : 3))
        let size: CGFloat = family == .systemSmall ? 17 : (family == .systemMedium ? 24 : (family.isPage ? 40 : 32))
        return PosterPage(item: kind == .listen ? (moment.music?.items.first ?? item) : item, kicker: kicker(item),
                          title: item.title, subtitle: subtitle(item), titleSize: size,
                          titleLines: 3, useBackdrop: family == .systemMedium) {
            if let p = item.progress, item.kind == .book {
                ThemedProgress(value: p, height: 3).frame(maxWidth: 160).padding(.top, 2)
            }
            ForEach(Array(rest.prefix(lines))) { r in
                Text(moreLine(r))
                    .font(theme.label(11))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .widgetURL(URL(string: item.link))
    }

    // MARK: Band (medium, and the top of the bigger sizes)

    /// The cover on the left (none in Minimal), the label, the title, the subtitle, the progress, "+ next" lines.
    private func band(_ item: WidgetItem, rest: [WidgetItem], square: Bool, height: CGFloat, moreLines: Int) -> some View {
        let coverH = height
        let coverW = square ? coverH : (coverH * 2 / 3).rounded(.down)
        let titleSize: CGFloat = height > 200 ? 26 : (height > 120 ? 20 : 17)
        return HStack(alignment: .top, spacing: 12) {
            if !theme.textOnly {
                WidgetLink(link: item.link) {
                    art(item, square: square)
                        .frame(width: coverW, height: coverH)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                KindHeader(title: kicker(item), symbol: title.1)
                WidgetLink(link: item.link) {
                    VStack(alignment: .leading, spacing: 4) {
                        // the name wraps to three lines on the taller bands before it truncates
                        DisplayText(item.title, size: titleSize, lines: height > 120 ? 3 : 2, role: .headline)
                            .layoutPriority(1)
                        if item.kind == .episode {
                            HeroSubtitle(item: item, now: moment.date, size: 12)
                        } else if !subtitle(item).isEmpty {
                            Text(subtitle(item))
                                .font(theme.label(12))
                                .foregroundStyle(theme.meta)
                                .lineLimit(1)
                        }
                        if let p = item.progress, item.kind == .book {
                            ThemedProgress(value: p, height: 4)
                        }
                    }
                }
                Spacer(minLength: 0)
                ForEach(Array(rest.prefix(moreLines))) { r in
                    WidgetLink(link: r.link) {
                        Text(theme.tagText(moreLine(r)))
                            .font(theme.label(10.5))
                            .foregroundStyle(theme.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: height)
    }

    @ViewBuilder private func art(_ item: WidgetItem, square: Bool) -> some View {
        if kind == .listen, let m = moment.music, m.items.count >= 4 {
            // the week's mix: a 2×2 mosaic of its artworks
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    CoverArt(item: m.items[0], corner: 0, showsTitleWhenMissing: false)
                    CoverArt(item: m.items[1], corner: 0, showsTitleWhenMissing: false)
                }
                HStack(spacing: 0) {
                    CoverArt(item: m.items[2], corner: 0, showsTitleWhenMissing: false)
                    CoverArt(item: m.items[3], corner: 0, showsTitleWhenMissing: false)
                }
            }
            .clipShape(.rect(cornerRadius: theme.corner(12), style: .continuous))
            .chromatic(theme)
        } else {
            CoverArt(item: kind == .listen ? (moment.music?.items.first ?? item) : item, corner: 12, showsTitleWhenMissing: true)
        }
    }

    // MARK: Large and extra-large

    private func bigPage(_ item: WidgetItem, rest: [WidgetItem], square: Bool, size: CGSize) -> some View {
        let gap: CGFloat = 10
        let bandH = (family.isPage ? min(size.height * 0.45, 250) : min(size.height * 0.5, 170)).rounded(.down)
        let rowH: CGFloat = family.isPage ? 54 : 46
        let plan = WidgetLayout.list(height: Double(size.height), header: Double(bandH + gap + 1), gap: Double(gap),
                                     rows: .init(items: rest.count, cap: 8, rowHeight: Double(rowH), rowGap: 8),
                                     footer: nil)
        return VStack(alignment: .leading, spacing: gap) {
            band(item, rest: [], square: square, height: bandH, moreLines: 0)
            ThemeRule()
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(rest.prefix(plan.agendaRows))) { r in
                    ShelfRow(item: r, now: moment.date, square: square, height: rowH)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// A row on a shelf: a small cover (none in Minimal), the title, the subtitle and a progress bar for a book.
struct ShelfRow: View {
    let item: WidgetItem
    let now: Date
    var square = false
    let height: CGFloat
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        WidgetLink(link: item.link) {
            HStack(spacing: 10) {
                if !theme.textOnly {
                    CoverArt(item: item, corner: 6, showsTitleWhenMissing: false)
                        .frame(width: square ? height : (height * 2 / 3).rounded(.down), height: height)
                }
                // the title on two lines when it needs them, dropping the subtitle if the row is then full
                ViewThatFits(in: .vertical) {
                    text(titleLines: 2, subtitle: true)
                    text(titleLines: 2, subtitle: false)
                    text(titleLines: 1, subtitle: false)
                }
                Spacer(minLength: 0)
            }
            .frame(height: height)
        }
    }

    private func text(titleLines: Int, subtitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(theme.title(13))
                .foregroundStyle(theme.primary)
                .lineLimit(titleLines)
                .minimumScaleFactor(0.85)
            if subtitle {
                Text(WidgetText.subtitle(item, now: now))
                    .font(theme.label(11))
                    .foregroundStyle(theme.isScreen ? theme.meta.opacity(0.85) : theme.secondary)
                    .lineLimit(1)
            }
            if let p = item.progress, item.kind == .book {
                ThemedProgress(value: p, height: 3).padding(.top, 2)
            }
        }
    }
}

// MARK: - Counters

/// Today's counts in a grid: the value big, the name under it, a bar towards the daily goal.
struct CountersKindView: View {
    let moment: WidgetMoment
    let family: WidgetFamily
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        if moment.counters.isEmpty {
            EmptyKindView(title: "Counters", symbol: "plusminus", text: "No counters yet")
        } else {
            MeasuredPage { size in page(size) }
        }
    }

    private func page(_ size: CGSize) -> some View {
        let big = KindMetrics.isBig(family)
        let gap: CGFloat = 10
        let header = big ? KindMetrics.bigHeader : KindMetrics.hud
        let columns = family == .systemMedium ? 3 : 2
        let minCell: CGFloat = family == .systemSmall ? 40 : 46
        let avail = max(0, size.height - header - gap)
        let maxRows = max(1, Int(((avail + gap) / (minCell + gap)).rounded(.down)))
        let shown = Array(moment.counters.prefix(columns * maxRows))
        let rows = max(1, (shown.count + columns - 1) / columns)
        let cellH = ((avail - CGFloat(rows - 1) * gap) / CGFloat(rows)).rounded(.down)
        let valueSize = max(16, min(cellH * 0.48, family.isPage ? 52 : 40))
        let cellW = ((size.width - CGFloat(columns - 1) * gap) / CGFloat(columns)).rounded(.down)
        return VStack(alignment: .leading, spacing: gap) {
            if big {
                BigKindHeader(hud: theme.path("counters", title: "Counters"), title: "Counters", symbol: "plusminus",
                              trailing: dayOfYear)
            } else {
                KindHeader(title: "Counters", symbol: "plusminus", trailing: dayOfYear)
            }
            VStack(alignment: .leading, spacing: gap) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(alignment: .top, spacing: gap) {
                        ForEach((r * columns)..<min(shown.count, (r + 1) * columns), id: \.self) { i in
                            CounterCell(counter: shown[i], index: i, valueSize: valueSize)
                                .frame(width: cellW, height: cellH, alignment: .topLeading)
                        }
                    }
                }
            }
        }
    }

    private var dayOfYear: String {
        let d = Calendar.autoupdatingCurrent.ordinality(of: .day, in: .year, for: moment.date) ?? 0
        return "Day \(d)"
    }
}

struct CounterCell: View {
    let counter: WidgetCounter
    let index: Int
    let valueSize: CGFloat
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        let own = WidgetPalette.hex(counter.colorHex)
        WidgetLink(link: counter.link) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    DisplayText("\(counter.today)", size: valueSize, color: theme.cycle(index, own: theme.posterLayout ? nil : own))
                    if let goal = counter.goal, goal > 0 {
                        Text("/\(goal)")
                            .font(theme.label(max(10, valueSize * 0.36)))
                            .foregroundStyle(theme.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                HStack(spacing: 4) {
                    if theme.traits.symbols {
                        ThemeSymbol(name: counter.symbol, size: 9.5)
                            .foregroundStyle(theme.paper ? theme.primary.opacity(0.6) : (own ?? theme.secondary))
                            .widgetAccentable()
                    }
                    Text(theme.isCyber || theme.id == .terminal ? counter.name.lowercased() : theme.titleText(counter.name))
                        .foregroundStyle(theme.label)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
                .font(theme.caps(9.5))
                if let goal = counter.goal, goal > 0 {
                    ThemedProgress(value: Double(counter.today) / Double(goal), height: 3)
                        .padding(.top, 2)
                }
            }
        }
    }
}

// MARK: - Next up

/// The next thing, as one hero: an episode or film as a cover; an event or a reminder as big type (a reminder with
/// its check box). The bigger sizes add what comes after.
struct NextUpKindView: View {
    let moment: WidgetMoment
    let family: WidgetFamily
    @Environment(\.widgetTheme) private var theme

    enum Hero {
        case item(WidgetItem)
        case event(WidgetEvent)
        case reminder(WidgetReminder)
    }

    static func hero(_ m: WidgetMoment) -> Hero? {
        switch m.next(calendar: .autoupdatingCurrent) {
        case .event(let e)?: return .event(e)
        case .reminder(let r)?: return .reminder(r)
        case .episode(let i)?: return .item(i)
        case nil: return m.hero.map(Hero.item)
        }
    }

    var body: some View {
        switch Self.hero(moment) {
        case .item(let item)?:
            if theme.textOnly {
                MeasuredPage { size in textHero(size) { itemText(item, size: size) } }
            } else if theme.posterLayout || family == .systemSmall || family == .systemMedium {
                PosterPage(item: item, kicker: "Next up · " + SmallTodayView.label(item, now: moment.date), title: item.title,
                           subtitle: WidgetText.subtitle(item, now: moment.date),
                           titleSize: family == .systemSmall ? 17 : (family == .systemMedium ? 22 : (family.isPage ? 40 : 30)),
                           titleLines: 3, useBackdrop: family == .systemMedium) {
                    if KindMetrics.isBig(family) && moment.agendaCount > 0 {
                        AgendaList(moment: moment, limit: family.isPage ? 5 : 3, size: 13, spacing: 6).padding(.top, 8)
                    }
                }
                .widgetURL(URL(string: item.link))
            } else {
                MeasuredPage { size in coverHero(item, size: size) }
            }
        case .event(let e)?:
            MeasuredPage { size in textHero(size) { eventText(e, size: size) } }
        case .reminder(let r)?:
            MeasuredPage { size in textHero(size) { reminderText(r, size: size) } }
        case nil:
            EmptyKindView(title: "Next up", symbol: "sparkles", text: "Nothing coming up")
        }
    }

    private var bigNumber: CGFloat {
        switch family {
        case .systemSmall: return 30
        case .systemMedium: return 34
        case .systemLarge: return 46
        default: return 56
        }
    }

    /// The hero's block on top; on the bigger sizes the next agenda rows under it.
    private func textHero<H: View>(_ size: CGSize, @ViewBuilder hero: () -> H) -> some View {
        let big = KindMetrics.isBig(family)
        let heroH = big ? (size.height * 0.5).rounded(.down) : size.height
        let rows = big ? max(0, Int(((size.height - heroH - 10 + 6) / (WidgetMetrics.row + 6)).rounded(.down))) : 0
        return VStack(alignment: .leading, spacing: 10) {
            hero()
                .frame(height: heroH, alignment: .topLeading)
                .clipped()
            if rows > 0 {
                ThemeRule()
                AgendaList(moment: moment, limit: min(rows - 1, 8), size: 13, spacing: 6)
            }
            Spacer(minLength: 0)
        }
    }

    private func itemText(_ item: WidgetItem, size: CGSize) -> some View {
        WidgetLink(link: item.link) {
            VStack(alignment: .leading, spacing: 4) {
                KindHeader(title: "Next up", symbol: "sparkles", trailing: SmallTodayView.label(item, now: moment.date))
                Spacer(minLength: 0)
                DisplayText(item.title, size: bigNumber * 0.7, lines: 4, role: .headline)
                HeroSubtitle(item: item, now: moment.date, size: 12)
                if let p = item.progress { ThemedProgress(value: p, height: 3) }
            }
        }
    }

    private func eventText(_ e: WidgetEvent, size: CGSize) -> some View {
        let color = theme.eventColor(e.colorHex)
        let soon = !e.isAllDay && e.start > moment.date
        return WidgetLink(link: e.link) {
            VStack(alignment: .leading, spacing: 4) {
                KindHeader(title: "Next up", symbol: "calendar", trailing: WidgetText.day(e.start, now: moment.date))
                Spacer(minLength: 0)
                DisplayText(e.isAllDay ? "All day" : WidgetText.time(e.start), size: bigNumber,
                            color: theme.isScreen ? theme.accent : nil)
                HStack(spacing: 8) {
                    Rectangle().fill(color).frame(width: 3, height: bigNumber * 0.5).widgetAccentable()
                    Text(e.title)
                        .font(theme.title(bigNumber * 0.42))
                        .foregroundStyle(theme.primary)
                        .lineLimit(3)
                        .minimumScaleFactor(0.75)
                }
                if soon {
                    Text("in \(Text(e.start, style: .relative))")
                        .font(theme.label(11))
                        .foregroundStyle(theme.isScreen ? theme.tag : theme.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func reminderText(_ r: WidgetReminder, size: CGSize) -> some View {
        let overdue = r.isOverdue(at: moment.date, calendar: .autoupdatingCurrent)
        let due = overdue ? "Overdue" : (WidgetText.due(r, now: moment.date) ?? "Reminder")
        return VStack(alignment: .leading, spacing: 4) {
            KindHeader(title: "Next up", symbol: "checklist", trailing: due, warn: overdue)
            Spacer(minLength: 0)
            WidgetLink(link: r.link) {
                DisplayText(r.title, size: bigNumber * 0.62, lines: 4, color: overdue ? theme.warn : nil, role: .headline)
            }
            Button(intent: CompleteReminderIntent(id: r.id)) {
                Label(theme.words.markDone, systemImage: "checkmark")
                    .labelStyle(AllClearLabelStyle(showsIcon: theme.traits.symbols && !theme.traits.pixelIcons))
                    .font(theme.caps(11))
                    .themedPill(theme, color: theme.isScreen ? theme.accent : theme.primary, horizontal: 10, vertical: 5)
                    .neonGlow(Neon.cyan, theme, radius: 4)
                    .widgetAccentable()
            }
            .buttonStyle(.plain)
        }
    }

    /// Large and extra-large, an episode or film: its wide picture on top, the title under it, then the agenda.
    private func coverHero(_ item: WidgetItem, size: CGSize) -> some View {
        let pictureH = (size.height * (family.isPage ? 0.42 : 0.40)).rounded(.down)
        let textH: CGFloat = family.isPage ? 112 : 92
        let rest = size.height - pictureH - textH - 20
        let rows = max(0, Int(((rest - 1 - 10 + 6) / (WidgetMetrics.row + 6)).rounded(.down)))
        return VStack(alignment: .leading, spacing: 10) {
            WidgetLink(link: item.link) {
                CoverArt(item: item, useBackdrop: true, corner: 14, showsTitleWhenMissing: false)
                    .frame(maxWidth: .infinity)
                    .frame(height: pictureH)
            }
            WidgetLink(link: item.link) {
                VStack(alignment: .leading, spacing: 3) {
                    KindHeader(title: "Next up", symbol: "sparkles", trailing: SmallTodayView.label(item, now: moment.date))
                    DisplayText(item.title, size: family.isPage ? 30 : 24, lines: 2, role: .headline)
                    HeroSubtitle(item: item, now: moment.date, size: 12)
                }
                .frame(height: textH, alignment: .topLeading)
            }
            if rows > 0 {
                ThemeRule()
                AgendaList(moment: moment, limit: min(rows, 8), size: 13, spacing: 6)
            }
            Spacer(minLength: 0)
        }
    }
}

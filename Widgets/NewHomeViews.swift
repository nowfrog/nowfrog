import AppIntents
import SwiftUI
import WidgetKit
import NowfrogCore

// Now, Weeks of life, Time today, Coming out (poster) and Frog. The other new kinds are in NewHomeViews2.swift.
// Every colour, font and background comes from the widget's theme (`NewShell`, `NewLook`).

struct NewHomeView: View {
    let kind: NewKind
    let entry: NewEntry
    @Environment(\.shownFamily) private var family

    var body: some View {
        NewShell(theme: entry.theme, hero: kind.hero(entry), date: entry.date, isFullBleed: kind.isFullBleed) {
            if entry.hasData {
                content
            } else if kind.isFullBleed {
                MeasuredPage { _ in NewOpenApp(symbol: Self.symbol(kind)) }
            } else {
                NewOpenApp(symbol: Self.symbol(kind))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case .now: NowView(entry: entry, family: family)
        case .life: LifeWeeksView(entry: entry, family: family)
        case .timeSpent: TimeTodayView(entry: entry, family: family)
        case .poster: ComingOutView(entry: entry, family: family)
        case .frog: FrogView(entry: entry, family: family)
        case .tapCounters: TapCountersView(entry: entry, family: family)
        case .nowPlaying:
            if family == .systemLarge { NowPlayingLargeView(entry: entry) } else { NowPlayingView(entry: entry, family: family) }
        case .ticker: TickerView(entry: entry, family: family)
        case .shelf: ShelfView(entry: entry, family: family)
        case .wheel: WheelView(entry: entry, family: family)
        case .lockLife, .lockTime, .lockEvent: EmptyView()
        }
    }

    static func symbol(_ kind: NewKind) -> String {
        switch kind {
        case .now: return "sun.horizon"
        case .life, .lockLife: return "square.grid.3x3"
        case .timeSpent, .lockTime: return "gauge.with.needle"
        case .poster: return "film.stack"
        case .frog: return "face.smiling"
        case .tapCounters: return "plus.circle"
        case .nowPlaying: return "music.note"
        case .ticker: return "chart.line.uptrend.xyaxis"
        case .shelf: return "books.vertical"
        case .wheel: return "dice"
        case .lockEvent: return "calendar"
        }
    }
}

extension WidgetFamily {
    /// Large and the extra-large page.
    var isBig: Bool { self == .systemLarge || isPage }
}

// MARK: - Shared rows

/// A reminder with its check circle (`CompleteReminderIntent`, the same queue as the Reminders widget).
struct NewCheckRow: View {
    let reminder: WidgetReminder
    let now: Date
    var size: CGFloat = 13
    @Environment(\.newLook) private var look

    var body: some View {
        let overdue = reminder.isOverdue(at: now, calendar: .autoupdatingCurrent)
        HStack(spacing: 8) {
            Button(intent: CompleteReminderIntent(id: reminder.id)) {
                Image(systemName: look.isCyber ? "square" : "circle")
                    .font(.system(size: size + 3, weight: .medium))
                    .foregroundStyle(overdue ? look.warn : look.accent)
                    .newGlow(look.accent, look, radius: 3)
                    .frame(width: size + 9, height: size + 9)
                    .contentShape(.rect)
                    .widgetAccentable()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(reminder.title)")
            WidgetLink(link: reminder.link) {
                HStack(spacing: 4) {
                    Text(reminder.title)
                        .font(look.title(size))
                        .foregroundStyle(look.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    if let due = WidgetText.due(reminder, now: now) {
                        Text(look.headline(due))
                            .font(look.body(size - 2))
                            .foregroundStyle(overdue ? look.warn : look.tag)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
    }
}

/// "10:00 ▍ Lab meeting".
struct NewEventLine: View {
    let event: WidgetEvent
    let now: Date
    var size: CGFloat = 13
    @Environment(\.newLook) private var look

    var body: some View {
        let color = look.hex(event.colorHex) ?? look.accent
        WidgetLink(link: event.link) {
            HStack(spacing: 8) {
                Text(look.headline(WidgetText.eventTime(event, now: now)))
                    .font(look.body(size - 1).monospacedDigit())
                    .foregroundStyle(look.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: size * 3.6, alignment: .leading)
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: size + 3)
                    .widgetAccentable()
                Text(event.title)
                    .font(look.title(size))
                    .foregroundStyle(look.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Now

/// Changes with the time of day (`NowPeriod`, `NowFocus`): morning agenda, next up, tonight's watch, rest.
struct NowView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    private var cal: Calendar { .autoupdatingCurrent }
    private var m: WidgetMoment { entry.moment }
    private var period: NowPeriod { NowPeriod.at(entry.date, calendar: cal) }
    private var watch: WidgetItem? { m.tv.first ?? m.movie }

    private var focus: NowFocus {
        NowFocus.resolve(period, .init(agenda: m.agenda.count + m.dueReminders.count, hasNext: m.next(calendar: cal) != nil,
                                       hasWatch: watch != nil, hasTimeSpent: entry.sidecar.timeSpent != nil))
    }

    private var greeting: (String, String) {
        switch period {
        case .morning: return ("Good morning", "sunrise")
        case .day: return ("Next up", "sun.max")
        case .evening: return ("Tonight", "sunset")
        case .night: return ("Wind down", "moon.stars")
        }
    }

    private var rows: Int {
        switch family {
        case .systemSmall: return 3
        case .systemMedium: return 3
        case .systemLarge: return 8
        default: return 14
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            HStack {
                NewKicker(text: greeting.0, symbol: greeting.1)
                Spacer(minLength: 4)
                Text(entry.date.formatted(.dateTime.weekday(.abbreviated).day()))
                    .font(look.caps(10))
                    .foregroundStyle(look.tertiary)
                    .lineLimit(1)
            }
            switch focus {
            case .agenda: agenda(rows)
            case .nextUp: nextUp
            case .watch: watchBlock
            case .rest: rest
            }
            if family.isBig {
                Spacer(minLength: 0)
                later
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func agenda(_ limit: Int) -> some View {
        let size: CGFloat = family == .systemSmall ? 12 : 13
        let events = Array(m.agenda.prefix(limit))
        let reminders = Array(m.dueReminders.prefix(max(0, limit - events.count)))
        return VStack(alignment: .leading, spacing: family == .systemSmall ? 5 : 6) {
            if family != .systemSmall {
                Text(look.headline(Self.morningLine(events: m.agenda.count, due: m.dueCount)))
                    .font(look.display(family.isBig ? 22 : 17))
                    .foregroundStyle(look.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .newGlow(look.label, look, radius: 6)
            }
            ForEach(events) { NewEventLine(event: $0, now: m.date, size: size) }
            ForEach(reminders) { NewCheckRow(reminder: $0, now: m.date, size: size) }
        }
    }

    static func morningLine(events: Int, due: Int) -> String {
        let e = events == 1 ? "1 event" : "\(events) events"
        let r = due == 1 ? "1 to do" : "\(due) to do"
        if events > 0 && due > 0 { return e + " · " + r }
        return events > 0 ? e : r
    }

    @ViewBuilder private var nextUp: some View {
        switch m.next(calendar: cal) {
        case .event(let e)?:
            WidgetLink(link: e.link) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.isAllDay ? look.headline("All day") : WidgetText.time(e.start))
                        .font(look.number(family == .systemSmall ? 30 : 36))
                        .foregroundStyle(look.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .newGlow(look.accent, look, radius: 8)
                        .widgetAccentable()
                    Text(e.title)
                        .font(look.title(family == .systemSmall ? 14 : 16))
                        .foregroundStyle(look.primary)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                    if !e.isAllDay && e.start > m.date {
                        Text("in \(Text(e.start, style: .relative))")
                            .font(look.body(11))
                            .foregroundStyle(look.secondary)
                            .lineLimit(1)
                    }
                }
            }
        case .reminder(let r)?:
            VStack(alignment: .leading, spacing: 6) {
                Text(r.title)
                    .font(look.heading(family == .systemSmall ? 17 : 20))
                    .foregroundStyle(look.primary)
                    .lineLimit(3)
                    .minimumScaleFactor(0.75)
                NewCheckRow(reminder: r, now: m.date, size: 12)
            }
        case .episode(let i)?:
            itemBlock(i, kicker: i.airs.map { "Out at " + WidgetText.time($0) } ?? "Up next")
        case nil:
            rest
        }
    }

    @ViewBuilder private var watchBlock: some View {
        if let w = watch {
            itemBlock(w, kicker: w.kind == .movie ? "Tonight's film" : (w.airs.map { "At " + WidgetText.time($0) } ?? "Next episode"))
        }
    }

    private func itemBlock(_ item: WidgetItem, kicker: String) -> some View {
        let coverH: CGFloat = family == .systemSmall ? 70 : (family == .systemMedium ? 92 : 150)
        return WidgetLink(link: item.link) {
            HStack(alignment: .top, spacing: 10) {
                if !look.textOnly {
                    NewCover(image: item.image, title: item.title, symbol: NewCover.symbol(item.kind), corner: look.smallCorner,
                             showsTitle: false)
                        .frame(width: (coverH * 2 / 3).rounded(), height: coverH)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(look.headline(kicker))
                        .font(look.caps(10))
                        .foregroundStyle(look.tag)
                        .lineLimit(1)
                    Text(look.headline(item.title))
                        .font(look.heading(family == .systemSmall ? 14 : 19))
                        .foregroundStyle(look.primary)
                        .lineLimit(family == .systemSmall ? 4 : 3)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                    Text(WidgetText.subtitle(item, now: m.date))
                        .font(look.body(11))
                        .foregroundStyle(look.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private var rest: some View {
        let spent = entry.sidecar.timeSpent
        let used = spent?.minutes(at: entry.date, calendar: cal) ?? 0
        let gauge = entry.gauge
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(WidgetDuration.short(used))
                    .font(look.number(family == .systemSmall ? 28 : 34))
                    .foregroundStyle(look.level(gauge.level))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .newGlow(look.level(gauge.level), look, radius: 8)
                    .widgetAccentable()
                Text("today")
                    .font(look.body(11))
                    .foregroundStyle(look.secondary)
            }
            NewBar(value: gauge.fraction, color: look.level(gauge.level), height: 4)
            Text(NowNudge.line(minutes: used, limit: spent?.limitMinutes))
                .font(look.body(family == .systemSmall ? 11 : 12))
                .foregroundStyle(look.secondary)
                .lineLimit(3)
        }
    }

    /// The bigger sizes add what comes later: tonight's watch, or the agenda, or the time spent.
    @ViewBuilder private var later: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(look.hairline).frame(height: 1)
            switch focus {
            case .agenda, .nextUp:
                if let w = watch {
                    NewKicker(text: "Tonight", symbol: "sunset")
                    itemBlock(w, kicker: w.kind == .movie ? "Film pick" : "Next episode")
                } else {
                    rest
                }
            case .watch:
                if m.agendaCount > 0 { agenda(family.isPage ? 8 : 4) } else { rest }
            case .rest:
                if !m.tomorrow.isEmpty {
                    NewKicker(text: "Tomorrow", symbol: "calendar")
                    ForEach(Array(m.tomorrow.prefix(family.isPage ? 8 : 4))) { NewEventLine(event: $0, now: m.date) }
                }
            }
        }
    }
}

// MARK: - Weeks of life

/// The life in weeks: 52 to a row (a year of life), the past filled, this week lit, the rest empty. Small shows this
/// year of life, medium and large the current decade, the extra-large page the whole life.
struct LifeWeeksView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    var body: some View {
        if let life = entry.sidecar.life {
            content(life)
        } else {
            NewEmpty(title: "Weeks of life", symbol: "square.grid.3x3", text: "Add your birthday in Life Clock.")
        }
    }

    private func content(_ life: WidgetLife) -> some View {
        let week = life.weekIndex(at: entry.date)
        let pct = Int((life.fraction(at: entry.date) * 100).rounded(.down))
        let year = week / 52
        let grid: (start: Int, columns: Int, rows: Int) = {
            switch family {
            case .systemSmall: return (year * 52, 13, 4)
            case .systemMedium, .systemLarge: return ((year / 10) * 520, 52, 10)
            default: return (0, 52, max(1, (life.totalWeeks + 51) / 52))
            }
        }()
        return VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            HStack(alignment: .firstTextBaseline) {
                NewKicker(text: "Week \(week.formatted())", symbol: "square.grid.3x3")
                Spacer(minLength: 4)
                Text("\(pct)%")
                    .font(look.number(family == .systemSmall ? 14 : 18))
                    .foregroundStyle(look.accent)
                    .newGlow(look.accent, look, radius: 4)
                    .widgetAccentable()
            }
            WeeksGridView(start: grid.start, columns: grid.columns, rows: grid.rows, current: week, total: life.totalWeeks)
            if family != .systemSmall {
                HStack(spacing: 10) {
                    stat("\((life.totalWeeks - week).formatted())", "weeks left")
                    stat("\(Int((WidgetLife.yearFraction(entry.date, calendar: .autoupdatingCurrent) * 100).rounded(.down)))%",
                         entry.date.formatted(.dateTime.year()))
                    stat("\(year)", "years")
                }
            } else {
                Text("\(year) years · \(week % 52 + 1)/52")
                    .font(look.body(11))
                    .foregroundStyle(look.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(look.number(15)).foregroundStyle(look.primary).lineLimit(1).minimumScaleFactor(0.7)
            Text(look.headline(label)).font(look.caps(9)).foregroundStyle(look.tertiary).lineLimit(1)
        }
    }
}

/// The week cells: past, this week (lit, with a glow), still to come.
struct WeeksGridView: View {
    let start: Int
    let columns: Int
    let rows: Int
    let current: Int
    let total: Int
    @Environment(\.newLook) private var look

    var body: some View {
        let end = min(total, start + columns * rows)
        let gap: CGFloat = columns > 20 ? 1 : 3
        ZStack(alignment: .topLeading) {
            WeekCells(columns: columns, rows: rows, gridStart: start, from: current + 1, to: end, gap: gap)
                .fill(look.track)
            WeekCells(columns: columns, rows: rows, gridStart: start, from: start, to: current, gap: gap)
                .fill(look.secondary)
                .widgetAccentable()
            WeekCells(columns: columns, rows: rows, gridStart: start, from: current, to: current + 1, gap: gap, grow: 1)
                .fill(look.accent)
                .shadow(color: look.fullColor ? look.accent.opacity(0.9) : .clear, radius: 4)
                .widgetAccentable()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Square cells laid out `columns` to a row from week `gridStart`; draws the weeks in `from..<to`.
struct WeekCells: Shape {
    let columns: Int
    let rows: Int
    let gridStart: Int
    let from: Int
    let to: Int
    var gap: CGFloat = 1
    /// Draws the cells bigger by this many points on each side (the lit week).
    var grow: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard columns > 0, rows > 0 else { return p }
        let side = max(1, min((rect.width - gap * CGFloat(columns - 1)) / CGFloat(columns),
                              (rect.height - gap * CGFloat(rows - 1)) / CGFloat(rows)))
        let lo = max(from, gridStart), hi = min(to, gridStart + columns * rows)
        guard lo < hi else { return p }
        let radius = side > 4 ? side * 0.25 : 0
        for i in lo..<hi {
            let k = i - gridStart
            let x = rect.minX + CGFloat(k % columns) * (side + gap)
            let y = rect.minY + CGFloat(k / columns) * (side + gap)
            let cell = CGRect(x: x - grow, y: y - grow, width: side + grow * 2, height: side + grow * 2)
            if radius > 0 {
                p.addRoundedRect(in: cell, cornerSize: CGSize(width: radius, height: radius))
            } else {
                p.addRect(cell)
            }
        }
        return p
    }
}

// MARK: - Time today

/// A fuel gauge of today's time against the daily limit, with the busiest categories.
struct TimeTodayView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    var body: some View {
        if let spent = entry.sidecar.timeSpent {
            content(spent)
        } else {
            NewEmpty(title: "Time today", symbol: "gauge.with.needle", text: "Nothing tracked yet today.")
        }
    }

    private func content(_ spent: WidgetTimeSpent) -> some View {
        let g = entry.gauge
        let sameDay = Calendar.autoupdatingCurrent.isDate(entry.date, inSameDayAs: spent.day)
        let rows = sameDay ? spent.top : []
        return Group {
            switch family {
            case .systemSmall:
                VStack(spacing: 4) {
                    NewKicker(text: "Time today", symbol: "gauge.with.needle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    FuelGauge(gauge: g)
                    readout(g, size: 20)
                }
            case .systemMedium:
                HStack(spacing: 14) {
                    VStack(spacing: 4) {
                        FuelGauge(gauge: g)
                        readout(g, size: 18)
                    }
                    .frame(maxWidth: 150)
                    categories(rows, limit: 3)
                }
            default:
                VStack(alignment: .leading, spacing: 10) {
                    NewKicker(text: "Time today", symbol: "gauge.with.needle")
                    FuelGauge(gauge: g).frame(maxHeight: 150)
                    readout(g, size: 26)
                    categories(rows, limit: 3)
                    Spacer(minLength: 0)
                    Text(NowNudge.line(minutes: g.used, limit: g.hasLimit ? Int(g.limit) : nil))
                        .font(look.body(12))
                        .foregroundStyle(look.secondary)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func readout(_ g: TimeGauge, size: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(WidgetDuration.short(g.used))
                .font(look.number(size))
                .foregroundStyle(look.level(g.level))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .newGlow(look.level(g.level), look, radius: 6)
                .widgetAccentable()
            Text(look.headline(g.hasLimit ? (g.level == .over ? "over \(WidgetDuration.short(g.limit))" : "of \(WidgetDuration.short(g.limit))")
                                          : "no limit set"))
                .font(look.caps(9))
                .foregroundStyle(look.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func categories(_ rows: [WidgetTimeSpent.Row], limit: Int) -> some View {
        let most = max(1, rows.map(\.minutes).max() ?? 1)
        return VStack(alignment: .leading, spacing: 7) {
            if rows.isEmpty {
                Text("Nothing yet today").font(look.body(12)).foregroundStyle(look.secondary)
            }
            ForEach(Array(rows.prefix(limit)), id: \.category) { r in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(r.title).font(look.title(12)).foregroundStyle(look.primary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(WidgetDuration.short(r.minutes)).font(look.body(11).monospacedDigit()).foregroundStyle(look.secondary)
                    }
                    NewBar(value: r.minutes / most, color: look.accent, height: 3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A half-circle dial with a needle: the fuel gauge. The arc is the dial's track, the filled part the time used.
struct FuelGauge: View {
    let gauge: TimeGauge
    @Environment(\.newLook) private var look

    var body: some View {
        let color = look.level(gauge.level)
        ZStack {
            GaugeArc(from: 0, to: 1).stroke(look.track, style: StrokeStyle(lineWidth: 8, lineCap: .round))
            GaugeArc(from: 0, to: gauge.fraction)
                .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .newGlow(color, look, radius: 4)
                .widgetAccentable()
            GaugeTicks().stroke(look.tertiary, lineWidth: 1)
            GaugeNeedle(fraction: gauge.fraction).stroke(look.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            GaugeHub().fill(look.primary)
        }
        .aspectRatio(2, contentMode: .fit)
        .padding(.horizontal, 4)
        .accessibilityLabel("\(WidgetDuration.short(gauge.used)) of \(WidgetDuration.short(gauge.limit))")
    }
}

/// The dial's geometry: the bottom-centre of the rect is the pivot; the arc runs from the left (0) over the top to
/// the right (1).
private enum Dial {
    static func pivot(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.maxY - 4) }
    static func radius(_ rect: CGRect) -> CGFloat { max(1, min(rect.width / 2, rect.height) - 6) }
    static func angle(_ f: Double) -> Angle { .degrees(180 + 180 * min(1, max(0, f))) }
}

struct GaugeArc: Shape {
    let from: Double
    let to: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard to > from else { return p }
        p.addArc(center: Dial.pivot(rect), radius: Dial.radius(rect), startAngle: Dial.angle(from), endAngle: Dial.angle(to),
                 clockwise: false)
        return p
    }
}

struct GaugeTicks: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = Dial.pivot(rect), r = Dial.radius(rect)
        for i in 0...4 {
            let a = Dial.angle(Double(i) / 4).radians
            p.move(to: CGPoint(x: c.x + cos(a) * (r - 12), y: c.y + sin(a) * (r - 12)))
            p.addLine(to: CGPoint(x: c.x + cos(a) * (r - 7), y: c.y + sin(a) * (r - 7)))
        }
        return p
    }
}

struct GaugeNeedle: Shape {
    let fraction: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = Dial.pivot(rect), r = Dial.radius(rect)
        let a = Dial.angle(fraction).radians
        p.move(to: c)
        p.addLine(to: CGPoint(x: c.x + cos(a) * (r - 14), y: c.y + sin(a) * (r - 14)))
        return p
    }
}

struct GaugeHub: Shape {
    func path(in rect: CGRect) -> Path {
        let c = Dial.pivot(rect)
        return Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
    }
}

// MARK: - Coming out (poster)

/// The next episode or film coming out: its picture to the edges, the title and a countdown on top. Without a
/// release, the next episode or tonight's film. Margins are off: the text keeps `widgetInsets` from every edge.
struct ComingOutView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look
    @Environment(\.widgetInsets) private var pad

    private struct Shown {
        let id: String
        let kind: WidgetItem.Kind
        let title: String
        let subtitle: String
        let image: String?
        let backdrop: String?
        let date: Date?
        let hasTime: Bool
        let link: String
        /// The kicker: "In cinemas", "Out today", "Out Jan 9", "New episode" (`WidgetComingOut`).
        let label: String
    }

    private var shown: Shown? {
        // a film now in Italian cinemas first (no countdown: it is out), else the next release as before
        if let p = WidgetComingOut.pick(releases: entry.releases, cinemas: entry.sidecar.cinemas, at: entry.date,
                                        calendar: .autoupdatingCurrent) {
            let r = p.release
            return Shown(id: r.id, kind: r.kind, title: r.title, subtitle: r.subtitle, image: r.image, backdrop: r.backdrop,
                         date: p.inCinemas ? nil : r.date, hasTime: r.hasTime, link: r.link, label: p.label)
        }
        let m = entry.moment
        if let i = m.tv.first ?? m.movie {
            return Shown(id: i.id, kind: i.kind, title: i.title, subtitle: WidgetText.subtitle(i, now: m.date), image: i.image,
                         backdrop: i.backdrop, date: i.airs, hasTime: i.airs != nil, link: i.link,
                         label: WidgetComingOut.momentLabel(i.kind))
        }
        return nil
    }

    var body: some View {
        if let s = shown {
            ZStack(alignment: .bottomLeading) {
                NewBleed(image: family == .systemSmall ? (s.image ?? s.backdrop) : (s.backdrop ?? s.image), title: s.title,
                         symbol: NewCover.symbol(s.kind))
                VStack(alignment: .leading, spacing: 4) {
                    Text(look.kicker(s.label))
                        .font(look.caps(10))
                        .tracking(look.tracking)
                        .foregroundStyle(look.isCyber ? Neon.magenta : look.onPictureSecondary)
                        .lineLimit(1)
                    Text(look.headline(s.title))
                        .font(look.heading(family == .systemSmall ? 18 : (family.isBig ? 32 : 24)))
                        .foregroundStyle(look.onPicture)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .layoutPriority(1)
                        .newGlow(Neon.magenta, look, radius: 8)
                    if !s.subtitle.isEmpty {
                        Text(s.subtitle)
                            .font(look.body(11))
                            .foregroundStyle(look.onPictureSecondary)
                            .lineLimit(1)
                    }
                    countdown(s)
                    if family.isBig {
                        more(s)
                    }
                }
                .padding(pad)
            }
            .environment(\.colorScheme, .dark)
            .widgetURL(URL(string: s.link))
        } else {
            NewEmpty(title: "Coming out", symbol: "film.stack", text: "Nothing coming out soon.")
                .padding(pad)
        }
    }

    @ViewBuilder private func countdown(_ s: Shown) -> some View {
        let cal = Calendar.autoupdatingCurrent
        if let date = s.date {
            if s.hasTime && date > entry.date && date.timeIntervalSince(entry.date) < 86_400 {
                // ticks by itself every second
                Text(timerInterval: entry.date...date, countsDown: true)
                    .font(look.number(family == .systemSmall ? 22 : 28))
                    .foregroundStyle(look.isCyber ? Neon.cyan : look.onPicture)
                    .lineLimit(1)
                    .newGlow(Neon.cyan, look, radius: 6)
            } else {
                let days = cal.dateComponents([.day], from: cal.startOfDay(for: entry.date), to: cal.startOfDay(for: date)).day ?? 0
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(days <= 0 ? look.headline("Out today") : (days == 1 ? look.headline("Tomorrow") : "\(days)"))
                        .font(look.number(days > 1 ? 30 : 20))
                        .foregroundStyle(look.isCyber ? Neon.cyan : look.onPicture)
                    if days > 1 {
                        Text(look.headline("days · " + date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))))
                            .font(look.caps(10))
                            .foregroundStyle(look.onPictureSecondary)
                    }
                }
                .lineLimit(1)
            }
        }
    }

    @ViewBuilder private func more(_ s: Shown) -> some View {
        let rest = Array(entry.releases.filter { $0.id != s.id }.prefix(family.isPage ? 4 : 2))
        if !rest.isEmpty {
            Rectangle().fill(Color.white.opacity(0.25)).frame(height: 1).padding(.vertical, 4)
            ForEach(rest) { r in
                WidgetLink(link: r.link) {
                    HStack {
                        Text(r.title).font(look.title(12)).foregroundStyle(look.onPicture).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(WidgetText.day(r.date, now: entry.date))
                            .font(look.body(11))
                            .foregroundStyle(look.onPictureSecondary)
                    }
                }
            }
        }
    }
}

// MARK: - Frog

/// The pixel frog and its line; the bigger sizes add the day's numbers and the reminders that cheer it up.
struct FrogView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    var body: some View {
        let day = entry.frogDay
        let mood = FrogMoods.mood(day, at: entry.date, calendar: .autoupdatingCurrent)
        let line = FrogMoods.line(mood, day: day)
        Group {
            switch family {
            case .systemSmall:
                // the frog in the middle of the widget, its line under it
                VStack(spacing: 6) {
                    FrogSpriteView(mood: mood)
                        .frame(maxWidth: 92, maxHeight: 92)
                    Text(line)
                        .font(look.title(11))
                        .foregroundStyle(look.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.85)
                }
            case .systemMedium:
                // a square for the frog, centred in the widget's height; the text beside it, centred too
                HStack(spacing: 14) {
                    FrogSpriteView(mood: mood)
                        .frame(width: 104, height: 104)
                    VStack(alignment: .leading, spacing: 6) {
                        NewKicker(text: mood.rawValue, symbol: "face.smiling")
                        Text(line).font(look.title(14)).foregroundStyle(look.primary).lineLimit(3).minimumScaleFactor(0.85)
                        stats(day)
                        if let r = entry.moment.openReminders.first { NewCheckRow(reminder: r, now: entry.moment.date, size: 12) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            default:
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        FrogSpriteView(mood: mood).frame(width: 110, height: 110)
                        VStack(alignment: .leading, spacing: 6) {
                            NewKicker(text: mood.rawValue, symbol: "face.smiling")
                            Text(line).font(look.heading(18)).foregroundStyle(look.primary).lineLimit(4).minimumScaleFactor(0.75)
                            stats(day)
                        }
                    }
                    Rectangle().fill(look.hairline).frame(height: 1)
                    NewKicker(text: "Make the frog happy", symbol: "checklist")
                    ForEach(Array(entry.moment.openReminders.prefix(5))) { NewCheckRow(reminder: $0, now: entry.moment.date) }
                    if entry.moment.openReminders.isEmpty {
                        Text("Nothing left to do. The frog approves.").font(look.body(12)).foregroundStyle(look.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        // small and medium: centred in the widget; large: from the top (its list runs down the page)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: family == .systemLarge || family.isPage ? .topLeading : .center)
    }

    private func stats(_ d: FrogDay) -> some View {
        HStack(spacing: 10) {
            Label("\(d.remindersDone)", systemImage: "checkmark.circle")
            Label(WidgetDuration.short(d.tvMinutes), systemImage: "tv")
            if d.newEpisodes > 0 { Label("\(d.newEpisodes)", systemImage: "sparkles") }
        }
        .font(look.body(11))
        .foregroundStyle(look.secondary)
        .lineLimit(1)
    }
}

/// The frog's pixels as rectangles, one shape per colour (original art, `FrogSprite`).
struct FrogSpriteView: View {
    let mood: FrogMood

    var body: some View {
        let pixels = FrogSprite.pixels(mood)
        ZStack {
            ForEach(Array(pixels.keys).sorted(), id: \.self) { key in
                PixelShape(points: pixels[key] ?? [], grid: FrogSprite.size)
                    .fill(WidgetPalette.hex(FrogSprite.palette[key]) ?? .green)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("A \(mood.rawValue) frog")
    }
}

struct PixelShape: Shape {
    let points: [(x: Int, y: Int)]
    let grid: Int

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let side = min(rect.width, rect.height) / CGFloat(max(1, grid))
        let ox = rect.minX + (rect.width - side * CGFloat(grid)) / 2
        let oy = rect.minY + (rect.height - side * CGFloat(grid)) / 2
        for pt in points {
            // a hair larger than the cell, so neighbours never show a seam
            p.addRect(CGRect(x: ox + CGFloat(pt.x) * side, y: oy + CGFloat(pt.y) * side, width: side + 0.3, height: side + 0.3))
        }
        return p
    }
}

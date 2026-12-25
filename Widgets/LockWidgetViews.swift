import SwiftUI
import WidgetKit
import NowfrogCore

/// Lock Screen: the next event or reminder and the next episode (rectangular), reminders due today (circular),
/// "Next: …" (inline). Rendered monochrome by the system, no pictures, inside the system content margins; each theme
/// brings only its type and its words ("> next: …" in Terminal, the handwriting in Notebook, the pixel font in
/// Pixel), so every one stays legible when tinted.
struct LockWidgetView: View {
    let entry: TodayEntry
    @Environment(\.shownFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryInline: inline
            default: rectangular
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .environment(\.widgetTheme, theme)
    }

    private var moment: WidgetMoment { entry.moment }
    /// Never full colour on the Lock Screen.
    private var theme: WidgetTheme { WidgetTheme(entry.theme, fullColor: false) }

    private func font(_ role: WidgetLockRole) -> Font { theme.style.lockFont(role) }

    /// The sooner of the next event today and the first reminder due (an event tomorrow when nothing is left today).
    private var agendaNext: WidgetMoment.Next? {
        let cal = Calendar.autoupdatingCurrent
        let event = moment.nextEvent
        let reminder = moment.dueReminders.first
        switch (event, reminder) {
        case let (e?, r?):
            let eventToday = cal.isDate(e.start, inSameDayAs: moment.date)
            if !eventToday { return .reminder(r) }
            if r.isOverdue(at: moment.date, calendar: cal) { return .reminder(r) }
            if r.hasTime, let d = r.due, d < e.start { return .reminder(r) }
            return .event(e)
        case let (e?, nil): return .event(e)
        case let (nil, r?): return .reminder(r)
        default: return nil
        }
    }

    /// The next thing's name gets two lines when it needs them: the episode line goes first, then the second line.
    @ViewBuilder private var rectangular: some View {
        let next = agendaNext
        let episode = moment.tv.first
        ViewThatFits(in: .vertical) {
            rectangularBody(next: next, episode: episode, titleLines: 2)
            rectangularBody(next: next, episode: nil, titleLines: 2)
            rectangularBody(next: next, episode: nil, titleLines: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL((next?.link ?? episode?.link).flatMap(URL.init(string:)))
    }

    @ViewBuilder private func rectangularBody(next: WidgetMoment.Next?, episode: WidgetItem?, titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let next {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if theme.traits.symbols { ThemeSymbol(name: Self.symbol(next), size: 13) }
                    Text(theme.isScreen ? theme.prompt(next.title) : theme.titleText(next.title))
                        .lineLimit(titleLines)
                        .minimumScaleFactor(0.85)
                }
                .font(font(.headline))
                .widgetAccentable()
                Text(theme.tagText(detail(next)))
                    .font(font(.caption))
                    .lineLimit(1)
            } else {
                Label(moment.dueCount == 0 ? theme.words.allClear : theme.tagText("\(theme.count(moment.dueCount)) due"),
                      systemImage: "checkmark.circle")
                    .labelStyle(AllClearLabelStyle(showsIcon: theme.traits.symbols && !theme.traits.pixelIcons))
                    .font(font(.headline))
                    .widgetAccentable()
            }
            if let episode {
                HStack(spacing: 4) {
                    if theme.traits.symbols { ThemeSymbol(name: "tv", size: 11) }
                    Text(theme.tagText(episode.title + (episode.airs.map { " · " + WidgetText.time($0) } ?? "")))
                        .lineLimit(1)
                }
                .font(font(.caption))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ n: WidgetMoment.Next) -> String {
        switch n {
        case .event(let e): return WidgetText.eventTime(e, now: moment.date)
        case .reminder(let r):
            var parts: [String] = []
            if r.isOverdue(at: moment.date, calendar: .autoupdatingCurrent) { parts.append("Overdue") }
            if let due = WidgetText.due(r, now: moment.date) { parts.append(due) }
            if moment.dueCount > 1 { parts.append("\(moment.dueCount) due") }
            return parts.joined(separator: " · ")
        case .episode(let i): return WidgetText.subtitle(i, now: moment.date)
        }
    }

    static func symbol(_ n: WidgetMoment.Next) -> String {
        switch n {
        case .event: return "calendar"
        case .reminder: return "checklist"
        case .episode: return "tv"
        }
    }

    /// Reminders due today; the ring is full while none is overdue.
    private var circular: some View {
        let due = moment.dueCount
        return Gauge(value: Double(due - moment.overdueCount), in: 0...Double(max(due, 1))) {
            ThemeSymbol(name: "checklist", size: 10)
        } currentValueLabel: {
            if due == 0 {
                ThemeSymbol(name: "checkmark", size: 16)
            } else {
                Text(theme.count(due)).font(font(.value)).minimumScaleFactor(0.6)
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetAccentable()
        .widgetURL(URL(string: OpenLinkText.section(.reminders)))
        .accessibilityLabel(due == 0 ? "No reminders due" : "\(due) reminders due")
    }

    private var inline: some View {
        let next = moment.next(calendar: .autoupdatingCurrent)
        return Group {
            // inline text takes the system font whatever is asked; only the words change
            if let next {
                Label(theme.isScreen ? theme.prompt("next: " + WidgetText.next(next, now: moment.date))
                                     : "Next: " + WidgetText.next(next, now: moment.date),
                      systemImage: Self.symbol(next))
            } else {
                Label(theme.isScreen ? theme.prompt("nothing due today") : "Nothing due today", systemImage: "checkmark.circle")
            }
        }
        .widgetURL(next.flatMap { URL(string: $0.link) })
    }
}

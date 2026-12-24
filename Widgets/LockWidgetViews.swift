import SwiftUI
import WidgetKit
import NowfrogCore

/// Lock Screen: the next event or reminder and the next episode (rectangular), reminders due today (circular),
/// "Next: …" (inline). Rendered monochrome by the system; no pictures.
struct LockWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryInline: inline
            default: rectangular
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }

    private var moment: WidgetMoment { entry.moment }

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

    @ViewBuilder private var rectangular: some View {
        let next = agendaNext
        let episode = moment.tv.first
        VStack(alignment: .leading, spacing: 1) {
            if let next {
                HStack(spacing: 4) {
                    Image(systemName: Self.symbol(next))
                    Text(next.title).lineLimit(1)
                }
                .font(.headline)
                .widgetAccentable()
                Text(detail(next))
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Label(moment.dueCount == 0 ? "All clear" : "\(moment.dueCount) due", systemImage: "checkmark.circle")
                    .font(.headline)
                    .widgetAccentable()
            }
            if let episode {
                HStack(spacing: 4) {
                    Image(systemName: "tv")
                    Text(episode.title + (episode.airs.map { " · " + WidgetText.time($0) } ?? ""))
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL((next?.link ?? episode?.link).flatMap(URL.init(string:)))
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
            Image(systemName: "checklist")
        } currentValueLabel: {
            if due == 0 {
                Image(systemName: "checkmark")
            } else {
                Text("\(due)").font(.system(size: 20, weight: .bold, design: .rounded))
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
            if let next {
                Label("Next: " + WidgetText.next(next, now: moment.date), systemImage: Self.symbol(next))
            } else {
                Label("Nothing due today", systemImage: "checkmark.circle")
            }
        }
        .widgetURL(next.flatMap { URL(string: $0.link) })
    }
}

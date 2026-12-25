import Foundation

/// One line of the Agenda widget: an event or a reminder with a date, as the app's Calendar shows them together.
public enum WidgetAgendaEntry: Equatable, Sendable, Identifiable {
    case event(WidgetEvent)
    /// `overdue`: past its time (or its day), drawn at the top in the warning colour.
    case reminder(WidgetReminder, overdue: Bool)

    public var id: String {
        switch self {
        case .event(let e): return "e:" + e.id
        case .reminder(let r, _): return "r:" + r.id.uuidString
        }
    }

    public var isReminder: Bool {
        if case .reminder = self { return true }
        return false
    }
}

/// Events and dated reminders in one list, the way the Calendar orders a day.
public enum WidgetAgenda {
    /// Overdue reminders first (oldest first); then the all-day items: all-day events, then reminders with a date but
    /// no time; then everything with a time, in time order (an event before a reminder at the same minute). Reminders
    /// without any date are left out (they are not on a day); completed ones never reach here (`WidgetMoment` drops
    /// them).
    public static func merge(events: [WidgetEvent], reminders: [WidgetReminder], now: Date,
                             calendar: Calendar) -> [WidgetAgendaEntry] {
        struct Keyed {
            let entry: WidgetAgendaEntry
            let group: Int
            let time: Date
            let kind: Int
            let order: Int
        }
        var keyed: [Keyed] = []
        for (i, e) in events.enumerated() {
            keyed.append(Keyed(entry: .event(e), group: e.isAllDay ? 1 : 2, time: e.isAllDay ? .distantPast : e.start,
                               kind: 0, order: i))
        }
        for (i, r) in reminders.enumerated() {
            guard let due = r.due else { continue }
            let overdue = r.isOverdue(at: now, calendar: calendar)
            let group = overdue ? 0 : (r.hasTime ? 2 : 1)
            keyed.append(Keyed(entry: .reminder(r, overdue: overdue), group: group,
                               time: group == 1 ? .distantPast : due, kind: 1, order: i))
        }
        return keyed.sorted { a, b in
            if a.group != b.group { return a.group < b.group }
            if a.time != b.time { return a.time < b.time }
            if a.kind != b.kind { return a.kind < b.kind }
            return a.order < b.order
        }.map(\.entry)
    }
}

public extension WidgetMoment {
    /// Today's events and the reminders due today (overdue at the top).
    var agendaWithReminders: [WidgetAgendaEntry] {
        WidgetAgenda.merge(events: agenda, reminders: dueReminders, now: date, calendar: .autoupdatingCurrent)
    }

    /// Tomorrow's events and the reminders due tomorrow.
    var tomorrowWithReminders: [WidgetAgendaEntry] {
        WidgetAgenda.merge(events: tomorrow, reminders: tomorrowReminders, now: date, calendar: .autoupdatingCurrent)
    }
}

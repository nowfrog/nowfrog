import Foundation

/// What the Life sections put in the global search: reminders, counters, subscriptions and calendar events. Ids are
/// "<section>:<uuid>", the form `SearchRoutes` opens. Subscriptions carry no amounts (Siri and Spotlight see them).
public enum LifeSearch {
    public static func reminders(_ snapshot: RemindersSnapshot) -> [SearchItem] {
        let lists = Dictionary(uniqueKeysWithValues: snapshot.lists.map { ($0.id, $0.name) })
        return snapshot.reminders.map { r in
            let subtitle = [lists[r.listId] ?? "", r.isCompleted ? "Completed" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
            let body = ([r.notes] + r.subtasks.map(\.title)).filter { !$0.isEmpty }.joined(separator: "\n")
            return SearchItem(id: "\(AppSection.reminders.rawValue):\(r.id.uuidString)", section: .reminders, title: r.title,
                              subtitle: subtitle, body: body, date: r.due?.date ?? r.completedAt)
        }
    }

    public static func counters(_ counters: [Counter]) -> [SearchItem] {
        counters.map { c in
            SearchItem(id: "\(AppSection.counters.rawValue):\(c.id.uuidString)", section: .counters, title: c.name,
                       subtitle: c.archived ? "Counter · Archived" : "Counter", date: c.events.last?.at)
        }
    }

    public static func subscriptions(_ subscriptions: [SubscriptionItem]) -> [SearchItem] {
        subscriptions.map { s in
            let subtitle = [s.category, s.cycle.label, s.active ? "" : "Cancelled"].filter { !$0.isEmpty }.joined(separator: " · ")
            return SearchItem(id: "\(AppSection.subscriptions.rawValue):\(s.id.uuidString)", section: .subscriptions, title: s.name,
                              subtitle: subtitle, body: s.notes, date: s.active ? s.nextRenewal : nil)
        }
    }

    public static func events(_ snapshot: CalendarSnapshot) -> [SearchItem] {
        let calendars = Dictionary(uniqueKeysWithValues: snapshot.calendars.map { ($0.id, $0.name) })
        return snapshot.events.map { e in
            let subtitle = [calendars[e.calendarId] ?? "", e.location].filter { !$0.isEmpty }.joined(separator: " · ")
            var date: Date?
            if case .timed(let start, _, _) = e.time { date = start }
            return SearchItem(id: "\(AppSection.calendar.rawValue):\(e.id.uuidString)", section: .calendar, title: e.title,
                              subtitle: subtitle, body: e.notes, date: date)
        }
    }
}

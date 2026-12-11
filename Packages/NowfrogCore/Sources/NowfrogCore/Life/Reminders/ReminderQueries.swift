import Foundation

public enum SmartList: String, CaseIterable, Sendable, Hashable {
    case today, scheduled, all, flagged, completed

    public var title: String {
        switch self {
        case .today: return "Today"
        case .scheduled: return "Scheduled"
        case .all: return "All"
        case .flagged: return "Flagged"
        case .completed: return "Completed"
        }
    }
}

public struct ScheduledDay: Equatable, Sendable {
    public let day: Date
    public let reminders: [Reminder]
}

/// Smart lists, list contents and the notification plan. Pure; sorts are stable.
public enum ReminderQueries {
    /// Stable sort: ties keep the input order.
    static func stable(_ items: [Reminder], by less: (Reminder, Reminder) -> Bool?) -> [Reminder] {
        items.enumerated().sorted { a, b in
            if let r = less(a.element, b.element) { return r }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Due date first, then the order within the list.
    static func byDue(_ a: Reminder, _ b: Reminder) -> Bool? {
        let da = a.due?.date ?? .distantFuture, db = b.due?.date ?? .distantFuture
        if da != db { return da < db }
        if a.order != b.order { return a.order < b.order }
        return nil
    }

    static func byOrder(_ a: Reminder, _ b: Reminder) -> Bool? {
        a.order != b.order ? a.order < b.order : nil
    }

    /// Due today or earlier (overdue), not completed.
    public static func today(_ reminders: [Reminder], now: Date, calendar: Calendar) -> [Reminder] {
        let end = CalendarDays.next(calendar.startOfDay(for: now), calendar)
        return stable(reminders.filter { !$0.isCompleted && ($0.due.map { $0.date < end } ?? false) }, by: byDue)
    }

    /// Not completed and without a date: flagged first, then the most recently created.
    public static func undated(_ reminders: [Reminder]) -> [Reminder] {
        stable(reminders.filter { !$0.isCompleted && $0.due == nil }) { a, b in
            if a.flagged != b.flagged { return a.flagged }
            return a.createdAt != b.createdAt ? a.createdAt > b.createdAt : nil
        }
    }

    public static func scheduled(_ reminders: [Reminder], calendar: Calendar) -> [ScheduledDay] {
        let sorted = stable(reminders.filter { !$0.isCompleted && $0.due != nil }, by: byDue)
        var groups: [ScheduledDay] = []
        for r in sorted {
            let day = calendar.startOfDay(for: r.due!.date)
            if let last = groups.last, last.day == day {
                groups[groups.count - 1] = ScheduledDay(day: day, reminders: last.reminders + [r])
            } else {
                groups.append(ScheduledDay(day: day, reminders: [r]))
            }
        }
        return groups
    }

    public static func flagged(_ reminders: [Reminder]) -> [Reminder] {
        stable(reminders.filter { !$0.isCompleted && $0.flagged }, by: byDue)
    }

    /// Everything still to do.
    public static func all(_ reminders: [Reminder]) -> [Reminder] {
        stable(reminders.filter { !$0.isCompleted }, by: byOrder)
    }

    /// Most recently completed first.
    public static func completed(_ reminders: [Reminder]) -> [Reminder] {
        stable(reminders.filter(\.isCompleted)) { a, b in
            a.completedAt! != b.completedAt! ? a.completedAt! > b.completedAt! : nil
        }
    }

    /// A list's reminders still to do, in the list's order.
    public static func inList(_ listId: UUID, _ reminders: [Reminder]) -> [Reminder] {
        stable(reminders.filter { $0.listId == listId && !$0.isCompleted }, by: byOrder)
    }

    public static func counts(_ reminders: [Reminder], now: Date, calendar: Calendar) -> [SmartList: Int] {
        [
            .today: today(reminders, now: now, calendar: calendar).count,
            .scheduled: reminders.filter { !$0.isCompleted && $0.due != nil }.count,
            .all: reminders.filter { !$0.isCompleted }.count,
            .flagged: reminders.filter { !$0.isCompleted && $0.flagged }.count,
            .completed: reminders.filter(\.isCompleted).count,
        ]
    }

    public static func isOverdue(_ r: Reminder, now: Date, calendar: Calendar) -> Bool {
        guard !r.isCompleted, let due = r.due else { return false }
        return due.hasTime ? due.date < now : calendar.startOfDay(for: due.date) < calendar.startOfDay(for: now)
    }

    /// The next `limit` reminders with a time, soonest first, as local notifications.
    public static func notificationPlan(_ reminders: [Reminder], lists: [ReminderList], now: Date,
                                        limit: Int = 60) -> [ScheduledNotification] {
        guard limit > 0 else { return [] }
        let names = Dictionary(lists.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let upcoming = reminders.filter { r in
            guard !r.isCompleted, let due = r.due, due.hasTime else { return false }
            return due.date > now
        }
        return stable(upcoming) { a, b in a.due!.date != b.due!.date ? a.due!.date < b.due!.date : nil }
            .prefix(limit)
            .map { r in
                let notes = r.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                return ScheduledNotification(id: "reminder.\(r.id.uuidString)", at: r.due!.date, title: r.title,
                                             body: notes.isEmpty ? (names[r.listId] ?? "Reminder") : notes)
            }
    }
}

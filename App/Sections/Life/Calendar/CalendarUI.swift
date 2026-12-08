import SwiftUI
import NowfrogCore

/// What the calendar screens can ask the root view to do.
struct CalendarActions {
    var open: @MainActor (EventOccurrence) -> Void
    var openReminder: @MainActor (Reminder) -> Void
    var toggleReminder: @MainActor (Reminder) -> Void
    /// A new event starting at the date (all-day when the flag is set).
    var newEvent: @MainActor (Date, Bool) -> Void
    var openDay: @MainActor (Date) -> Void
    var color: @MainActor (CalendarEntry) -> Color
}

enum CalendarMode: String, CaseIterable, Identifiable {
    case month, week, day, list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .month: return "Month"
        case .week: return "Week"
        case .day: return "Day"
        case .list: return "List"
        }
    }
}

/// "‹ December 2026 ›"
struct PeriodHeader: View {
    let title: String
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack {
            Button(action: onPrevious) {
                Image(systemName: "chevron.left").font(.headline).frame(width: 36, height: 32)
            }
            .accessibilityLabel("Previous")
            Spacer()
            Text(title).font(.headline)
            Spacer()
            Button(action: onNext) {
                Image(systemName: "chevron.right").font(.headline).frame(width: 36, height: 32)
            }
            .accessibilityLabel("Next")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// Swipe left / right to go to the next / previous period.
struct PeriodSwipe: ViewModifier {
    let onPrevious: () -> Void
    let onNext: () -> Void

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 30).onEnded { value in
                let w = value.translation.width, h = value.translation.height
                guard abs(w) > 60, abs(w) > abs(h) * 1.5 else { return }
                if w < 0 { onNext() } else { onPrevious() }
            }
        )
    }
}

/// The round checkbox of a reminder shown in the calendar.
struct ReminderCheckbox: View {
    let reminder: Reminder
    let color: Color
    var size: Font = .title3
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: reminder.isCompleted ? "checkmark.circle.fill" : "circle")
                .font(size)
                .foregroundStyle(reminder.isCompleted ? color : Color.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(reminder.isCompleted ? "Mark as not done" : "Mark as done")
    }
}

/// A row of the agenda, of the month's day list and of search: an event or a reminder.
struct CalendarEntryRow: View {
    @Environment(AppEnvironment.self) private var env
    let entry: CalendarEntry
    /// The day the row is listed under (times of events running over several days show "…").
    let day: Date
    let actions: CalendarActions

    var body: some View {
        let color = actions.color(entry)
        switch entry {
        case .event(let o):
            Button {
                actions.open(o)
            } label: {
                HStack(spacing: 12) {
                    timeColumn(o)
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(o.event.title).foregroundStyle(.primary)
                        if !o.event.location.isEmpty {
                            Text(o.event.location)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if o.isRecurring || o.event.seriesId != nil {
                        Image(systemName: "repeat").font(.caption).foregroundStyle(.secondary)
                    }
                    if !o.event.alerts.isEmpty {
                        Image(systemName: "bell.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .reminder(let r):
            HStack(spacing: 12) {
                ReminderCheckbox(reminder: r, color: color) { actions.toggleReminder(r) }
                    .frame(width: 52, alignment: .trailing)
                Button {
                    actions.openReminder(r)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title)
                            .strikethrough(r.isCompleted)
                            .foregroundStyle(r.isCompleted ? Color.secondary : Color.primary)
                        Text(reminderSubtitle(r))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func timeColumn(_ o: EventOccurrence) -> some View {
        let cal = env.calendar.calendar
        let key = EventDay(day, in: cal)
        return VStack(alignment: .trailing, spacing: 2) {
            if o.isAllDay {
                Text("all-day").font(.caption)
            } else {
                Text(o.firstDay == key ? o.start.formatted(date: .omitted, time: .shortened) : "…")
                    .font(.caption.monospacedDigit())
                Text(o.lastDay == key ? o.end.formatted(date: .omitted, time: .shortened) : "…")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, alignment: .trailing)
    }

    private func reminderSubtitle(_ r: Reminder) -> String {
        var parts = ["Reminder"]
        if let list = env.reminders.list(r.listId) { parts.append(list.name) }
        if let due = r.due, due.hasTime { parts.append(due.date.formatted(date: .omitted, time: .shortened)) }
        return parts.joined(separator: " · ")
    }
}

/// Labels for alerts, repeats and dates shown by the calendar screens.
enum CalendarText {
    static let timedAlerts = [0, 5, 10, 15, 30, 60, 120, 1440, 2880, 10080]
    /// Minutes before midnight of the first day: 09:00 that day, the day before, two days before, a week before.
    static let allDayAlerts = [-540, 900, 2340, 9540]

    static func alert(_ minutes: Int, allDay: Bool) -> String {
        if allDay {
            let m = -minutes
            let dayOffset = Int((Double(m) / 1440).rounded(.down))
            let minuteOfDay = m - dayOffset * 1440
            let time = String(format: "%02d:%02d", minuteOfDay / 60, minuteOfDay % 60)
            switch dayOffset {
            case 0: return "On day of event (\(time))"
            case -1: return "1 day before (\(time))"
            case -7: return "1 week before (\(time))"
            case let d where d < 0: return "\(-d) days before (\(time))"
            default: return "\(dayOffset) days after (\(time))"
            }
        }
        if minutes == 0 { return "At time of event" }
        let before = minutes > 0
        let m = abs(minutes)
        let amount: String
        if m % 10080 == 0 {
            amount = plural(m / 10080, "week")
        } else if m % 1440 == 0 {
            amount = plural(m / 1440, "day")
        } else if m % 60 == 0 {
            amount = plural(m / 60, "hour")
        } else {
            amount = plural(m, "minute")
        }
        return amount + (before ? " before" : " after")
    }

    static func plural(_ n: Int, _ unit: String) -> String {
        "\(n) \(unit)\(n == 1 ? "" : "s")"
    }

    static func repeatText(_ r: EventRecurrence, calendar: Calendar) -> String {
        let n = max(r.interval, 1)
        var text: String
        switch r.unit {
        case .day: text = n == 1 ? "Every day" : "Every \(n) days"
        case .week:
            text = n == 1 ? "Every week" : "Every \(n) weeks"
            if !r.weekdays.isEmpty {
                let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
                let names = order.filter { r.weekdays.contains($0) }.map { calendar.shortWeekdaySymbols[$0 - 1] }
                text += " on " + names.joined(separator: ", ")
            }
        case .month: text = n == 1 ? "Every month" : "Every \(n) months"
        case .year: text = n == 1 ? "Every year" : "Every \(n) years"
        }
        if let until = r.until {
            text += ", until " + until.start(in: calendar).formatted(date: .abbreviated, time: .omitted)
        }
        if let count = r.count {
            text += ", " + plural(count, "time")
        }
        return text
    }

    /// "Today · Tuesday 8 December"
    static func dayTitle(_ day: Date, calendar: Calendar) -> String {
        let text = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        if calendar.isDateInToday(day) { return "Today · " + text }
        if calendar.isDateInTomorrow(day) { return "Tomorrow · " + text }
        if calendar.isDateInYesterday(day) { return "Yesterday · " + text }
        if calendar.component(.year, from: day) != calendar.component(.year, from: Date()) {
            return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        }
        return text
    }

    /// The date and time lines of an occurrence, as in Apple Calendar's details.
    static func when(_ o: EventOccurrence, calendar: Calendar) -> String {
        if o.isAllDay {
            let first = o.firstDay.start(in: calendar)
            if o.firstDay == o.lastDay { return first.formatted(date: .complete, time: .omitted) + "\nAll day" }
            let last = o.lastDay.start(in: calendar)
            return "From " + first.formatted(date: .abbreviated, time: .omitted) + "\nto " + last.formatted(date: .abbreviated, time: .omitted)
        }
        if o.firstDay == o.lastDay {
            return o.start.formatted(date: .complete, time: .omitted) + "\nfrom "
                + o.start.formatted(date: .omitted, time: .shortened) + " to " + o.end.formatted(date: .omitted, time: .shortened)
        }
        return "From " + o.start.formatted(date: .abbreviated, time: .shortened) + "\nto " + o.end.formatted(date: .abbreviated, time: .shortened)
    }
}

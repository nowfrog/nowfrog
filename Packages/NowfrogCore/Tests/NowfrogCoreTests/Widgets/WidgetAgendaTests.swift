import Foundation
import Testing
@testable import NowfrogCore

/// The Agenda widget lists dated reminders with the events, as the app's Calendar does.
@Suite struct WidgetAgendaTests {
    let rome = calendar("Europe/Rome")

    private func event(_ id: String, _ h: Int, allDay: Bool = false) -> WidgetEvent {
        let start = allDay ? at(2026, 12, 8, 0, 0, rome) : at(2026, 12, 8, h, 0, rome)
        return WidgetEvent(id: id, title: id, start: start, end: start.addingTimeInterval(allDay ? 86_400 : 3600),
                           isAllDay: allDay, colorHex: nil, link: "nowfrog://open/calendar")
    }

    private func reminder(_ title: String, due: Date?, hasTime: Bool) -> WidgetReminder {
        WidgetReminder(id: UUID(), title: title, due: due, hasTime: hasTime, flagged: false, link: "nowfrog://open/reminders")
    }

    private func titles(_ entries: [WidgetAgendaEntry]) -> [String] {
        entries.map {
            switch $0 {
            case .event(let e): return e.title
            case .reminder(let r, let overdue): return (overdue ? "!" : "") + r.title
            }
        }
    }

    @Test func remindersGoAtTheirTimeAndOverdueOnesOnTop() {
        let now = at(2026, 12, 8, 9, 30, rome)
        let events = [event("Lab", 10), event("Holiday", 0, allDay: true), event("Call", 15)]
        let reminders = [
            reminder("Pay rent", due: at(2026, 12, 8, 15, 0, rome), hasTime: true),
            reminder("Buy bread", due: at(2026, 12, 8, 0, 0, rome), hasTime: false),
            reminder("Old bill", due: at(2026, 12, 6, 0, 0, rome), hasTime: false),
            reminder("Missed call", due: at(2026, 12, 8, 8, 0, rome), hasTime: true),
            reminder("Someday", due: nil, hasTime: false),
        ]
        let merged = WidgetAgenda.merge(events: events, reminders: reminders, now: now, calendar: rome)
        // overdue first (oldest first), all-day items (events first), then by time (an event before a reminder at
        // the same minute); undated reminders are not on a day
        #expect(titles(merged) == ["!Old bill", "!Missed call", "Holiday", "Buy bread", "Lab", "Call", "Pay rent"])
        #expect(merged.filter(\.isReminder).count == 4)
    }

    @Test func completedRemindersStayOffAndTomorrowGetsItsOwn() {
        let now = at(2026, 12, 8, 9, 0, rome)
        let done = reminder("Done already", due: at(2026, 12, 8, 11, 0, rome), hasTime: true)
        let open = reminder("Call the bank", due: at(2026, 12, 8, 12, 0, rome), hasTime: true)
        let tomorrow = reminder("Dentist form", due: at(2026, 12, 9, 0, 0, rome), hasTime: false)
        var s = WidgetSnapshot.empty(now)
        s.reminders = [done, open, tomorrow]
        s.events = [event("Lab", 10)]
        let m = WidgetMoment(s, at: now, calendar: rome, completed: [done.id])
        #expect(titles(m.agendaWithReminders) == ["Lab", "Call the bank"])
        #expect(titles(m.tomorrowWithReminders) == ["Dentist form"])
        #expect(m.tomorrowReminders.map(\.title) == ["Dentist form"])
        // a section switched off takes its reminders with it
        let hidden = m.showing(WidgetSections(reminders: false))
        #expect(titles(hidden.agendaWithReminders) == ["Lab"])
        #expect(hidden.tomorrowWithReminders.isEmpty)
    }
}

import Foundation
import Testing
@testable import NowfrogCore

/// What a row says for an event's time (`WidgetText.eventTime` in the widgets): anything not today names its day.
@Suite struct WidgetEventWhenTests {
    let rome = calendar("Europe/Rome")
    /// Tuesday 8 December 2026, 9:30.
    var now: Date { at(2026, 12, 8, 9, 30, rome) }

    private func when(_ start: Date, hours: Double = 1, allDay: Bool = false) -> String {
        let end = start.addingTimeInterval(allDay ? 86_400 : hours * 3600)
        return WidgetWording.eventWhen(start: start, end: end, isAllDay: allDay, now: now, calendar: rome,
                                       time: { d in
                                           let c = rome.dateComponents([.hour, .minute], from: d)
                                           return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
                                       },
                                       weekday: { d in ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][rome.component(.weekday, from: d) - 1] },
                                       date: { d in "\(rome.component(.day, from: d)) Dec" })
    }

    @Test func todayTimedShowsTheTimeOrNow() {
        #expect(when(at(2026, 12, 8, 15, 0, rome)) == "15:00")
        #expect(when(at(2026, 12, 8, 9, 0, rome)) == "Now")
    }

    @Test func todayAllDayIsAllDay() {
        #expect(when(at(2026, 12, 8, 0, 0, rome), allDay: true) == "All day")
        // a holiday that started yesterday and runs through today
        #expect(WidgetWording.eventWhen(start: at(2026, 12, 7, 0, 0, rome), end: at(2026, 12, 9, 0, 0, rome), isAllDay: true,
                                        now: now, calendar: rome, time: { _ in "t" }, weekday: { _ in "w" },
                                        date: { _ in "d" }) == "All day")
    }

    @Test func tomorrowSaysTomorrow() {
        #expect(when(at(2026, 12, 9, 9, 0, rome)) == "Tomorrow 9:00")
        #expect(when(at(2026, 12, 9, 0, 0, rome), allDay: true) == "Tomorrow")
    }

    @Test func withinTheWeekSaysTheWeekday() {
        #expect(when(at(2026, 12, 10, 18, 30, rome)) == "Thu 18:30")
        #expect(when(at(2026, 12, 14, 8, 0, rome)) == "Mon 8:00")
    }

    @Test func beyondTheWeekSaysTheDate() {
        #expect(when(at(2026, 12, 15, 10, 0, rome)) == "15 Dec 10:00")
        #expect(when(at(2026, 12, 30, 10, 0, rome)) == "30 Dec 10:00")
    }

    @Test func allDayInTheFutureSaysOnlyTheDay() {
        // "Scadenza ElevenLabs", Wednesday 30 December, all day: never without its day
        #expect(when(at(2026, 12, 30, 0, 0, rome), allDay: true) == "30 Dec")
        #expect(when(at(2026, 12, 11, 0, 0, rome), allDay: true) == "Fri")
    }
}

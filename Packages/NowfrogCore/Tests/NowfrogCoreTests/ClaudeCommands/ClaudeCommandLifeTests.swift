import Foundation
import XCTest
@testable import NowfrogCore

/// Reminders, Calendar, Counters and Subscriptions commands. "Today" is 2026-12-10 10:00 in Rome.
final class ClaudeCommandLifeTests: XCTestCase {
    // MARK: Reminders

    func testReminderListsAreCreatedWithTheirIdUpdatedAndDeleted() async throws {
        let env = try makeCommandEnv(self)
        let listId = UUID()
        await env.applied(command("reminders.list_create", ##"{"listId":"\##(listId)","name":" Errands ","colorHex":"#112233"}"##))
        var lists = await env.reminders.snapshot().lists
        XCTAssertEqual(lists.map(\.id), [listId])
        XCTAssertEqual(lists.first?.name, "Errands")
        XCTAssertEqual(lists.first?.colorHex, "#112233")

        let dup = await env.apply(command("reminders.list_create", #"{"listId":"\#(listId)","name":"Again"}"#))
        XCTAssertEqual(dup.status, .failed)

        await env.applied(command("reminders.list_update", #"{"listId":"\#(listId)","name":"Shopping"}"#))
        lists = await env.reminders.snapshot().lists
        XCTAssertEqual(lists.first?.name, "Shopping")
        XCTAssertEqual(lists.first?.colorHex, "#112233", "absent fields stay")

        await env.applied(command("reminders.list_delete", #"{"listId":"\#(listId)"}"#))
        lists = await env.reminders.snapshot().lists
        XCTAssertTrue(lists.isEmpty)
        let gone = await env.apply(command("reminders.list_delete", #"{"listId":"\#(listId)"}"#))
        XCTAssertEqual(gone.status, .failed)
        XCTAssertTrue(gone.message?.contains("not found") ?? false, gone.message ?? "")
    }

    func testReminderCreateKeepsTheIdAndEveryField() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("reminders.create", """
            {"reminderId":"\(id)","title":"Call mum","notes":"about Sunday","due":{"day":"2026-12-11","time":"09:30"},
             "repeat":{"frequency":"weekly","weekdays":[2,4],"end":"2027-03-01"},"priority":"high","flagged":true,
             "subtasks":["number","gift"],"link":"nowfrog://reminders"}
            """))
        let r = try unwrapped(await env.reminders.reminder(id))
        XCTAssertEqual(r.title, "Call mum")
        XCTAssertEqual(r.notes, "about Sunday")
        XCTAssertEqual(wall(r.due?.date), "2026-12-11 09:30")
        XCTAssertEqual(r.due?.hasTime, true)
        XCTAssertEqual(r.recurrence?.frequency, .weekly(weekdays: [2, 4]))
        XCTAssertEqual(wall(r.recurrence?.end), "2027-03-01 00:00")
        XCTAssertEqual(r.recurrence?.anchor, r.due?.date)
        XCTAssertEqual(r.priority, .high)
        XCTAssertTrue(r.flagged)
        XCTAssertEqual(r.subtasks.map(\.title), ["number", "gift"])
        XCTAssertEqual(r.link, "nowfrog://reminders")
        XCTAssertEqual(r.createdAt, env.clock.now)
        let lists = await env.reminders.snapshot().lists
        XCTAssertEqual(lists.map(\.name), ["Reminders"], "no list given: the default list (created when missing)")
        XCTAssertEqual(r.listId, lists.first?.id)

        // A day without a time is the start of that day.
        let allDay = UUID()
        await env.applied(command("reminders.create", #"{"reminderId":"\#(allDay)","title":"Bins","due":{"day":"2026-12-12"},"repeat":{"frequency":"every","unit":"week","n":2}}"#))
        let b = try unwrapped(await env.reminders.reminder(allDay))
        XCTAssertEqual(wall(b.due?.date), "2026-12-12 00:00")
        XCTAssertEqual(b.due?.hasTime, false)
        XCTAssertEqual(b.recurrence?.frequency, .everyN(unit: .week, n: 2))

        let monthly = UUID()
        await env.applied(command("reminders.create", #"{"reminderId":"\#(monthly)","title":"Rent","due":{"day":"2026-12-31"},"repeat":{"frequency":"monthly"}}"#))
        let m = await env.reminders.reminder(monthly)
        XCTAssertEqual(m?.recurrence?.frequency, .monthly(day: 31), "monthDay defaults to the due day")

        let missingList = await env.apply(command("reminders.create", #"{"reminderId":"\#(UUID())","listId":"\#(UUID())","title":"x"}"#))
        XCTAssertEqual(missingList.status, .failed)
        let same = await env.apply(command("reminders.create", #"{"reminderId":"\#(id)","title":"twice"}"#))
        XCTAssertEqual(same.status, .failed, "an id already in use is not taken over")
        let still = await env.reminders.reminder(id)?.title
        XCTAssertEqual(still, "Call mum")
    }

    func testReminderUpdateOverlaysAndClears() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID(), other = UUID()
        await env.applied(command("reminders.list_create", #"{"listId":"\#(other)","name":"Work"}"#))
        await env.applied(command("reminders.create", """
            {"reminderId":"\(id)","title":"Report","due":{"day":"2026-12-11","time":"09:30"},"repeat":{"frequency":"daily"},
             "subtasks":["draft","send"],"link":"nowfrog://x","priority":"low"}
            """))
        await env.applied(command("reminders.update", #"{"reminderId":"\#(id)","title":"Final report","notes":"n"}"#))
        var r = try unwrapped(await env.reminders.reminder(id))
        XCTAssertEqual(r.title, "Final report")
        XCTAssertEqual(r.notes, "n")
        XCTAssertEqual(r.priority, .low, "absent fields stay")
        XCTAssertEqual(r.recurrence?.frequency, .daily)

        await env.applied(command("reminders.update", """
            {"reminderId":"\(id)","listId":"\(other)","due":{"day":"2026-12-14","time":"08:00"},"repeat":{"frequency":"yearly"},
             "subtasks":["send","print"],"clearLink":true,"flagged":true,"priority":"medium"}
            """))
        r = try unwrapped(await env.reminders.reminder(id))
        XCTAssertEqual(r.listId, other)
        XCTAssertEqual(wall(r.due?.date), "2026-12-14 08:00")
        XCTAssertEqual(r.recurrence?.frequency, .yearly)
        XCTAssertEqual(r.recurrence?.anchor, r.due?.date)
        XCTAssertEqual(r.subtasks.map(\.title), ["send", "print"])
        XCTAssertNil(r.link)
        XCTAssertTrue(r.flagged)
        XCTAssertEqual(r.priority, .medium)

        await env.applied(command("reminders.update", #"{"reminderId":"\#(id)","clearRepeat":true}"#))
        r = try unwrapped(await env.reminders.reminder(id))
        XCTAssertNil(r.recurrence)
        XCTAssertNotNil(r.due)
        await env.applied(command("reminders.update", #"{"reminderId":"\#(id)","clearDue":true}"#))
        r = try unwrapped(await env.reminders.reminder(id))
        XCTAssertNil(r.due)

        let missing = await env.apply(command("reminders.update", #"{"reminderId":"\#(UUID())","title":"x"}"#))
        XCTAssertEqual(missing.status, .failed)
        XCTAssertTrue(missing.message?.contains("not found") ?? false)
    }

    func testCompletingARepeatingReminderMovesToTheNextOccurrenceLikeTheApp() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("reminders.create", #"{"reminderId":"\#(id)","title":"Pills","due":{"day":"2026-12-10","time":"08:00"},"repeat":{"frequency":"daily"},"subtasks":["a"]}"#))
        let r = await env.applied(command("reminders.complete", #"{"reminderId":"\#(id)","done":true}"#))
        XCTAssertTrue(r.message?.contains("2026-12-11") ?? false, r.message ?? "")
        let all = await env.reminders.snapshot().reminders
        XCTAssertEqual(all.count, 2)
        let done = try XCTUnwrap(all.first { $0.id == id })
        XCTAssertEqual(done.completedAt, env.clock.now)
        XCTAssertNil(done.recurrence)
        let next = try XCTUnwrap(all.first { $0.id != id })
        XCTAssertEqual(wall(next.due?.date), "2026-12-11 08:00")
        XCTAssertNil(next.completedAt)
        XCTAssertEqual(next.recurrence?.frequency, .daily)
        let log = try await env.reminders.activity.read().events
        XCTAssertEqual(log.map(\.kind), [.completed])

        await env.applied(command("reminders.complete", #"{"reminderId":"\#(id)","done":false}"#))
        let undone = await env.reminders.reminder(id)
        XCTAssertNil(undone?.completedAt)
    }

    func testReminderDelete() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("reminders.create", #"{"reminderId":"\#(id)","title":"x"}"#))
        await env.applied(command("reminders.delete", #"{"reminderId":"\#(id)"}"#))
        let r = await env.reminders.reminder(id)
        XCTAssertNil(r)
        let again = await env.apply(command("reminders.delete", #"{"reminderId":"\#(id)"}"#))
        XCTAssertEqual(again.status, .failed)
    }

    // MARK: Calendar

    func testCalendarsAreCreatedWithTheirIdUpdatedAndDeleted() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("calendar.calendar_create", ##"{"calendarId":"\##(id)","name":"Work","colorHex":"#00ff00"}"##))
        var cals = await env.calendar.snapshot().calendars
        XCTAssertEqual(cals.map(\.id), [id])
        XCTAssertEqual(cals.first?.colorHex, "#00FF00")
        await env.applied(command("calendar.calendar_update", #"{"calendarId":"\#(id)","hidden":true,"name":"Office"}"#))
        cals = await env.calendar.snapshot().calendars
        XCTAssertEqual(cals.first?.name, "Office")
        XCTAssertEqual(cals.first?.isHidden, true)
        XCTAssertEqual(cals.first?.colorHex, "#00FF00")
        await env.applied(command("calendar.calendar_delete", #"{"calendarId":"\#(id)"}"#))
        cals = await env.calendar.snapshot().calendars
        XCTAssertTrue(cals.isEmpty)
    }

    func testCalendarEventCreateTimedAndAllDay() async throws {
        let env = try makeCommandEnv(self)
        let timed = UUID(), allDay = UUID()
        await env.applied(command("calendar.create", """
            {"eventId":"\(timed)","title":"Dinner","allDay":false,"startDay":"2026-12-12","startTime":"19:30","location":"Trattoria",
             "notes":"book","alerts":[30,10],"repeat":{"unit":"week","interval":2,"weekdays":[7],"count":4}}
            """))
        let e = try unwrapped(await env.calendar.event(timed))
        guard case .timed(let start, let end, let zone) = e.time else { return XCTFail("not timed") }
        XCTAssertEqual(wall(start), "2026-12-12 19:30")
        XCTAssertEqual(wall(end), "2026-12-12 20:30", "timed default: one hour")
        XCTAssertEqual(zone, "Europe/Rome")
        XCTAssertEqual(e.location, "Trattoria")
        XCTAssertEqual(e.alerts.map(\.minutesBefore), [30, 10])
        XCTAssertEqual(e.recurrence, EventRecurrence(unit: .week, interval: 2, weekdays: [7], count: 4))
        let cals = await env.calendar.snapshot().calendars
        XCTAssertEqual(e.calendarId, cals.first?.id, "no calendar given: the default one")

        await env.applied(command("calendar.create", #"{"eventId":"\#(allDay)","title":"Trip","allDay":true,"startDay":"2026-12-20","endDay":"2026-12-22"}"#))
        let t = try unwrapped(await env.calendar.event(allDay))
        XCTAssertEqual(t.time, .allDay(first: EventDay(2026, 12, 20), last: EventDay(2026, 12, 22)))

        let ends = UUID()
        await env.applied(command("calendar.create", #"{"eventId":"\#(ends)","title":"Call","allDay":false,"startDay":"2026-12-12","startTime":"09:00","endTime":"09:15"}"#))
        let c = try unwrapped(await env.calendar.event(ends))
        guard case .timed(_, let cEnd, _) = c.time else { return XCTFail("not timed") }
        XCTAssertEqual(wall(cEnd), "2026-12-12 09:15")

        let noTime = await env.apply(command("calendar.create", #"{"eventId":"\#(UUID())","title":"x","allDay":false,"startDay":"2026-12-12"}"#))
        XCTAssertEqual(noTime.status, .failed)
        let backwards = await env.apply(command("calendar.create", #"{"eventId":"\#(UUID())","title":"x","allDay":true,"startDay":"2026-12-12","endDay":"2026-12-11"}"#))
        XCTAssertEqual(backwards.status, .failed)
        let dup = await env.apply(command("calendar.create", #"{"eventId":"\#(timed)","title":"x","allDay":true,"startDay":"2026-12-12"}"#))
        XCTAssertEqual(dup.status, .failed)
    }

    func testCalendarUpdateOverlaysTimesOnTheCurrentEvent() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID(), work = UUID()
        await env.applied(command("calendar.calendar_create", #"{"calendarId":"\#(work)","name":"Work"}"#))
        await env.applied(command("calendar.create", #"{"eventId":"\#(id)","title":"Meeting","allDay":false,"startDay":"2026-12-12","startTime":"10:00","endTime":"11:30","repeat":{"unit":"day"}}"#))

        // Moving the start keeps the length.
        await env.applied(command("calendar.update", #"{"eventId":"\#(id)","startTime":"14:00","title":"Review","calendarId":"\#(work)"}"#))
        var e = try unwrapped(await env.calendar.event(id))
        guard case .timed(let s1, let e1, _) = e.time else { return XCTFail("not timed") }
        XCTAssertEqual(wall(s1), "2026-12-12 14:00")
        XCTAssertEqual(wall(e1), "2026-12-12 15:30")
        XCTAssertEqual(e.title, "Review")
        XCTAssertEqual(e.calendarId, work)
        XCTAssertEqual(e.recurrence?.unit, .day)

        await env.applied(command("calendar.update", #"{"eventId":"\#(id)","endTime":"18:00","clearRepeat":true,"alerts":[5]}"#))
        e = try unwrapped(await env.calendar.event(id))
        guard case .timed(let s2, let e2, _) = e.time else { return XCTFail("not timed") }
        XCTAssertEqual(wall(s2), "2026-12-12 14:00")
        XCTAssertEqual(wall(e2), "2026-12-12 18:00")
        XCTAssertNil(e.recurrence)
        XCTAssertEqual(e.alerts.map(\.minutesBefore), [5])

        await env.applied(command("calendar.update", #"{"eventId":"\#(id)","allDay":true,"startDay":"2026-12-13"}"#))
        e = try unwrapped(await env.calendar.event(id))
        XCTAssertEqual(e.time, .allDay(first: EventDay(2026, 12, 13), last: EventDay(2026, 12, 13)))

        await env.applied(command("calendar.update", #"{"eventId":"\#(id)","allDay":false,"startTime":"08:00"}"#))
        e = try unwrapped(await env.calendar.event(id))
        guard case .timed(let s3, let e3, _) = e.time else { return XCTFail("not timed") }
        XCTAssertEqual(wall(s3), "2026-12-13 08:00")
        XCTAssertEqual(wall(e3), "2026-12-13 09:00")

        let missing = await env.apply(command("calendar.update", #"{"eventId":"\#(UUID())","title":"x"}"#))
        XCTAssertEqual(missing.status, .failed)
    }

    func testCalendarDelete() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("calendar.create", #"{"eventId":"\#(id)","title":"x","allDay":true,"startDay":"2026-12-12"}"#))
        await env.applied(command("calendar.delete", #"{"eventId":"\#(id)"}"#))
        let e = await env.calendar.event(id)
        XCTAssertNil(e)
    }

    // MARK: Counters

    func testCounterCommands() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("counters.create", ##"{"counterId":"\##(id)","name":"Water","symbol":"drop.fill","colorHex":"#0000FF","dailyGoal":8}"##))
        var c = try unwrapped(await env.counters.counter(id))
        XCTAssertEqual(c.name, "Water")
        XCTAssertEqual(c.symbol, "drop.fill")
        XCTAssertEqual(c.dailyGoal, 8)
        XCTAssertEqual(c.createdAt, env.clock.now)

        await env.applied(command("counters.update", #"{"counterId":"\#(id)","name":"Glasses","clearDailyGoal":true}"#))
        c = try unwrapped(await env.counters.counter(id))
        XCTAssertEqual(c.name, "Glasses")
        XCTAssertEqual(c.symbol, "drop.fill")
        XCTAssertNil(c.dailyGoal)

        await env.applied(command("counters.add", #"{"counterId":"\#(id)","delta":3}"#))
        await env.applied(command("counters.set", #"{"counterId":"\#(id)","todayTotal":10}"#))
        c = try unwrapped(await env.counters.counter(id))
        XCTAssertEqual(c.events.map(\.delta), [3, 7])
        XCTAssertEqual(CounterStats.today(c.events, now: env.clock.now, calendar: env.cal), 10)
        await env.applied(command("counters.set", #"{"counterId":"\#(id)","todayTotal":10}"#))
        c = try unwrapped(await env.counters.counter(id))
        XCTAssertEqual(c.events.count, 2, "already there: nothing added")

        let zero = await env.apply(command("counters.add", #"{"counterId":"\#(id)","delta":0}"#))
        XCTAssertEqual(zero.status, .failed)
        let huge = await env.apply(command("counters.add", #"{"counterId":"\#(id)","delta":5000}"#))
        XCTAssertEqual(huge.status, .failed)

        await env.applied(command("counters.archive", #"{"counterId":"\#(id)","archived":true}"#))
        c = try unwrapped(await env.counters.counter(id))
        XCTAssertTrue(c.archived)
        await env.applied(command("counters.delete", #"{"counterId":"\#(id)"}"#))
        let gone = await env.counters.counter(id)
        XCTAssertNil(gone)
    }

    // MARK: Subscriptions

    func testSubscriptionCommands() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("subscriptions.create", """
            {"subscriptionId":"\(id)","name":"Cloud","amount":"9.99","currency":"usd","cycle":"every-2-months","startDay":"2026-11-15",
             "remindDaysBefore":2,"category":"Software","notes":"family","paymentAccount":"Bank"}
            """))
        var s = try unwrapped(await env.subscriptions.all().first { $0.id == id })
        XCTAssertEqual(s.amount, Decimal(string: "9.99"))
        XCTAssertEqual(s.currency, "USD")
        XCTAssertEqual(s.cycle, .everyNMonths(2))
        XCTAssertEqual(wall(s.startDate), "2026-11-15 00:00")
        XCTAssertEqual(wall(s.nextRenewal), "2027-01-15 00:00", "the first renewal from today")
        XCTAssertEqual(s.remindDaysBefore, 2)
        XCTAssertEqual(s.category, "Software")
        XCTAssertEqual(s.paymentAccount, "Bank")
        XCTAssertTrue(s.active)

        let plain = UUID()
        await env.applied(command("subscriptions.create", #"{"subscriptionId":"\#(plain)","name":"News","cycle":"monthly"}"#))
        let p = try unwrapped(await env.subscriptions.all().first { $0.id == plain })
        XCTAssertEqual(p.amount, 0)
        XCTAssertEqual(p.currency, "EUR")
        XCTAssertEqual(wall(p.startDate), "2026-12-10 00:00", "start defaults to today")
        XCTAssertEqual(wall(p.nextRenewal), "2027-01-10 00:00", "as in the app: a renewal due today counts as paid at once")
        XCTAssertEqual(p.remindDaysBefore, 1)

        await env.applied(command("subscriptions.update", #"{"subscriptionId":"\#(id)","amount":"12","cycle":"monthly","active":false}"#))
        s = try unwrapped(await env.subscriptions.all().first { $0.id == id })
        XCTAssertEqual(s.amount, 12)
        XCTAssertEqual(s.cycle, .monthly)
        XCTAssertEqual(wall(s.nextRenewal), "2026-12-15 00:00", "a new cycle recomputes the next renewal")
        XCTAssertFalse(s.active)
        XCTAssertEqual(s.category, "Software")

        await env.applied(command("subscriptions.update", #"{"subscriptionId":"\#(id)","nextRenewalDay":"2027-02-01"}"#))
        s = try unwrapped(await env.subscriptions.all().first { $0.id == id })
        XCTAssertEqual(wall(s.nextRenewal), "2027-02-01 00:00")

        let badCycle = await env.apply(command("subscriptions.create", #"{"subscriptionId":"\#(UUID())","name":"x","cycle":"hourly"}"#))
        XCTAssertEqual(badCycle.status, .failed)

        await env.applied(command("subscriptions.delete", #"{"subscriptionId":"\#(id)"}"#))
        let left = await env.subscriptions.all().map(\.id)
        XCTAssertEqual(left, [plain])
    }
}

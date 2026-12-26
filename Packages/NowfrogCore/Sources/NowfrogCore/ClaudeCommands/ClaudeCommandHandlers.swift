import Foundation

/// The handlers of every command type, per section, over the stores the screens use.
enum ClaudeCommandHandlers {
    static func all(_ stores: ClaudeCommandStores) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        func add(_ more: [String: ClaudeCommandHandler]) { h.merge(more) { _, new in new } }
        if let s = stores.reminders { add(reminders(s)) }
        if let s = stores.calendar { add(calendar(s)); add(calendarMore(s)) }
        if let s = stores.counters { add(counters(s)); add(countersMore(s)) }
        if let s = stores.subscriptions { add(subscriptions(s)) }
        if let s = stores.finance { add(finance(s)); add(financeMore(s)); add(financePlans(s)) }
        if let s = stores.notes { add(notes(s, images: stores.noteImages)); add(notesMore(s)) }
        if let s = stores.voiceMemos { add(voiceMemos(s)); add(voiceMemosMore(s)) }
        if let s = stores.wardrobe { add(wardrobe(s, photos: stores.wardrobePhotos)) }
        if let s = stores.inventory { add(inventory(s, photos: stores.inventoryPhotos)) }
        if let s = stores.rss { add(rss(s)) }
        if let s = stores.saved { add(saved(s)) }
        if let s = stores.photos { add(photos(s, sender: stores.photoSender, deleter: stores.photoDeleter, saver: stores.photoSaver, editor: stores.photoEditor)) }
        if let s = stores.games { add(games(s, refresh: stores.gamesRefresh)) }
        if let s = stores.music { add(music(s)) }
        return h
    }

    /// Case-insensitive match among existing folder names.
    static func existingFolder(_ name: String, in folders: [String]) -> String? {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return folders.first { $0 == t } ?? folders.first { $0.caseInsensitiveCompare(t) == .orderedSame }
    }
}

// MARK: - Reminders

private struct ReminderListArgs: Decodable {
    let listId: UUID
    let name: String?
    let colorHex: CommandColor?
}

private struct ReminderDueArgs: Decodable {
    let day: EventDay
    let time: CommandTime?
}

private struct ReminderRepeatArgs: Decodable {
    let frequency: String
    let weekdays: [Int]?
    let monthDay: Int?
    let unit: RepeatUnit?
    let n: Int?
    let end: EventDay?

    func rule(dueDay: EventDay?, _ ctx: ClaudeCommandContext) throws -> RepeatRule {
        let f: RepeatFrequency
        switch frequency.lowercased() {
        case "daily": f = .daily
        case "weekly": f = .weekly(weekdays: try ClaudeCommandArgs.weekdays(weekdays))
        case "monthly":
            let d = monthDay ?? dueDay?.day ?? 1
            guard (1...31).contains(d) else { throw ClaudeCommandError.badArgument("monthDay is 1 to 31") }
            f = .monthly(day: d)
        case "yearly": f = .yearly
        case "every":
            guard let unit else { throw ClaudeCommandError.badArgument("a repeat \"every\" needs a unit") }
            f = .everyN(unit: unit, n: try ClaudeCommandArgs.interval(n, "n"))
        default:
            throw ClaudeCommandError.badArgument("unknown repeat frequency \"\(frequency)\"")
        }
        return RepeatRule(frequency: f, end: end.map(ctx.startOfDay))
    }
}

private struct ReminderArgs: Decodable {
    let reminderId: UUID
    let listId: UUID?
    let title: String?
    let notes: String?
    let due: ReminderDueArgs?
    let clearDue: Bool?
    let `repeat`: ReminderRepeatArgs?
    let clearRepeat: Bool?
    let priority: ReminderPriority?
    let flagged: Bool?
    let subtasks: [String]?
    let link: String?
    let clearLink: Bool?
}

private struct ReminderCompleteArgs: Decodable {
    let reminderId: UUID
    let done: Bool
}

private struct ReminderIdArgs: Decodable {
    let reminderId: UUID
}

extension ClaudeCommandHandlers {
    static func reminders(_ store: ReminderStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func due(_ d: ReminderDueArgs, _ ctx: ClaudeCommandContext) -> DueDate {
            if let t = d.time { return DueDate(date: ctx.date(d.day, t), hasTime: true) }
            return DueDate(date: ctx.startOfDay(d.day), hasTime: false)
        }
        @Sendable func requireList(_ id: UUID) async throws {
            guard await store.snapshot().lists.contains(where: { $0.id == id }) else { throw ClaudeCommandError.missing("list") }
        }
        @Sendable func subtasks(_ titles: [String], keeping old: [Subtask]) -> [Subtask] {
            titles.compactMap(\.commandText).map { t in
                old.first { $0.title == t } ?? Subtask(title: t)
            }
        }

        h["reminders.list_create"] = { args, ctx in
            let a = try ctx.decode(ReminderListArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            _ = try await store.createList(name: name, colorHex: a.colorHex?.hex ?? ReminderList.defaultColor,
                                          symbol: ReminderList.defaultSymbol, id: a.listId)
            return nil
        }
        h["reminders.list_update"] = { args, ctx in
            let a = try ctx.decode(ReminderListArgs.self, args)
            guard var list = await store.snapshot().lists.first(where: { $0.id == a.listId }) else {
                throw ClaudeCommandError.missing("list")
            }
            if let name = a.name { list.name = name }
            if let c = a.colorHex { list.colorHex = c.hex }
            try await store.updateList(list)
            return nil
        }
        h["reminders.list_delete"] = { args, ctx in
            let a = try ctx.decode(ReminderListArgs.self, args)
            try await requireList(a.listId)
            try await store.deleteList(a.listId)
            return nil
        }
        h["reminders.create"] = { args, ctx in
            let a = try ctx.decode(ReminderArgs.self, args)
            guard let title = a.title else { throw ClaudeCommandError.badArgument("missing \"title\"") }
            let listId: UUID
            if let id = a.listId {
                try await requireList(id)
                listId = id
            } else {
                listId = try await store.defaultListID()
            }
            let d = a.due.map { due($0, ctx) }
            let rule = try a.repeat.map { try $0.rule(dueDay: a.due?.day, ctx) }
            let r = Reminder(id: a.reminderId, listId: listId, title: title, notes: a.notes ?? "", due: d, recurrence: rule,
                             priority: a.priority ?? .none, flagged: a.flagged ?? false,
                             subtasks: subtasks(a.subtasks ?? [], keeping: []), link: a.link?.commandText)
            try await store.add(r)
            return nil
        }
        h["reminders.update"] = { args, ctx in
            let a = try ctx.decode(ReminderArgs.self, args)
            guard var r = await store.reminder(a.reminderId) else { throw ClaudeCommandError.missing("reminder") }
            if let id = a.listId {
                try await requireList(id)
                r.listId = id
            }
            if let t = a.title { r.title = t }
            if let n = a.notes { r.notes = n }
            if a.clearDue == true {
                r.due = nil
            } else if let d = a.due {
                r.due = due(d, ctx)
            }
            if a.clearRepeat == true {
                r.recurrence = nil
            } else if let rp = a.repeat {
                r.recurrence = try rp.rule(dueDay: r.due.map { EventDay($0.date, in: ctx.calendar) }, ctx)
            }
            if let p = a.priority { r.priority = p }
            if let f = a.flagged { r.flagged = f }
            if let s = a.subtasks { r.subtasks = subtasks(s, keeping: r.subtasks) }
            if a.clearLink == true {
                r.link = nil
            } else if let l = a.link {
                r.link = l.commandText
            }
            try await store.update(r)
            return nil
        }
        h["reminders.complete"] = { args, ctx in
            let a = try ctx.decode(ReminderCompleteArgs.self, args)
            guard await store.reminder(a.reminderId) != nil else { throw ClaudeCommandError.missing("reminder") }
            // The app's own completion: a repeating reminder is completed and its next occurrence added.
            let next = try await store.setCompleted(a.reminderId, a.done)
            guard let nextDue = next?.due else { return nil }
            return "next occurrence \(EventDay(nextDue.date, in: ctx.calendar))"
        }
        h["reminders.delete"] = { args, ctx in
            let a = try ctx.decode(ReminderIdArgs.self, args)
            guard await store.reminder(a.reminderId) != nil else { throw ClaudeCommandError.missing("reminder") }
            try await store.delete(a.reminderId)
            return nil
        }
        return h
    }
}

// MARK: - Calendar

private struct CalendarArgs: Decodable {
    let calendarId: UUID
    let name: String?
    let colorHex: CommandColor?
    let hidden: Bool?
}

private struct EventRepeatArgs: Decodable {
    let unit: RepeatUnit
    let interval: Int?
    let weekdays: [Int]?
    let until: EventDay?
    let count: Int?

    func recurrence() throws -> EventRecurrence {
        if let count, count < 1 { throw ClaudeCommandError.badArgument("count is at least 1") }
        return EventRecurrence(unit: unit, interval: try ClaudeCommandArgs.interval(interval, "interval"),
                               weekdays: unit == .week ? try ClaudeCommandArgs.weekdays(weekdays) : [], until: until, count: count)
    }
}

private struct EventArgs: Decodable {
    let eventId: UUID
    let calendarId: UUID?
    let title: String?
    let allDay: Bool?
    let startDay: EventDay?
    let startTime: CommandTime?
    let endDay: EventDay?
    let endTime: CommandTime?
    let location: String?
    let notes: String?
    let alerts: [Int]?
    let `repeat`: EventRepeatArgs?
    let clearRepeat: Bool?

    var touchesTime: Bool { allDay != nil || startDay != nil || startTime != nil || endDay != nil || endTime != nil }

    /// A timed event's end from the given end fields, else `fallback`.
    func end(startDay day: EventDay, startTime: CommandTime, fallback: Date, _ ctx: ClaudeCommandContext) -> Date {
        if let et = endTime { return ctx.date(endDay ?? day, et) }
        if let ed = endDay { return ctx.date(ed, startTime) }
        return fallback
    }

    /// The event's time after this command: fields given overlay the current start and end (wall clock in the phone's
    /// zone); moving only the start keeps the length.
    func time(over current: EventTime?, _ ctx: ClaudeCommandContext) throws -> EventTime {
        let zone = ctx.calendar.timeZone.identifier
        switch current {
        case nil, .allDay?:
            var first: EventDay, span = 0, wasAllDay = false
            if case .allDay(let f, let l)? = current {
                first = f
                span = max(0, f.days(to: l))
                wasAllDay = true
            } else {
                guard let s = startDay else { throw ClaudeCommandError.badArgument("missing \"startDay\"") }
                first = s
            }
            first = startDay ?? first
            if allDay ?? (wasAllDay || startTime == nil) {
                return .allDay(first: first, last: endDay ?? first.adding(days: span))
            }
            guard let st = startTime else { throw ClaudeCommandError.badArgument("a timed event needs \"startTime\"") }
            let start = ctx.date(first, st)
            return .timed(start: start, end: end(startDay: first, startTime: st, fallback: start.addingTimeInterval(3600), ctx),
                          timeZone: zone)
        case .timed(let start0, let end0, _)?:
            let sDay = EventDay(start0, in: ctx.calendar), eDay = EventDay(end0, in: ctx.calendar)
            if allDay == true {
                let first = startDay ?? sDay
                return .allDay(first: first, last: endDay ?? first.adding(days: max(0, sDay.days(to: eDay))))
            }
            let day = startDay ?? sDay
            let st = startTime ?? ctx.time(of: start0)
            let start = ctx.date(day, st)
            let end: Date
            if endDay == nil && endTime == nil {
                end = start.addingTimeInterval(end0.timeIntervalSince(start0))
            } else {
                end = ctx.date(endDay ?? day.adding(days: sDay.days(to: eDay)), endTime ?? ctx.time(of: end0))
            }
            return .timed(start: start, end: end, timeZone: zone)
        }
    }
}

private struct EventIdArgs: Decodable {
    let eventId: UUID
}

extension ClaudeCommandHandlers {
    static func calendar(_ store: CalendarStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func requireCalendar(_ id: UUID) async throws {
            guard await store.snapshot().calendars.contains(where: { $0.id == id }) else {
                throw ClaudeCommandError.missing("calendar")
            }
        }

        h["calendar.calendar_create"] = { args, ctx in
            let a = try ctx.decode(CalendarArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            _ = try await store.createCalendar(name: name, colorHex: a.colorHex?.hex ?? EventCalendar.defaultColor, id: a.calendarId)
            return nil
        }
        h["calendar.calendar_update"] = { args, ctx in
            let a = try ctx.decode(CalendarArgs.self, args)
            guard var c = await store.snapshot().calendars.first(where: { $0.id == a.calendarId }) else {
                throw ClaudeCommandError.missing("calendar")
            }
            if let name = a.name { c.name = name }
            if let color = a.colorHex { c.colorHex = color.hex }
            if let hidden = a.hidden { c.isHidden = hidden }
            try await store.updateCalendar(c)
            return nil
        }
        h["calendar.calendar_delete"] = { args, ctx in
            let a = try ctx.decode(CalendarArgs.self, args)
            try await requireCalendar(a.calendarId)
            try await store.deleteCalendar(a.calendarId)
            return nil
        }
        h["calendar.create"] = { args, ctx in
            let a = try ctx.decode(EventArgs.self, args)
            guard let title = a.title else { throw ClaudeCommandError.badArgument("missing \"title\"") }
            guard await store.event(a.eventId) == nil else { throw ClaudeCommandError.failed("That event already exists.") }
            let time = try a.time(over: nil, ctx)
            let calendarId: UUID
            if let id = a.calendarId {
                try await requireCalendar(id)
                calendarId = id
            } else {
                calendarId = try await store.defaultCalendarID()
            }
            let e = CalendarEvent(id: a.eventId, calendarId: calendarId, title: title, location: a.location ?? "", notes: a.notes ?? "",
                                  time: time, recurrence: try a.repeat.map { try $0.recurrence() },
                                  alerts: (a.alerts ?? []).map(EventAlert.init(minutesBefore:)))
            _ = try await store.add(e)
            return nil
        }
        h["calendar.update"] = { args, ctx in
            let a = try ctx.decode(EventArgs.self, args)
            guard var e = await store.event(a.eventId) else { throw ClaudeCommandError.missing("event") }
            if let id = a.calendarId {
                try await requireCalendar(id)
                e.calendarId = id
            }
            if let t = a.title { e.title = t }
            if let l = a.location { e.location = l }
            if let n = a.notes { e.notes = n }
            if let alerts = a.alerts { e.alerts = alerts.map(EventAlert.init(minutesBefore:)) }
            if a.touchesTime { e.time = try a.time(over: e.time, ctx) }
            if a.clearRepeat == true {
                e.recurrence = nil
            } else if let r = a.repeat {
                e.recurrence = try r.recurrence()
            }
            // The whole series, as "all events" in the app.
            try await store.update(e)
            return nil
        }
        h["calendar.delete"] = { args, ctx in
            let a = try ctx.decode(EventIdArgs.self, args)
            guard await store.event(a.eventId) != nil else { throw ClaudeCommandError.missing("event") }
            try await store.delete(a.eventId)
            return nil
        }
        return h
    }
}

// MARK: - Counters

private struct CounterArgs: Decodable {
    let counterId: UUID
    let name: String?
    let symbol: String?
    let colorHex: CommandColor?
    let dailyGoal: Int?
    let clearDailyGoal: Bool?
    let delta: Int?
    let todayTotal: Int?
    let archived: Bool?
}

extension ClaudeCommandHandlers {
    static func counters(_ store: CounterStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func existing(_ id: UUID) async throws -> Counter {
            guard let c = await store.counter(id) else { throw ClaudeCommandError.missing("counter") }
            return c
        }

        h["counters.create"] = { args, ctx in
            let a = try ctx.decode(CounterArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            _ = try await store.create(name: name, symbol: a.symbol?.commandText ?? Counter.defaultSymbol,
                                       colorHex: a.colorHex?.hex ?? Counter.defaultColor, dailyGoal: a.dailyGoal, id: a.counterId)
            return nil
        }
        h["counters.update"] = { args, ctx in
            let a = try ctx.decode(CounterArgs.self, args)
            let c = try await existing(a.counterId)
            let goal = a.clearDailyGoal == true ? nil : (a.dailyGoal ?? c.dailyGoal)
            try await store.edit(c.id, name: a.name ?? c.name, symbol: a.symbol?.commandText ?? c.symbol,
                                 colorHex: a.colorHex?.hex ?? c.colorHex, dailyGoal: goal)
            return nil
        }
        h["counters.add"] = { args, ctx in
            let a = try ctx.decode(CounterArgs.self, args)
            guard let delta = a.delta else { throw ClaudeCommandError.badArgument("missing \"delta\"") }
            guard delta != 0, (-1000...1000).contains(delta) else {
                throw ClaudeCommandError.badArgument("delta is -1000 to 1000 and not zero")
            }
            _ = try await existing(a.counterId)
            try await store.add(delta, to: a.counterId)
            return nil
        }
        h["counters.set"] = { args, ctx in
            let a = try ctx.decode(CounterArgs.self, args)
            guard let target = a.todayTotal else { throw ClaudeCommandError.badArgument("missing \"todayTotal\"") }
            guard (-1_000_000...1_000_000).contains(target) else { throw ClaudeCommandError.badArgument("todayTotal is too large") }
            let c = try await existing(a.counterId)
            let today = CounterStats.today(c.events, now: ctx.now, calendar: ctx.calendar)
            let diff = target - today
            guard diff != 0 else { return "already \(target) today" }
            try await store.add(diff, to: c.id)
            return nil
        }
        h["counters.archive"] = { args, ctx in
            let a = try ctx.decode(CounterArgs.self, args)
            guard let archived = a.archived else { throw ClaudeCommandError.badArgument("missing \"archived\"") }
            _ = try await existing(a.counterId)
            try await store.setArchived(a.counterId, archived)
            return nil
        }
        h["counters.delete"] = { args, ctx in
            let a = try ctx.decode(CounterArgs.self, args)
            _ = try await existing(a.counterId)
            try await store.delete(a.counterId)
            return nil
        }
        return h
    }
}

// MARK: - Subscriptions

private struct SubscriptionArgs: Decodable {
    let subscriptionId: UUID
    let name: String?
    let amount: CommandAmount?
    let currency: String?
    let cycle: BillingCycle?
    let startDay: EventDay?
    let nextRenewalDay: EventDay?
    let remindDaysBefore: Int?
    let category: String?
    let notes: String?
    let active: Bool?
    let paymentAccount: String?
}

extension ClaudeCommandHandlers {
    static func subscriptions(_ store: SubscriptionStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func firstRenewal(_ s: SubscriptionItem, _ ctx: ClaudeCommandContext) -> Date {
            SubscriptionMath.firstRenewal(start: s.startDate, cycle: s.cycle, onOrAfter: ctx.now, calendar: ctx.calendar) ?? s.startDate
        }

        h["subscriptions.create"] = { args, ctx in
            let a = try ctx.decode(SubscriptionArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            guard let cycle = a.cycle else { throw ClaudeCommandError.badArgument("missing \"cycle\"") }
            guard await !store.all().contains(where: { $0.id == a.subscriptionId }) else {
                throw ClaudeCommandError.failed("That subscription already exists.")
            }
            let start = ctx.startOfDay(a.startDay ?? ctx.today)
            var s = SubscriptionItem(id: a.subscriptionId, name: name, amount: a.amount?.value ?? 0, currency: a.currency ?? "EUR",
                                     cycle: cycle, startDate: start, nextRenewal: start, remindDaysBefore: a.remindDaysBefore ?? 1,
                                     category: a.category ?? "", notes: a.notes ?? "", active: a.active ?? true,
                                     paymentAccount: a.paymentAccount?.commandText)
            s.nextRenewal = a.nextRenewalDay.map(ctx.startOfDay) ?? firstRenewal(s, ctx)
            _ = try await store.add(s)
            return nil
        }
        h["subscriptions.update"] = { args, ctx in
            let a = try ctx.decode(SubscriptionArgs.self, args)
            guard var s = await store.all().first(where: { $0.id == a.subscriptionId }) else {
                throw ClaudeCommandError.missing("subscription")
            }
            if let v = a.name { s.name = v }
            if let v = a.amount { s.amount = v.value }
            if let v = a.currency { s.currency = v }
            if let v = a.cycle { s.cycle = v }
            if let v = a.startDay { s.startDate = ctx.startOfDay(v) }
            if let v = a.remindDaysBefore { s.remindDaysBefore = v }
            if let v = a.category { s.category = v }
            if let v = a.notes { s.notes = v }
            if let v = a.active { s.active = v }
            if let v = a.paymentAccount { s.paymentAccount = v.commandText }
            if let v = a.nextRenewalDay {
                s.nextRenewal = ctx.startOfDay(v)
            } else if a.cycle != nil || a.startDay != nil {
                // As the editor suggests: the first renewal from today on the new schedule.
                s.nextRenewal = firstRenewal(s, ctx)
            }
            try await store.update(s)
            return nil
        }
        h["subscriptions.delete"] = { args, ctx in
            let a = try ctx.decode(SubscriptionArgs.self, args)
            guard await store.all().contains(where: { $0.id == a.subscriptionId }) else {
                throw ClaudeCommandError.missing("subscription")
            }
            try await store.delete(a.subscriptionId)
            return nil
        }
        return h
    }
}

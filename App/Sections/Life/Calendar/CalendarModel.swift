import SwiftUI
import NowfrogCore

/// The calendar as the screens see it, plus the pending local notifications kept in step with every change.
@MainActor @Observable
final class CalendarModel {
    private(set) var calendars: [EventCalendar] = []
    private(set) var events: [CalendarEvent] = []
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    let calendar = Calendar.autoupdatingCurrent

    @ObservationIgnored let store: CalendarStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var notificationTask: Task<Void, Never>?

    init(store: CalendarStore) {
        self.store = store
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.calendars = snapshot.calendars
                self.events = snapshot.events
                self.scheduleNotifications()
            }
        }
    }

    /// Replaces the pending calendar notifications with the next 60 (serially, one update after the other).
    func scheduleNotifications() {
        let plan = CalendarQueries.notificationPlan(events, now: Date(), calendar: calendar, limit: 60)
        let previous = notificationTask
        notificationTask = Task {
            await previous?.value
            await LocalNotifications.apply(plan, prefix: "calendar.")
        }
    }

    // MARK: Queries

    func eventCalendar(_ id: UUID) -> EventCalendar? { calendars.first { $0.id == id } }

    func color(_ event: CalendarEvent) -> Color {
        Color(lifeHex: eventCalendar(event.calendarId)?.colorHex ?? EventCalendar.defaultColor)
    }

    /// Occurrences of the visible calendars overlapping [from, to).
    func occurrences(from: Date, to: Date) -> [EventOccurrence] {
        CalendarQueries.visibleOccurrences(events, calendars: calendars, from: from, to: to, calendar: calendar)
    }

    func event(_ id: UUID) -> CalendarEvent? { events.first { $0.id == id } }

    // MARK: Calendars

    func createCalendar(name: String, colorHex: String) {
        run { _ = try await $0.createCalendar(name: name, colorHex: colorHex) }
    }

    func updateCalendar(_ c: EventCalendar) {
        run { try await $0.updateCalendar(c) }
    }

    func setHidden(_ c: EventCalendar, _ hidden: Bool) {
        let id = c.id
        run { try await $0.setHidden(id, hidden) }
    }

    func setAllHidden(_ hidden: Bool) {
        let ids = calendars.map(\.id)
        run { [ids] store in
            for id in ids { try await store.setHidden(id, hidden) }
        }
    }

    func deleteCalendar(_ c: EventCalendar) {
        let id = c.id
        run { try await $0.deleteCalendar(id) }
    }

    func moveCalendars(from source: IndexSet, to destination: Int) {
        var ids = calendars.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        run { [ids] store in try await store.moveCalendars(ids) }
    }

    /// A calendar for a new event (the first visible one; created if there is none).
    func defaultCalendarID() async -> UUID? {
        do {
            return try await store.defaultCalendarID()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: Events

    func add(_ event: CalendarEvent) {
        run { _ = try await $0.add(event) }
    }

    /// The whole event (every occurrence of a series).
    func update(_ event: CalendarEvent) {
        run { try await $0.update(event) }
    }

    func updateOccurrence(_ edited: CalendarEvent, day: EventDay, scope: EventEditScope) {
        run { try await $0.updateOccurrence(edited, day: day, scope: scope) }
    }

    func delete(_ event: CalendarEvent) {
        let id = event.id
        run { try await $0.delete(id) }
    }

    func deleteOccurrence(_ occurrence: EventOccurrence, scope: EventEditScope) {
        let id = occurrence.event.id, day = occurrence.day
        run { try await $0.deleteOccurrence(seriesId: id, day: day, scope: scope) }
    }

    private func run(_ work: @escaping @Sendable (CalendarStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }
}

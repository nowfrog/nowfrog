import SwiftUI
import NowfrogCore

/// Reminders as the screens see them, plus the pending local notifications kept in step with every change.
@MainActor @Observable
final class RemindersModel {
    private(set) var lists: [ReminderList] = []
    private(set) var reminders: [Reminder] = []
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    let calendar = Calendar.autoupdatingCurrent

    @ObservationIgnored let store: ReminderStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var notificationTask: Task<Void, Never>?

    init(store: ReminderStore) {
        self.store = store
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        Task { [weak self] in
            for await snapshot in await store.changes() {
                guard let self else { return }
                self.lists = snapshot.lists
                self.reminders = snapshot.reminders
                self.scheduleNotifications()
            }
        }
    }

    /// Replaces the pending reminder notifications with the next 60 (serially, one update after the other).
    func scheduleNotifications() {
        let plan = ReminderQueries.notificationPlan(reminders, lists: lists, now: Date(), limit: 60)
        let previous = notificationTask
        notificationTask = Task {
            await previous?.value
            await LocalNotifications.apply(plan, prefix: "reminder.")
        }
    }

    // MARK: Queries

    func list(_ id: UUID) -> ReminderList? { lists.first { $0.id == id } }

    func counts() -> [SmartList: Int] { ReminderQueries.counts(reminders, now: Date(), calendar: calendar) }

    func items(_ smart: SmartList) -> [Reminder] {
        switch smart {
        case .today: return ReminderQueries.today(reminders, now: Date(), calendar: calendar)
        case .scheduled: return ReminderQueries.scheduled(reminders, calendar: calendar).flatMap(\.reminders)
        case .all: return ReminderQueries.all(reminders)
        case .flagged: return ReminderQueries.flagged(reminders)
        case .completed: return ReminderQueries.completed(reminders)
        }
    }

    func scheduledDays() -> [ScheduledDay] { ReminderQueries.scheduled(reminders, calendar: calendar) }

    func items(inList id: UUID, showCompleted: Bool) -> [Reminder] {
        let open = ReminderQueries.inList(id, reminders)
        guard showCompleted else { return open }
        return open + ReminderQueries.completed(reminders.filter { $0.listId == id })
    }

    func openCount(inList id: UUID) -> Int {
        reminders.filter { $0.listId == id && !$0.isCompleted }.count
    }

    func isOverdue(_ r: Reminder) -> Bool { ReminderQueries.isOverdue(r, now: Date(), calendar: calendar) }

    // MARK: Lists

    func createList(name: String, colorHex: String, symbol: String) {
        run { _ = try await $0.createList(name: name, colorHex: colorHex, symbol: symbol) }
    }

    func updateList(_ list: ReminderList) {
        run { try await $0.updateList(list) }
    }

    func deleteList(_ list: ReminderList) {
        let id = list.id
        run { try await $0.deleteList(id) }
    }

    func moveLists(from source: IndexSet, to destination: Int) {
        var ids = lists.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        run { [ids] store in try await store.moveLists(ids) }
    }

    // MARK: Reminders

    /// Quick add from a list or a smart list: Today gets today's date, Flagged a flag; smart lists use the first list.
    func quickAdd(_ title: String, source: ReminderSource) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var due: DueDate?
        var flagged = false
        var listId: UUID?
        switch source {
        case .list(let id):
            listId = id
        case .smart(.today), .smart(.scheduled):
            due = DueDate(date: calendar.startOfDay(for: Date()), hasTime: false)
        case .smart(.flagged):
            flagged = true
        case .smart:
            break
        }
        run { [listId, due, flagged] store in
            let target: UUID
            if let listId {
                target = listId
            } else {
                target = try await store.defaultListID()
            }
            _ = try await store.add(title: trimmed, to: target, due: due, flagged: flagged)
        }
    }

    /// Saves a reminder made in the detail sheet (`isNew`) or edited there.
    func save(_ draft: Reminder, isNew: Bool) {
        run { store in
            if isNew {
                let created = try await store.add(title: draft.title, to: draft.listId)
                var full = draft
                full.id = created.id
                full.createdAt = created.createdAt
                full.order = created.order
                try await store.update(full)
            } else {
                try await store.update(draft)
            }
        }
    }

    func toggleCompleted(_ r: Reminder) {
        let id = r.id, done = !r.isCompleted
        run { _ = try await $0.setCompleted(id, done) }
    }

    func toggleFlag(_ r: Reminder) {
        var copy = r
        copy.flagged.toggle()
        run { [copy] store in try await store.update(copy) }
    }

    func delete(_ r: Reminder) {
        let id = r.id
        run { try await $0.delete(id) }
    }

    func move(in listId: UUID, visible: [Reminder], from source: IndexSet, to destination: Int) {
        var ids = visible.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        run { [ids] store in try await store.reorder(in: listId, ids: ids) }
    }

    /// A list id to start a new reminder in (the first list; created if there is none).
    func defaultListID() async -> UUID? {
        do {
            return try await store.defaultListID()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func run(_ work: @escaping @Sendable (ReminderStore) async throws -> Void) {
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

enum ReminderSource: Hashable {
    case smart(SmartList)
    case list(UUID)
}

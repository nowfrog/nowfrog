import Foundation

public struct RemindersSnapshot: Equatable, Sendable {
    /// In the user's order.
    public var lists: [ReminderList]
    /// Every reminder, completed ones included, list by list.
    public var reminders: [Reminder]

    public init(lists: [ReminderList], reminders: [Reminder]) {
        self.lists = lists
        self.reminders = reminders
    }
}

/// The Reminders section: `Documents/Reminders/<listId>.json` holds a list and its reminders,
/// `lists.json` the order of the lists. The files are the truth.
public actor ReminderStore {
    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private struct Entry {
        var list: ReminderList
        var reminders: [Reminder]
        var url: URL
    }

    private var entries: [UUID: Entry] = [:]
    private var listOrder: [UUID] = []
    private var loaded = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<RemindersSnapshot>()

    static let indexName = "lists"

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        var skipped: [SkippedFile] = []
        var order: [UUID] = []
        do {
            order = try JSONFileStore(directory: directory).read(ReminderListsIndex.self, name: Self.indexName)?.order ?? []
        } catch JSONFileError.corrupt(let movedTo) {
            skipped.append(SkippedFile(name: "\(Self.indexName).json", reason: "Unreadable, moved to \(movedTo.lastPathComponent)"))
        } catch {
            skipped.append(SkippedFile(name: "\(Self.indexName).json", reason: SectionFiles.describe(error)))
        }

        var found: [UUID: Entry] = [:]
        var seenReminders = Set<UUID>()
        let decoder = JSONFileStore.makeDecoder()
        for url in SectionFiles.jsonFiles(in: directory, excluding: ["\(Self.indexName).json"]) {
            do {
                var file = try decoder.decode(ReminderListFile.self, from: Data(contentsOf: url))
                if let other = found[file.list.id] {
                    skipped.append(SkippedFile(name: url.lastPathComponent, reason: "Same list id as \(other.url.lastPathComponent)"))
                    continue
                }
                var reminders: [Reminder] = []
                for var r in file.reminders where !seenReminders.contains(r.id) {
                    seenReminders.insert(r.id)
                    r.listId = file.list.id
                    reminders.append(r)
                }
                file.reminders = reminders
                found[file.list.id] = Entry(list: file.list, reminders: reminders, url: url)
            } catch {
                skipped.append(SkippedFile(name: url.lastPathComponent, reason: SectionFiles.describe(error)))
            }
        }
        entries = found
        listOrder = order
        loaded = true
        lastReport = LoadReport(loaded: found.count, skipped: skipped)
        listeners.send(makeSnapshot())
        return lastReport
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    private func orderedLists() -> [ReminderList] {
        let position = Dictionary(listOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return entries.values.map(\.list).sorted {
            (position[$0.id] ?? .max, $0.order, $0.name, $0.id.uuidString) < (position[$1.id] ?? .max, $1.order, $1.name, $1.id.uuidString)
        }
    }

    private func makeSnapshot() -> RemindersSnapshot {
        let lists = orderedLists()
        return RemindersSnapshot(lists: lists, reminders: lists.flatMap { entries[$0.id]?.reminders ?? [] })
    }

    public func snapshot() -> RemindersSnapshot {
        ensureLoaded()
        return makeSnapshot()
    }

    public func reminder(_ id: UUID) -> Reminder? {
        ensureLoaded()
        return locate(id).map { entries[$0.list]!.reminders[$0.index] }
    }

    public func changes() -> AsyncStream<RemindersSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: makeSnapshot())
    }

    // MARK: Lists

    /// `id`: a list Claude created (its id comes from the Worker); refused when already in use.
    public func createList(name: String, colorHex: String, symbol: String, id: UUID? = nil) throws -> ReminderList {
        ensureLoaded()
        if let id, entries[id] != nil { throw LifeStoreError.invalid("That list already exists.") }
        let order = (entries.values.map(\.list.order).max() ?? -1) + 1
        let list = ReminderList(id: id ?? UUID(), name: try Self.clean(name, "Give the list a name."), colorHex: colorHex,
                                symbol: symbol, order: order)
        let entry = Entry(list: list, reminders: [], url: directory.appendingPathComponent("\(list.id.uuidString).json"))
        try write(entry)
        entries[list.id] = entry
        listOrder = orderedLists().map(\.id)
        try writeIndex()
        publish()
        return list
    }

    /// Name, colour and symbol; the order changes with `moveLists`.
    public func updateList(_ list: ReminderList) throws {
        ensureLoaded()
        guard var entry = entries[list.id] else { throw LifeStoreError.notFound }
        entry.list.name = try Self.clean(list.name, "Give the list a name.")
        entry.list.colorHex = list.colorHex
        entry.list.symbol = list.symbol
        try write(entry)
        entries[list.id] = entry
        publish()
    }

    /// Moves the list's file, reminders included, to `Reminders/.trash/`.
    public func deleteList(_ id: UUID) throws {
        ensureLoaded()
        guard let entry = entries[id] else { throw LifeStoreError.notFound }
        try SectionFiles.moveToTrash(entry.url, directory: directory)
        entries[id] = nil
        listOrder.removeAll { $0 == id }
        try writeIndex()
        publish()
    }

    public func moveLists(_ ids: [UUID]) throws {
        ensureLoaded()
        var order = ids.filter { entries[$0] != nil }
        order += orderedLists().map(\.id).filter { !order.contains($0) }
        for (i, id) in order.enumerated() where entries[id]!.list.order != i {
            entries[id]!.list.order = i
            try write(entries[id]!)
        }
        listOrder = order
        try writeIndex()
        publish()
    }

    /// The first list, created ("Reminders") when there is none: where quick-added reminders go.
    public func defaultListID() throws -> UUID {
        ensureLoaded()
        if let first = orderedLists().first { return first.id }
        return try createList(name: "Reminders", colorHex: ReminderList.defaultColor, symbol: ReminderList.defaultSymbol).id
    }

    // MARK: Reminders

    public func add(title: String, to listId: UUID, due: DueDate? = nil, flagged: Bool = false) throws -> Reminder {
        ensureLoaded()
        guard var entry = entries[listId] else { throw LifeStoreError.notFound }
        let r = Reminder(listId: listId, title: try Self.clean(title, "Give the reminder a title."), due: due,
                         flagged: flagged, createdAt: now(), order: Self.nextOrder(entry.reminders))
        entry.reminders.append(r)
        try write(entry)
        entries[listId] = entry
        publish()
        return r
    }

    /// Adds a reminder made elsewhere (Claude) with its own id, at the end of its list; refused when the id is in use.
    /// As in `update`, a repeat needs a due date and starts from it.
    @discardableResult
    public func add(_ reminder: Reminder) throws -> Reminder {
        ensureLoaded()
        guard var entry = entries[reminder.listId] else { throw LifeStoreError.notFound }
        guard locate(reminder.id) == nil else { throw LifeStoreError.invalid("That reminder already exists.") }
        var r = reminder
        r.title = try Self.clean(r.title, "Give the reminder a title.")
        if let due = r.due, var rule = r.recurrence {
            if rule.anchor == nil { rule.anchor = due.date }
            r.recurrence = rule
        } else {
            r.recurrence = nil
        }
        r.createdAt = now()
        r.order = Self.nextOrder(entry.reminders)
        entry.reminders.append(r)
        try write(entry)
        entries[r.listId] = entry
        publish()
        return r
    }

    /// Saves every field of the reminder. Moving it to another list puts it at the end of that list.
    public func update(_ reminder: Reminder) throws {
        ensureLoaded()
        guard let at = locate(reminder.id) else { throw LifeStoreError.notFound }
        guard entries[reminder.listId] != nil else { throw LifeStoreError.notFound }
        let old = entries[at.list]!.reminders[at.index]
        var r = reminder
        r.title = try Self.clean(r.title, "Give the reminder a title.")
        if let due = r.due, var rule = r.recurrence {
            if rule.anchor == nil || old.due != due || old.recurrence?.frequency != rule.frequency {
                rule.anchor = due.date
            }
            r.recurrence = rule
        } else {
            // A repeat needs a date to start from.
            r.recurrence = nil
        }
        if r.listId == at.list {
            entries[at.list]!.reminders[at.index] = r
            try write(entries[at.list]!)
        } else {
            entries[at.list]!.reminders.remove(at: at.index)
            r.order = Self.nextOrder(entries[r.listId]!.reminders)
            entries[r.listId]!.reminders.append(r)
            try write(entries[at.list]!)
            try write(entries[r.listId]!)
        }
        publish()
    }

    /// Completing a repeating reminder adds its next occurrence, which is returned.
    @discardableResult
    public func setCompleted(_ id: UUID, _ done: Bool) throws -> Reminder? {
        ensureLoaded()
        guard let at = locate(id) else { throw LifeStoreError.notFound }
        var r = entries[at.list]!.reminders[at.index]
        if !done {
            r.completedAt = nil
            entries[at.list]!.reminders[at.index] = r
            try write(entries[at.list]!)
            publish()
            return nil
        }
        guard !r.isCompleted else { return nil }
        let when = now()
        var next: Reminder?
        if let due = r.due, let rule = r.recurrence, let nextDue = Recurrence.nextOccurrence(after: due, rule: rule, calendar: calendar) {
            var n = r
            n.id = UUID()
            n.due = nextDue
            n.completedAt = nil
            n.createdAt = when
            n.subtasks = r.subtasks.map { Subtask(id: $0.id, title: $0.title, done: false) }
            next = n
        }
        r.completedAt = when
        r.recurrence = nil
        entries[at.list]!.reminders[at.index] = r
        if let next { entries[at.list]!.reminders.insert(next, at: at.index + 1) }
        try write(entries[at.list]!)
        try? activity.append(ActivityEvent(section: .reminders, kind: .completed, itemId: id.uuidString, title: r.title,
                                           at: when, value: nil))
        publish()
        return next
    }

    public func delete(_ id: UUID) throws {
        ensureLoaded()
        guard let at = locate(id) else { throw LifeStoreError.notFound }
        entries[at.list]!.reminders.remove(at: at.index)
        try write(entries[at.list]!)
        publish()
    }

    /// Puts the given reminders of a list in this order; the others keep theirs after them.
    public func reorder(in listId: UUID, ids: [UUID]) throws {
        ensureLoaded()
        guard var entry = entries[listId] else { throw LifeStoreError.notFound }
        let current = ReminderQueries.stable(entry.reminders, by: ReminderQueries.byOrder).map(\.id)
        var order = ids.filter { current.contains($0) }
        order += current.filter { !order.contains($0) }
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        for i in entry.reminders.indices {
            entry.reminders[i].order = position[entry.reminders[i].id] ?? i
        }
        try write(entry)
        entries[listId] = entry
        publish()
    }

    // MARK: Helpers

    private func locate(_ id: UUID) -> (list: UUID, index: Int)? {
        for (listId, entry) in entries {
            if let i = entry.reminders.firstIndex(where: { $0.id == id }) { return (listId, i) }
        }
        return nil
    }

    private func write(_ entry: Entry) throws {
        try SectionFiles.write(ReminderListFile(list: entry.list, reminders: entry.reminders), to: entry.url)
    }

    private func writeIndex() throws {
        try SectionFiles.write(ReminderListsIndex(order: listOrder), to: directory.appendingPathComponent("\(Self.indexName).json"))
    }

    private func publish() {
        listeners.send(makeSnapshot())
    }

    static func nextOrder(_ reminders: [Reminder]) -> Int {
        (reminders.map(\.order).max() ?? -1).saturatingAdd(1)
    }

    static func clean(_ text: String, _ message: String) throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw LifeStoreError.invalid(message) }
        return t
    }
}

import Foundation

public struct ReminderList: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// "#RRGGBB"
    public var colorHex: String
    /// SF Symbol name.
    public var symbol: String
    public var order: Int

    public static let defaultColor = "#3D7BFF"
    public static let defaultSymbol = "list.bullet"

    public init(id: UUID = UUID(), name: String, colorHex: String = ReminderList.defaultColor,
                symbol: String = ReminderList.defaultSymbol, order: Int = 0) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.symbol = symbol
        self.order = order
    }

    private enum CodingKeys: String, CodingKey { case id, name, colorHex, symbol, order }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? Self.defaultColor
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? Self.defaultSymbol
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
    }
}

/// When a reminder is due. Without a time, `date` is the start of the day in the user's calendar.
public struct DueDate: Codable, Equatable, Hashable, Sendable {
    public var date: Date
    public var hasTime: Bool

    public init(date: Date, hasTime: Bool) {
        self.date = date
        self.hasTime = hasTime
    }
}

public enum RepeatUnit: String, Codable, CaseIterable, Sendable {
    case day, week, month, year
}

public enum RepeatFrequency: Codable, Equatable, Hashable, Sendable {
    case daily
    /// Calendar weekday numbers: 1 = Sunday, 2 = Monday … 7 = Saturday. Empty: the anchor's weekday.
    case weekly(weekdays: [Int])
    /// Day of the month (1…31), clamped to the month's last day.
    case monthly(day: Int)
    case yearly
    case everyN(unit: RepeatUnit, n: Int)
}

public struct RepeatRule: Codable, Equatable, Hashable, Sendable {
    public var frequency: RepeatFrequency
    /// Last day an occurrence may fall on (inclusive).
    public var end: Date?
    /// The due date the series started from: keeps the 31st, 29 February and the time of day from drifting
    /// after a short month or a daylight-saving change. Nil: the current due date is used.
    public var anchor: Date?

    public init(frequency: RepeatFrequency, end: Date? = nil, anchor: Date? = nil) {
        self.frequency = frequency
        self.end = end
        self.anchor = anchor
    }
}

public enum ReminderPriority: String, Codable, CaseIterable, Sendable {
    case none, low, medium, high
}

public struct Subtask: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var done: Bool

    public init(id: UUID = UUID(), title: String, done: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
    }
}

public struct Reminder: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var listId: UUID
    public var title: String
    public var notes: String
    public var due: DueDate?
    /// Stored as `repeat` in the file.
    public var recurrence: RepeatRule?
    public var priority: ReminderPriority
    public var flagged: Bool
    public var completedAt: Date?
    public var subtasks: [Subtask]
    /// A `nowfrog://` link to any item (a show, a subscription…).
    public var link: String?
    public var createdAt: Date
    public var order: Int

    public var isCompleted: Bool { completedAt != nil }

    public init(id: UUID = UUID(), listId: UUID, title: String, notes: String = "", due: DueDate? = nil,
                recurrence: RepeatRule? = nil, priority: ReminderPriority = .none, flagged: Bool = false,
                completedAt: Date? = nil, subtasks: [Subtask] = [], link: String? = nil,
                createdAt: Date = Date(timeIntervalSince1970: 0), order: Int = 0) {
        self.id = id
        self.listId = listId
        self.title = title
        self.notes = notes
        self.due = due
        self.recurrence = recurrence
        self.priority = priority
        self.flagged = flagged
        self.completedAt = completedAt
        self.subtasks = subtasks
        self.link = link
        self.createdAt = createdAt
        self.order = order
    }

    private enum CodingKeys: String, CodingKey {
        case id, listId, title, notes, due, recurrence = "repeat", priority, flagged, completedAt, subtasks, link, createdAt, order
    }

    /// Files may be written by hand: only `id` and `title` are required (the list comes from the file).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        listId = try c.decodeIfPresent(UUID.self, forKey: .listId) ?? UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        due = try c.decodeIfPresent(DueDate.self, forKey: .due)
        recurrence = try c.decodeIfPresent(RepeatRule.self, forKey: .recurrence)
        priority = try c.decodeIfPresent(ReminderPriority.self, forKey: .priority) ?? .none
        flagged = try c.decodeIfPresent(Bool.self, forKey: .flagged) ?? false
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        subtasks = try c.decodeIfPresent([Subtask].self, forKey: .subtasks) ?? []
        link = try c.decodeIfPresent(String.self, forKey: .link)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
    }
}

/// `Reminders/<listId>.json`: a list and its reminders.
public struct ReminderListFile: Codable, Equatable, Sendable {
    public var list: ReminderList
    public var reminders: [Reminder]

    public init(list: ReminderList, reminders: [Reminder]) {
        self.list = list
        self.reminders = reminders
    }

    private enum CodingKeys: String, CodingKey { case list, reminders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = try c.decode(ReminderList.self, forKey: .list)
        reminders = try c.decodeIfPresent([Reminder].self, forKey: .reminders) ?? []
    }
}

/// `Reminders/lists.json`: the order of the lists.
public struct ReminderListsIndex: Codable, Equatable, Sendable {
    public var order: [UUID]
    public init(order: [UUID]) { self.order = order }
}

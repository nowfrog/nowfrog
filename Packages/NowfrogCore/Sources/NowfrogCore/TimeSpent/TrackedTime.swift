import Foundation

/// Time measured in the app itself (the Saved video player, the RSS reader): seconds per day and category, from the
/// day the measuring shipped. `Documents/Profile/time-spent.json`, so it is in Files and in the backup.
public struct TrackedTime: Equatable, Sendable {
    /// Shorter sessions (a glance, a mis-tap) are not recorded.
    public static let minimumSession: TimeInterval = 5

    /// `YYYY-MM-DD` → category → seconds.
    public var days: [String: [String: Double]] = [:]

    public init() {}

    /// Adds a session, split at midnight. False (and nothing recorded) when it lasted under `minimumSession`.
    @discardableResult
    public mutating func record(_ category: TimeSpentCategory, from start: Date, to end: Date, calendar: Calendar) -> Bool {
        guard end.timeIntervalSince(start) >= Self.minimumSession else { return false }
        var cursor = start
        while cursor < end {
            let next = CalendarDays.next(calendar.startOfDay(for: cursor), calendar)
            let stop = min(end, next)
            days[TVDates.day(cursor, calendar), default: [:]][category.rawValue, default: 0] += stop.timeIntervalSince(cursor)
            cursor = stop
        }
        return true
    }

    public func seconds(_ category: TimeSpentCategory, day: String) -> Double {
        days[day]?[category.rawValue] ?? 0
    }
}

extension TrackedTime: Codable {
    private enum CodingKeys: String, CodingKey { case version, days }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = (try? c.decodeIfPresent([String: [String: Double]].self, forKey: .days)) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(days, forKey: .days)
    }
}

/// Reads and writes `Documents/Profile/time-spent.json`.
public struct TrackedTimeStore: Sendable {
    public static let fileName = "time-spent"
    public static let relativePath = UserFolder.profile.rawValue + "/" + fileName + ".json"

    private let store: JSONFileStore

    public init(folders: LocalFolders) {
        store = JSONFileStore(directory: folders.url(.profile))
    }

    public var fileURL: URL { store.fileURL(Self.fileName) }

    public func load() throws -> TrackedTime {
        try store.read(TrackedTime.self, name: Self.fileName) ?? TrackedTime()
    }

    public func save(_ t: TrackedTime) throws {
        try store.write(t, name: Self.fileName)
    }
}

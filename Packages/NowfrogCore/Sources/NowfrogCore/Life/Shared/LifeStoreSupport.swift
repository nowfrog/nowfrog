import Foundation

public enum LifeStoreError: Error, Equatable, LocalizedError {
    case notFound
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "That item no longer exists."
        case .invalid(let why): return why
        }
    }
}

/// A file in a section's folder that could not be read. It stays where it is, untouched.
public struct SkippedFile: Equatable, Sendable {
    /// Path relative to the section's folder.
    public let name: String
    public let reason: String

    public init(name: String, reason: String) {
        self.name = name
        self.reason = reason
    }
}

public struct LoadReport: Equatable, Sendable {
    public var loaded: Int
    public var skipped: [SkippedFile]

    public init(loaded: Int, skipped: [SkippedFile]) {
        self.loaded = loaded
        self.skipped = skipped
    }
}

/// A local notification the app should have pending. Pure data; the app hands it to the system.
public struct ScheduledNotification: Equatable, Hashable, Sendable, Identifiable {
    /// Prefixed by section ("reminder.", "subscription.") so each section replaces only its own.
    public let id: String
    public let at: Date
    public let title: String
    public let body: String

    public init(id: String, at: Date, title: String, body: String) {
        self.id = id
        self.at = at
        self.title = title
        self.body = body
    }
}

/// Sends snapshots to every listener; listeners that went away are dropped on the next send.
struct Broadcaster<Value: Sendable> {
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

    mutating func subscribe(initial: Value) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(8))
        continuations[UUID()] = continuation
        continuation.yield(initial)
        return stream
    }

    mutating func send(_ value: Value) {
        for (id, c) in continuations {
            if case .terminated = c.yield(value) { continuations[id] = nil }
        }
    }
}

enum SectionFiles {
    /// The `.json` files directly inside `directory` (not hidden, not folders), sorted by name.
    static func jsonFiles(in directory: URL, excluding: Set<String> = []) -> [URL] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.sorted()
            .filter { $0.lowercased().hasSuffix(".json") && !$0.hasPrefix(".") && !excluding.contains($0) }
            .map { directory.appendingPathComponent($0) }
            .filter { url in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONFileStore.makeEncoder().encode(value).write(to: url, options: .atomic)
    }

    /// Moves a file into `<directory>/.trash/`, never overwriting what is already there.
    static func moveToTrash(_ url: URL, directory: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let trash = directory.appendingPathComponent(".trash", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        var target = trash.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: target.path) {
            let base = url.deletingPathExtension().lastPathComponent
            target = trash.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8)).\(url.pathExtension)")
        }
        try fm.moveItem(at: url, to: target)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let c): return "Not valid JSON (\(c.debugDescription))"
        case DecodingError.keyNotFound(let key, _): return "Missing \"\(key.stringValue)\""
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c):
            return "Unexpected value at \(c.codingPath.map(\.stringValue).joined(separator: "."))"
        default: return String(describing: error)
        }
    }
}

/// Day arithmetic that stays right across daylight-saving changes and in any zone.
enum CalendarDays {
    /// Midnight (or the first instant) of the next day.
    static func next(_ day: Date, _ calendar: Calendar) -> Date {
        // 36 h after the start of a day (23, 24 or 25 h long) always lands inside the next one.
        calendar.startOfDay(for: day.addingTimeInterval(36 * 3600))
    }

    static func previous(_ day: Date, _ calendar: Calendar) -> Date {
        calendar.startOfDay(for: calendar.startOfDay(for: day).addingTimeInterval(-12 * 3600))
    }

    /// Start of the Monday-first week containing `date`, whatever the calendar's first weekday.
    static func startOfWeek(_ date: Date, _ calendar: Calendar) -> Date {
        var day = calendar.startOfDay(for: date)
        // weekday: 1 = Sunday … 7 = Saturday
        let back = (calendar.component(.weekday, from: day) + 5) % 7
        for _ in 0..<back { day = previous(day, calendar) }
        return day
    }
}

extension Int {
    /// Addition that clamps at `Int.max` / `Int.min` instead of trapping.
    func saturatingAdd(_ other: Int) -> Int {
        let (r, o) = addingReportingOverflow(other)
        if !o { return r }
        return other > 0 ? .max : .min
    }
}

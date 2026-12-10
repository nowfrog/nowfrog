import Foundation

/// What happened (design §6b). Open-ended so each section can add its own kinds; unknown kinds read back as they are.
public struct ActivityKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let counted = ActivityKind(rawValue: "counted")
    public static let completed = ActivityKind(rawValue: "completed")
    public static let spent = ActivityKind(rawValue: "spent")
    public static let watched = ActivityKind(rawValue: "watched")
    public static let read = ActivityKind(rawValue: "read")
    public static let played = ActivityKind(rawValue: "played")
    public static let listened = ActivityKind(rawValue: "listened")
    public static let wore = ActivityKind(rawValue: "wore")
    public static let created = ActivityKind(rawValue: "created")
    public static let edited = ActivityKind(rawValue: "edited")
    public static let deleted = ActivityKind(rawValue: "deleted")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// Why an event is in the log without being a user action. Open-ended like `ActivityKind`: unknown values read
/// back as they are (and, not being nil, are not counted either).
public struct ActivityOrigin: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Brought in from elsewhere in bulk: a file import, an inventory built by an importer, history backfilled.
    public static let `import` = ActivityOrigin(rawValue: "import")
    /// Copied from a server on a first sync (the user did it long ago, or somewhere else).
    public static let sync = ActivityOrigin(rawValue: "sync")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// One thing the user did, recorded when it happens, for statistics (streaks, records, year in review).
public struct ActivityEvent: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var section: AppSection
    public var kind: ActivityKind
    /// The item's id inside its section (a counter, a reminder, a subscription…).
    public var itemId: String
    /// The item's name when it happened, so the log reads on its own.
    public var title: String
    public var at: Date
    /// Count, minutes, pages, amount… depending on the kind.
    public var value: Decimal?
    /// Where the event came from when it was not the user doing something now: an import, a first sync, a backfill.
    /// Nil (and absent from the line) for a user action. Marked events stay in the log but are never counted.
    public var origin: ActivityOrigin?

    public init(id: UUID = UUID(), section: AppSection, kind: ActivityKind, itemId: String, title: String,
                at: Date, value: Decimal?, origin: ActivityOrigin? = nil) {
        self.id = id
        self.section = section
        self.kind = kind
        self.itemId = itemId
        self.title = title
        self.at = at
        self.value = value
        self.origin = origin
    }

    /// Something the user did (not an import, a first sync or a backfill).
    public var isUserAction: Bool { origin == nil }
}

/// `activity.jsonl` in a section's folder: one JSON object per line, appended, never rewritten.
public struct ActivityLog: Sendable {
    public static let fileName = "activity.jsonl"
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public var url: URL { directory.appendingPathComponent(Self.fileName) }

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public func append(_ event: ActivityEvent) throws {
        try append([event])
    }

    public func append(_ events: [ActivityEvent]) throws {
        guard !events.isEmpty else { return }
        let encoder = Self.makeEncoder()
        var data = Data()
        for event in events {
            data.append(try encoder.encode(event))
            data.append(0x0A)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        // A file left without its final newline (interrupted write) must not glue two events together.
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if let last = try handle.read(upToCount: 1), last != Data([0x0A]) {
                data.insert(0x0A, at: 0)
            }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: data)
    }

    public struct Contents: Equatable, Sendable {
        public var events: [ActivityEvent]
        /// 1-based numbers of the lines that could not be read (kept in the file, never removed).
        public var skippedLines: [Int]
    }

    public func read() throws -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return Contents(events: [], skippedLines: []) }
        let data = try Data(contentsOf: url)
        let decoder = JSONFileStore.makeDecoder()
        var events: [ActivityEvent] = []
        var skipped: [Int] = []
        for (index, line) in data.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.filter { $0 != 0x0D }
            if trimmed.isEmpty { continue }
            if let e = try? decoder.decode(ActivityEvent.self, from: Data(trimmed)) {
                events.append(e)
            } else {
                skipped.append(index + 1)
            }
        }
        return Contents(events: events, skippedLines: skipped)
    }
}

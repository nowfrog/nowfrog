import Foundation

/// A year's Wrapped as it was shown: the numbers, the pages, the lines and the theme. Saved in
/// `Documents/Wrapped/<year>.json` (in Files and in the backup) the first time the year is opened, saved again on every
/// view until December 31, then frozen: re-watching a past year reads this file and its own theme, never today's data.
public struct WrappedSnapshot: Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var year: Int
    public var themeId: String
    /// When the year was first saved, and last.
    public var firstSavedAt: Date
    public var savedAt: Date
    public var pages: [WrappedPage]
    /// Keyed by `WrappedPage.rawValue`.
    public var lines: [String: WrappedLine]
    public var data: WrappedYear

    public init(version: Int = WrappedSnapshot.currentVersion, year: Int, themeId: String, firstSavedAt: Date, savedAt: Date,
                pages: [WrappedPage], lines: [String: WrappedLine], data: WrappedYear) {
        self.version = version; self.year = year; self.themeId = themeId; self.firstSavedAt = firstSavedAt
        self.savedAt = savedAt; self.pages = pages; self.lines = lines; self.data = data
    }

    /// The pages and lines of `data` in `theme`, saved now.
    public static func make(_ data: WrappedYear, theme: any WrappedTheme, now: Date, firstSavedAt: Date? = nil) -> WrappedSnapshot {
        WrappedSnapshot(year: data.year, themeId: theme.id, firstSavedAt: firstSavedAt ?? now, savedAt: now,
                        pages: WrappedPages.pages(for: data), lines: WrappedPages.lines(for: data, theme: theme), data: data)
    }

    public func line(_ page: WrappedPage) -> WrappedLine? { lines[page.rawValue] }

    /// Something to show.
    public var hasStory: Bool { !pages.isEmpty }
}

extension WrappedSnapshot: Codable {
    private enum CodingKeys: String, CodingKey { case version, year, themeId, firstSavedAt, savedAt, pages, lines, data }

    /// Tolerant: pages this version does not know are left out.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        year = try c.decode(Int.self, forKey: .year)
        themeId = (try? c.decodeIfPresent(String.self, forKey: .themeId)) ?? ""
        savedAt = (try? c.decodeIfPresent(Date.self, forKey: .savedAt)) ?? Date(timeIntervalSince1970: 0)
        firstSavedAt = (try? c.decodeIfPresent(Date.self, forKey: .firstSavedAt)) ?? savedAt
        let raw = ((try? c.decodeIfPresent([String].self, forKey: .pages)) ?? nil) ?? []
        pages = raw.compactMap(WrappedPage.init(rawValue:))
        lines = ((try? c.decodeIfPresent([String: WrappedLine].self, forKey: .lines)) ?? nil) ?? [:]
        data = try c.decode(WrappedYear.self, forKey: .data)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(year, forKey: .year)
        try c.encode(themeId, forKey: .themeId)
        try c.encode(firstSavedAt, forKey: .firstSavedAt)
        try c.encode(savedAt, forKey: .savedAt)
        try c.encode(pages.map(\.rawValue), forKey: .pages)
        try c.encode(lines, forKey: .lines)
        try c.encode(data, forKey: .data)
    }
}

/// When a saved Wrapped may still change.
public enum WrappedSnapshotPolicy {
    /// The year is not over at `now` (in `calendar`): a view computes it again and saves it. From January 1 the
    /// snapshot is frozen.
    public static func isOpen(year: Int, now: Date, calendar: Calendar) -> Bool {
        guard let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return false }
        return now < end
    }
}

/// `Documents/Wrapped/<year>.json`, one file per year.
public struct WrappedSnapshotStore: Sendable {
    public static let folderName = "Wrapped"

    public enum Failure: Error, Equatable, LocalizedError {
        /// There is no Wrapped before `WrappedAvailability.firstYear`.
        case beforeFirstYear

        public var errorDescription: String? { "nowfrog Wrapped starts in \(WrappedAvailability.firstYear)." }
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func fileURL(_ year: Int) -> URL { directory.appendingPathComponent("\(year).json") }

    public static func encode(_ s: WrappedSnapshot) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(s)
    }

    public static func decode(_ data: Data) throws -> WrappedSnapshot {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(WrappedSnapshot.self, from: data)
    }

    /// nil without a file (a file that cannot be read is an error: it is never overwritten by `open` for a past year).
    public func load(_ year: Int) throws -> WrappedSnapshot? {
        let url = fileURL(year)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decode(Data(contentsOf: url))
    }

    public func save(_ s: WrappedSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encode(s).write(to: fileURL(s.year), options: .atomic)
    }

    /// The year's Wrapped to show at `now`: the saved one once the year is over; otherwise (or with nothing saved yet)
    /// `compute` runs and the result is saved (when it has pages), keeping the first save's date and theme. Call it off
    /// the main actor.
    public func open(year: Int, now: Date, calendar: Calendar, compute: () throws -> WrappedYear) throws -> WrappedSnapshot {
        guard WrappedAvailability.isOffered(year) else { throw Failure.beforeFirstYear }
        let existing = try load(year)
        if let existing, !WrappedSnapshotPolicy.isOpen(year: year, now: now, calendar: calendar) {
            return existing
        }
        let theme = existing.flatMap { WrappedThemes.theme(id: $0.themeId) } ?? WrappedThemes.theme(forYear: year)
        var data = try compute()
        data.year = year
        let snapshot = WrappedSnapshot.make(data, theme: theme, now: now, firstSavedAt: existing?.firstSavedAt)
        // an empty year is not frozen: data restored or imported later can still make it
        if snapshot.hasStory { try save(snapshot) }
        return snapshot
    }

    /// The years with a readable snapshot, newest first.
    public func savedYears() -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> Int? in
            guard name.hasSuffix(".json"), let y = Int(name.dropLast(5)), (WrappedAvailability.firstYear...9999).contains(y),
                  (try? load(y)) != nil else { return nil }
            return y
        }
        .sorted(by: >)
    }
}

/// When a Wrapped comes out and which years the archive lists.
public enum WrappedAvailability {
    /// nowfrog's first Wrapped: no year before it is ever listed, offered or made.
    public static let firstYear = 2026

    /// A year the archive (or any year picker) may offer.
    public static func isOffered(_ year: Int) -> Bool { year >= firstYear }

    /// The current year from December 1 (its Wrapped is out); nil the rest of the year.
    public static func currentYear(now: Date, calendar: Calendar) -> Int? {
        let p = calendar.dateComponents([.year, .month], from: now)
        guard p.month == 12, let y = p.year else { return nil }
        return y
    }

    /// The Today card's season: December.
    public static func isTodaySeason(now: Date, calendar: Calendar) -> Bool { currentYear(now: now, calendar: calendar) != nil }

    /// Saved years, past years with data, and the current year once it is out; newest first; never before `firstYear`.
    public static func archiveYears(saved: [Int], withData: [Int], now: Date, calendar: Calendar) -> [Int] {
        let thisYear = calendar.component(.year, from: now)
        let out = currentYear(now: now, calendar: calendar) != nil
        var years = Set(saved)
        for y in withData where y < thisYear || (y == thisYear && out) { years.insert(y) }
        return years.filter(isOffered).sorted(by: >)
    }
}

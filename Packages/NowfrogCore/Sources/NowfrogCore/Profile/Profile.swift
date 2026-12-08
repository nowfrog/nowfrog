import Foundation

public enum Sex: String, Codable, CaseIterable, Sendable { case female, male, unspecified }

/// The owner's profile, asked on first launch. Stored as `Documents/Profile/profile.json` (pretty JSON, ISO-8601 dates),
/// so it is visible in Files and included in the off-phone backup.
public struct Profile: Codable, Equatable, Sendable {
    /// The birth instant. When the time is not known it is 12:00 local time of the birth day.
    public var birth: Date
    public var birthTimeKnown: Bool
    /// The zone the birth date and time were entered in (IANA identifier, e.g. `Europe/Rome`).
    public var timeZoneId: String
    public var sex: Sex?
    /// The life-expectancy questionnaire; nil when skipped.
    public var answers: LongevityAnswers?
    public var createdAt: Date
    public var updatedAt: Date
    /// The owner's name, optional; its initials label the profile button.
    public var name: String?
    /// The profile photo, a JPEG under `Documents/Profile/` (path relative to Documents, see `ProfilePhotoStore`);
    /// nil without a photo. Missing in files written before photos existed.
    public var photo: String?

    public init(birth: Date, birthTimeKnown: Bool, timeZoneId: String, sex: Sex? = nil, answers: LongevityAnswers? = nil,
                createdAt: Date, updatedAt: Date? = nil, name: String? = nil, photo: String? = nil) {
        self.name = name
        self.photo = photo
        self.birth = birth
        self.birthTimeKnown = birthTimeKnown
        self.timeZoneId = timeZoneId
        self.sex = sex
        self.answers = answers
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// The birth instant for a local date and (optional) time; nil time means 12:00.
    public static func birthDate(year: Int, month: Int, day: Int, hour: Int?, minute: Int?, timeZone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let known = hour != nil
        return cal.date(from: DateComponents(year: year, month: month, day: day,
                                             hour: known ? hour : 12, minute: known ? (minute ?? 0) : 0, second: 0))
    }

    /// "AM" for "Andrea Mazza": first letters of the first and last words; nil without a name.
    public var initials: String? { Self.initials(of: name) }

    public static func initials(of name: String?) -> String? {
        let words = (name ?? "").split(whereSeparator: { $0.isWhitespace })
        guard let first = words.first?.first else { return nil }
        let last = words.count > 1 ? words.last?.first.map(String.init) ?? "" : ""
        return (String(first) + last).uppercased()
    }

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneId) ?? TimeZone(secondsFromGMT: 0)! }

    /// Gregorian, in the birth time zone: ages and birthdays are counted there.
    public var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    public func estimate(now: Date) -> LongevityEstimate {
        let age = max(0, now.timeIntervalSince(birth)) / LifeClock.secondsPerYear
        return LongevityEstimate.estimate(sex: sex, answers: answers, currentAge: age)
    }

    public func lifeClock(now: Date) -> LifeClock {
        LifeClock(birth: birth, calendar: calendar, expectedYears: estimate(now: now).years)
    }
}

/// Reads and writes `Documents/Profile/profile.json`.
public struct ProfileStore: Sendable {
    public static let fileName = "profile"
    /// Path relative to Documents, as used by the backup.
    public static let relativePath = UserFolder.profile.rawValue + "/" + fileName + ".json"

    private let store: JSONFileStore
    /// Where the profile lives; the photo store sits in the same folder.
    public let folders: LocalFolders

    public init(folders: LocalFolders) {
        self.folders = folders
        store = JSONFileStore(directory: folders.url(.profile))
    }

    public var fileURL: URL { store.fileURL(Self.fileName) }

    public var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// nil when there is no profile yet. A corrupt file is moved aside by `JSONFileStore` and reported as an error.
    public func load() throws -> Profile? {
        try store.read(Profile.self, name: Self.fileName)
    }

    public func save(_ profile: Profile) throws {
        try store.write(profile, name: Self.fileName)
    }
}

import Foundation

/// How an entry felt, on the seven steps of Apple's State of Mind (very unpleasant … very pleasant).
public enum JournalMood: String, Codable, CaseIterable, Sendable {
    case veryUnpleasant = "very-unpleasant"
    case unpleasant
    case slightlyUnpleasant = "slightly-unpleasant"
    case neutral
    case slightlyPleasant = "slightly-pleasant"
    case pleasant
    case veryPleasant = "very-pleasant"

    /// 1 (very unpleasant) … 7 (very pleasant).
    public var score: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    public var label: String {
        switch self {
        case .veryUnpleasant: return "Very Unpleasant"
        case .unpleasant: return "Unpleasant"
        case .slightlyUnpleasant: return "Slightly Unpleasant"
        case .neutral: return "Neutral"
        case .slightlyPleasant: return "Slightly Pleasant"
        case .pleasant: return "Pleasant"
        case .veryPleasant: return "Very Pleasant"
        }
    }

    public var emoji: String {
        switch self {
        case .veryUnpleasant: return "😣"
        case .unpleasant: return "🙁"
        case .slightlyUnpleasant: return "😕"
        case .neutral: return "😐"
        case .slightlyPleasant: return "🙂"
        case .pleasant: return "😊"
        case .veryPleasant: return "😄"
        }
    }
}

public struct JournalLocation: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var latitude: Double?
    public var longitude: Double?

    public init(name: String, latitude: Double? = nil, longitude: Double? = nil) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The weather when the entry was written (Open-Meteo, WMO weather code).
public struct JournalWeather: Codable, Equatable, Hashable, Sendable {
    public var temperatureC: Double
    public var code: Int

    public init(temperatureC: Double, code: Int) {
        self.temperatureC = temperatureC
        self.code = code
    }

    public var summary: String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51...57: return "Drizzle"
        case 61...67: return "Rain"
        case 71...77: return "Snow"
        case 80...82: return "Showers"
        case 85, 86: return "Snow showers"
        case 95...99: return "Thunderstorm"
        default: return "Weather"
        }
    }

    /// SF Symbol for the code.
    public var symbol: String {
        switch code {
        case 0, 1: return "sun.max"
        case 2: return "cloud.sun"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51...57: return "cloud.drizzle"
        case 61...67, 80...82: return "cloud.rain"
        case 71...77, 85, 86: return "cloud.snow"
        case 95...99: return "cloud.bolt.rain"
        default: return "thermometer.medium"
        }
    }
}

public enum JournalAttachmentKind: String, Codable, CaseIterable, Sendable {
    case photo, video, audio

    /// The front-matter key listing this kind's files.
    var key: String {
        switch self {
        case .photo: return "photos"
        case .video: return "videos"
        case .audio: return "audio"
        }
    }
}

/// A file next to the entry, in the folder named like the entry (`2026-12-09-8f3a0000/photo-1.jpg`).
public struct JournalAttachment: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var kind: JournalAttachmentKind
    public var fileName: String
    public var id: String { fileName }

    public init(kind: JournalAttachmentKind, fileName: String) {
        self.kind = kind
        self.fileName = fileName
    }
}

/// One journal entry. Stored as `Journal/YYYY/MM/<yyyy-MM-dd>-<id8>.md` (front matter + text).
public struct JournalEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// When the entry is about (editable), shown in the timeline and calendar.
    public var date: Date
    public var createdAt: Date
    public var updatedAt: Date
    public var title: String
    public var text: String
    public var mood: JournalMood?
    /// Words describing the mood ("Calm", "Grateful"…), as Apple's State of Mind labels.
    public var feelings: [String]
    public var tags: [String]
    public var bookmarked: Bool
    public var location: JournalLocation?
    public var weather: JournalWeather?
    public var attachments: [JournalAttachment]
    /// The writing prompt the entry answers, when one was used.
    public var prompt: String?

    public init(id: UUID, date: Date, createdAt: Date, updatedAt: Date, title: String, text: String,
                mood: JournalMood? = nil, feelings: [String] = [], tags: [String] = [], bookmarked: Bool = false,
                location: JournalLocation? = nil, weather: JournalWeather? = nil, attachments: [JournalAttachment] = [],
                prompt: String? = nil) {
        self.id = id
        self.date = date
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title
        self.text = text
        self.mood = mood
        self.feelings = feelings
        self.tags = tags
        self.bookmarked = bookmarked
        self.location = location
        self.weather = weather
        self.attachments = attachments
        self.prompt = prompt
    }

    /// Words in the text (runs containing a letter or a digit).
    public var wordCount: Int { JournalEntry.countWords(text) }

    static func countWords(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }

    public func attachments(_ kind: JournalAttachmentKind) -> [JournalAttachment] {
        attachments.filter { $0.kind == kind }
    }
}

/// What the editor hands the store for a new entry.
public struct JournalDraft: Equatable, Sendable {
    public var date: Date
    public var title: String
    public var text: String
    public var mood: JournalMood?
    public var feelings: [String]
    public var tags: [String]
    public var bookmarked: Bool
    public var location: JournalLocation?
    public var weather: JournalWeather?
    public var prompt: String?

    public init(date: Date, title: String = "", text: String = "", mood: JournalMood? = nil, feelings: [String] = [],
                tags: [String] = [], bookmarked: Bool = false, location: JournalLocation? = nil,
                weather: JournalWeather? = nil, prompt: String? = nil) {
        self.date = date
        self.title = title
        self.text = text
        self.mood = mood
        self.feelings = feelings
        self.tags = tags
        self.bookmarked = bookmarked
        self.location = location
        self.weather = weather
        self.prompt = prompt
    }
}

/// The Journal's own preferences (`Journal/settings.json`).
public struct JournalSettings: Codable, Equatable, Sendable {
    /// A daily nudge to write (the notification never contains anything from the Journal).
    public var reminderEnabled: Bool = false
    public var reminderHour: Int = 21
    public var reminderMinute: Int = 0
    /// New entries get the current place (and its weather) when this is on.
    public var addLocation: Bool = true
    public var addWeather: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reminderEnabled = try c.decodeIfPresent(Bool.self, forKey: .reminderEnabled) ?? false
        reminderHour = try c.decodeIfPresent(Int.self, forKey: .reminderHour) ?? 21
        reminderMinute = try c.decodeIfPresent(Int.self, forKey: .reminderMinute) ?? 0
        addLocation = try c.decodeIfPresent(Bool.self, forKey: .addLocation) ?? true
        addWeather = try c.decodeIfPresent(Bool.self, forKey: .addWeather) ?? true
    }
}

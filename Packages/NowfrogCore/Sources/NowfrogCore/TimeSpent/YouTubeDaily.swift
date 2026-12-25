import Foundation

/// YouTube & Shorts watch time per day, as the Worker works it out from the Google Takeout watch history
/// (`GET /youtube/daily?tz=`; the PC script `scripts/youtube_takeout.py` imports each new export). Only daily totals
/// reach the phone, never the list of videos.
///
/// Estimate rule (the Worker's `worker/src/youtube.ts`): every view counts the video's full duration, capped at
/// 60 minutes per view so livestreams don't explode the total; a Short is a /shorts/ link or a video of 60 s or less.
public struct YouTubeDaily: Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var seconds: Double
        public var shorts: Double
        public var normal: Double
        public var views: Int

        public init(seconds: Double, shorts: Double, normal: Double, views: Int) {
            self.seconds = seconds
            self.shorts = shorts
            self.normal = normal
            self.views = views
        }

        private enum CodingKeys: String, CodingKey { case seconds, shorts, normal, views }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            seconds = (try? c.decodeIfPresent(Double.self, forKey: .seconds)) ?? 0
            shorts = (try? c.decodeIfPresent(Double.self, forKey: .shorts)) ?? 0
            normal = (try? c.decodeIfPresent(Double.self, forKey: .normal)) ?? max(0, seconds - shorts)
            views = (try? c.decodeIfPresent(Int.self, forKey: .views)) ?? 0
        }
    }

    /// The time zone the days are in.
    public var tz: String?
    /// When the history or the durations last changed on the Worker (ISO 8601).
    public var updatedAt: String?
    /// Distinct videos and views imported.
    public var videos: Int
    public var views: Int
    /// Videos whose duration the Worker is still looking up (counted as 0 until then).
    public var pending: Int
    /// The per-view cap of the estimate.
    public var capMinutes: Double
    /// `YYYY-MM-DD` → the day's totals.
    public var days: [String: Day]

    public init(tz: String? = nil, updatedAt: String? = nil, videos: Int = 0, views: Int = 0, pending: Int = 0,
                capMinutes: Double = 60, days: [String: Day] = [:]) {
        self.tz = tz
        self.updatedAt = updatedAt
        self.videos = videos
        self.views = views
        self.pending = pending
        self.capMinutes = capMinutes
        self.days = days
    }

    public var totalSeconds: Double { days.values.reduce(0) { $0 + $1.seconds } }
    public var shortsSeconds: Double { days.values.reduce(0) { $0 + $1.shorts } }
}

extension YouTubeDaily: Codable {
    private enum CodingKeys: String, CodingKey { case version, tz, updatedAt, videos, views, pending, capMinutes, days }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tz = try? c.decodeIfPresent(String.self, forKey: .tz)
        updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
        videos = (try? c.decodeIfPresent(Int.self, forKey: .videos)) ?? 0
        views = (try? c.decodeIfPresent(Int.self, forKey: .views)) ?? 0
        pending = (try? c.decodeIfPresent(Int.self, forKey: .pending)) ?? 0
        capMinutes = (try? c.decodeIfPresent(Double.self, forKey: .capMinutes)) ?? 60
        days = (try? c.decodeIfPresent([String: Day].self, forKey: .days)) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encodeIfPresent(tz, forKey: .tz)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encode(videos, forKey: .videos)
        try c.encode(views, forKey: .views)
        try c.encode(pending, forKey: .pending)
        try c.encode(capMinutes, forKey: .capMinutes)
        try c.encode(days, forKey: .days)
    }
}

/// Reads and writes `Documents/Profile/youtube-watch-time.json` (in Files and in the backup).
public struct YouTubeDailyStore: Sendable {
    public static let fileName = "youtube-watch-time"
    public static let relativePath = UserFolder.profile.rawValue + "/" + fileName + ".json"

    private let store: JSONFileStore

    public init(folders: LocalFolders) {
        store = JSONFileStore(directory: folders.url(.profile))
    }

    public var fileURL: URL { store.fileURL(Self.fileName) }

    public func load() throws -> YouTubeDaily? {
        try store.read(YouTubeDaily.self, name: Self.fileName)
    }

    public func save(_ d: YouTubeDaily) throws {
        try store.write(d, name: Self.fileName)
    }
}

/// The Worker's read endpoint for the phone.
public enum YouTubeDailyClient {
    public static func fetch(_ api: APIClient, timeZone: TimeZone) async throws -> YouTubeDaily {
        try await api.get("youtube/daily", query: ["tz": timeZone.identifier])
    }
}

extension TimeSpentSources {
    /// The Worker's daily totals as YouTube & Shorts minutes (days that do not parse are left out).
    public static func youtube(_ d: YouTubeDaily, calendar: Calendar) -> [TimeSpentEntry] {
        d.days.compactMap { key, day -> TimeSpentEntry? in
            guard day.seconds > 0, let start = TVDates.startOfDay(key, calendar) else { return nil }
            return TimeSpentEntry(category: .videos, day: start, minutes: day.seconds / 60)
        }
        .sorted { ($0.day ?? .distantPast) < ($1.day ?? .distantPast) }
    }
}

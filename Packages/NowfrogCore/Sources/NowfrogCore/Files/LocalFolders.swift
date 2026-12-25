import Foundation

/// The user-visible folders inside the app's Documents directory (shown in the Files app).
public enum UserFolder: String, CaseIterable, Sendable {
    case voiceMemos = "Voice Memos"
    case journal = "Journal"
    case wardrobeItems = "Wardrobe/Items"
    case wardrobeLooks = "Wardrobe/Looks"
    case reminders = "Reminders"
    case calendar = "Calendar"
    case finance = "Finance"
    case subscriptions = "Subscriptions"
    case counters = "Counters"
    case rss = "RSS"
    case presence = "Presence"
    case exports = "Exports"
    case profile = "Profile"
    case music = "Music"
    /// Books activity log (`activity.jsonl`); the library itself lives on the BookFrog server.
    case books = "Books"
    /// The Movies section's activity log (its films live on the NowMovies server).
    case movies = "Movies"
    /// Games (HalfFrog): the activity log; the games themselves live on the HalfFrog server.
    case games = "Games"
    /// The Shop activity log (FrogShop itself lives on its server).
    case shop = "Shop"
    case tvShows = "TV Shows"
    /// The Queue section's activity log (the posts themselves live on BufferBuddy).
    case social = "Social"
    /// ExploreIT: the activity log; the photos live on the ExploreIT Worker (mirrored in Application Support).
    case exploreit = "ExploreIT"
    /// SmileAI: the activity log; the gallery and Shorts live on the SmileAI cloud.
    case smileai = "SmileAI"
    /// Notes: one Markdown file per note, folders as folders, pictures and files in `_Attachments/<note id>/`.
    case notes = "Notes"
    /// Saved: links, pages and media kept on the phone (one folder per item, all in the backup).
    case saved = "Saved"
    /// nowfrog Wrapped: one frozen snapshot per year (`<year>.json`), re-watched exactly as it was.
    case wrapped = "Wrapped"
    /// Life › Inventory: `inventory.json` and `Photos/`.
    case inventory = "Inventory"
}

/// Where nowfrog keeps files: user data in Documents, internal state in Application Support.
public struct LocalFolders: Sendable {
    public let documents: URL
    public let support: URL

    public init(documents: URL, support: URL) {
        self.documents = documents
        self.support = support
    }

    public func url(_ folder: UserFolder) -> URL {
        folder.rawValue.split(separator: "/").reduce(documents) {
            $0.appendingPathComponent(String($1), isDirectory: true)
        }
    }

    /// Internal state (mirrors, queue, connection status): never visible to the user.
    public var stateDirectory: URL { support.appendingPathComponent("nowfrog", isDirectory: true) }

    public func ensureCreated() throws {
        let fm = FileManager.default
        for folder in UserFolder.allCases {
            try fm.createDirectory(at: url(folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    }

    /// `<folder>/YYYY/MM` for the date as seen in the calendar's time zone.
    public func datedURL(_ folder: UserFolder, date: Date, calendar: Calendar) -> URL {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return url(folder)
            .appendingPathComponent(String(format: "%04d", parts.year ?? 0), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", parts.month ?? 0), isDirectory: true)
    }
}

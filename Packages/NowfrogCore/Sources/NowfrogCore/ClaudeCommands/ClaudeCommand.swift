import Foundation

/// A change Claude asked for in a phone-only section, queued by the nowfrog Worker in `commands/inbox.json`
/// (contract: worker/MCP-COVERAGE.md, "Phone command inbox"). `type` is "<section>.<action>".
public struct ClaudeCommand: Codable, Equatable, Sendable, Identifiable {
    /// Random UUID from the Worker: the idempotency key acknowledged back.
    public var id: String
    public var type: String
    public var args: JSONValue
    /// One readable line, shown to Claude by `command_status`.
    public var summary: String
    /// ISO-8601 as the Worker wrote it (with milliseconds); kept as text.
    public var addedAt: String

    public init(id: String, type: String, args: JSONValue = .object([:]), summary: String = "", addedAt: String = "") {
        self.id = id
        self.type = type
        self.args = args
        self.summary = summary
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey { case id, type, args, summary, addedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? ""
        args = (try? c.decodeIfPresent(JSONValue.self, forKey: .args)) ?? .object([:])
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        addedAt = (try? c.decodeIfPresent(String.self, forKey: .addedAt)) ?? ""
    }

    /// The part before the first dot ("reminders"), as written.
    public var section: String {
        String(type.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }
}

/// `GET /commands/inbox`. An entry without a string `id` cannot be acknowledged and is skipped; one without a usable
/// `type` keeps its id (and is rejected as unknown), so a malformed command never blocks the inbox.
public struct ClaudeCommandInbox: Decodable, Sendable {
    public var commands: [ClaudeCommand]

    public init(commands: [ClaudeCommand]) {
        self.commands = commands
    }

    private enum CodingKeys: String, CodingKey { case commands }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent([JSONValue].self, forKey: .commands) ?? []
        commands = raw.compactMap { value in
            guard case .object(let o) = value, case .string(let id)? = o["id"] else { return nil }
            func text(_ key: String) -> String {
                if case .string(let s)? = o[key] { return s }
                return ""
            }
            return ClaudeCommand(id: id, type: text("type"), args: o["args"] ?? .object([:]), summary: text("summary"),
                                 addedAt: text("addedAt"))
        }
    }
}

public enum ClaudeCommandStatus: String, Codable, Sendable, CaseIterable {
    case applied, failed, rejected
}

/// What the app reports for one command (`POST /commands/ack`).
public struct ClaudeCommandResult: Codable, Equatable, Sendable {
    public var id: String
    public var status: ClaudeCommandStatus
    /// Why it failed or was rejected, or a short note ("next occurrence 2026-12-11"); omitted when nil.
    public var message: String?

    public init(id: String, status: ClaudeCommandStatus, message: String? = nil) {
        self.id = id
        self.status = status
        self.message = message
    }
}

/// A result as the Worker keeps it (`GET /commands/results`, newest first).
public struct ClaudeCommandRecord: Decodable, Equatable, Sendable, Identifiable {
    public var id: String
    public var type: String
    public var summary: String
    public var status: ClaudeCommandStatus
    public var message: String?
    public var at: String

    private enum CodingKeys: String, CodingKey { case id, type, summary, status, message, at }

    public init(id: String, type: String, summary: String, status: ClaudeCommandStatus, message: String?, at: String) {
        self.id = id
        self.type = type
        self.summary = summary
        self.status = status
        self.message = message
        self.at = at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        status = try c.decode(ClaudeCommandStatus.self, forKey: .status)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        at = try c.decodeIfPresent(String.self, forKey: .at) ?? ""
    }
}

/// What one pull or batch did.
public struct ClaudeCommandPullReport: Equatable, Sendable {
    /// One per command, in order (replays carry their stored result).
    public var results: [ClaudeCommandResult]
    /// Commands applied now (replays not counted).
    public var applied: Int
    /// The sections (type prefixes) of the commands applied now.
    public var sections: Set<String>

    public init(results: [ClaudeCommandResult] = [], applied: Int = 0, sections: Set<String> = []) {
        self.results = results
        self.applied = applied
        self.sections = sections
    }
}

/// The stores the commands go through: the same ones the screens use. A section left nil has no command types.
public struct ClaudeCommandStores: Sendable {
    public var reminders: ReminderStore?
    public var calendar: CalendarStore?
    public var counters: CounterStore?
    public var subscriptions: SubscriptionStore?
    public var finance: FinanceStore?
    public var notes: NotesStore?
    /// The Notes editor's picture pipeline (the app); without it `notes.add_image` fails with a reason.
    public var noteImages: (any NoteImagePreparing)?
    public var voiceMemos: VoiceMemoStore?
    public var wardrobe: WardrobeStore?
    /// New Item's photo pipeline (the app; Vision lifts the subject); without it photos Claude sent fail with a reason.
    public var wardrobePhotos: (any WardrobePhotoPreparing)?
    /// Life › Inventory's objects (Documents/Inventory).
    public var inventory: PossessionStore?
    /// New Object's photo pipeline (the app; Vision lifts the subject); without it photos Claude sent fail with a reason.
    public var inventoryPhotos: (any PossessionPhotoPreparing)?
    public var rss: RSSStore?
    public var saved: SavedStore?
    public var photos: PhotoLibraryStore?
    /// Sends Photos originals to ExploreIT / SmileAI / Social (the app); without it `photos.send` fails with a reason.
    public var photoSender: (any PhotoSending)?
    /// Moves photos to the Google Drive trash and hides them (the app); without it `photos.delete` fails with a reason.
    public var photoDeleter: (any PhotoDeleting)?
    /// Keeps Photos originals in Library › Saved (the app); without it `photos.send` to "saved" fails with a reason.
    public var photoSaver: (any PhotoSaving)?
    /// Date, location, rotation and Revert of photos (the app); without it the `photos.*` edit commands fail with a reason.
    public var photoEditor: (any PhotoEditing)?
    public var games: GamesStore?
    /// Brings the HalfFrog library up to date (the app): tried once when a command names a game this phone lacks.
    public var gamesRefresh: (@Sendable () async -> Void)?
    /// Music (Spotifrog): the library, YouTube Music search and downloads (the app; it opens Music when needed).
    public var music: (any MusicCommanding)?

    public init(reminders: ReminderStore? = nil, calendar: CalendarStore? = nil, counters: CounterStore? = nil,
                subscriptions: SubscriptionStore? = nil, finance: FinanceStore? = nil, notes: NotesStore? = nil,
                voiceMemos: VoiceMemoStore? = nil, wardrobe: WardrobeStore? = nil, rss: RSSStore? = nil,
                saved: SavedStore? = nil, photos: PhotoLibraryStore? = nil, photoSender: (any PhotoSending)? = nil,
                photoDeleter: (any PhotoDeleting)? = nil, photoSaver: (any PhotoSaving)? = nil,
                photoEditor: (any PhotoEditing)? = nil, games: GamesStore? = nil,
                gamesRefresh: (@Sendable () async -> Void)? = nil, music: (any MusicCommanding)? = nil,
                wardrobePhotos: (any WardrobePhotoPreparing)? = nil, noteImages: (any NoteImagePreparing)? = nil,
                inventory: PossessionStore? = nil, inventoryPhotos: (any PossessionPhotoPreparing)? = nil) {
        self.reminders = reminders
        self.calendar = calendar
        self.counters = counters
        self.subscriptions = subscriptions
        self.finance = finance
        self.notes = notes
        self.noteImages = noteImages
        self.voiceMemos = voiceMemos
        self.wardrobe = wardrobe
        self.wardrobePhotos = wardrobePhotos
        self.inventory = inventory
        self.inventoryPhotos = inventoryPhotos
        self.rss = rss
        self.saved = saved
        self.photos = photos
        self.photoSender = photoSender
        self.photoDeleter = photoDeleter
        self.photoSaver = photoSaver
        self.photoEditor = photoEditor
        self.games = games
        self.gamesRefresh = gamesRefresh
        self.music = music
    }
}

/// A command that cannot be applied as asked (target gone, locked note, bad arguments): reported as `failed`.
public enum ClaudeCommandError: Error, Equatable, LocalizedError {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let why): return why
        }
    }

    static func missing(_ what: String) -> ClaudeCommandError { .failed("\(what) not found") }
    static func badArgument(_ why: String) -> ClaudeCommandError { .failed("Bad arguments: \(why)") }
}

/// Applies one command's `args`; returns an optional note for the result. Throws to fail the command.
public typealias ClaudeCommandHandler = @Sendable (JSONValue, ClaudeCommandContext) async throws -> String?

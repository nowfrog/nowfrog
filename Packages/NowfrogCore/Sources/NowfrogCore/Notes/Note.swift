import Foundation

/// One note as the lists see it (its text stays in the store; `NotesStore.document(_:)`).
public struct Note: Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// The first line with text ("" for a note with none: shown as "New Note").
    public var title: String
    /// The next line with text.
    public var preview: String
    /// nil = no folder (the "Notes" folder).
    public var folder: String?
    public var createdAt: Date
    public var modifiedAt: Date
    public var pinned: Bool
    /// Behind Face ID: its text never reaches search, Spotlight, Today, Siri or Claude.
    public var locked: Bool
    /// Set while in Recently Deleted.
    public var deletedAt: Date?
    /// The file's name without `.md`.
    public var fileBase: String
    public var attachmentCount: Int
    public var hasChecklist: Bool

    public init(id: UUID, title: String, preview: String, folder: String?, createdAt: Date, modifiedAt: Date, pinned: Bool,
                locked: Bool, deletedAt: Date?, fileBase: String, attachmentCount: Int, hasChecklist: Bool) {
        self.id = id
        self.title = title
        self.preview = preview
        self.folder = folder
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.pinned = pinned
        self.locked = locked
        self.deletedAt = deletedAt
        self.fileBase = fileBase
        self.attachmentCount = attachmentCount
        self.hasChecklist = hasChecklist
    }

    public static let untitled = "New Note"
    /// What every surface outside the unlocked note shows instead of a locked note's title.
    public static let lockedTitle = "Locked note"

    public var displayTitle: String { title.isEmpty ? Self.untitled : title }

    /// The title anything outside the Notes list may show (search, Today, Siri, Claude, the activity log).
    public var publicTitle: String { locked ? Self.lockedTitle : displayTitle }
}

/// What the Notes screens show, sent after every change.
public struct NotesSnapshot: Equatable, Sendable {
    /// Not deleted, most recently edited first.
    public var notes: [Note]
    /// Recently Deleted, most recently deleted first.
    public var deleted: [Note]
    public var folders: [String]
    /// Each unlocked note's text, for the list's search. Locked notes are not in it.
    public var texts: [UUID: String]

    public init(notes: [Note] = [], deleted: [Note] = [], folders: [String] = [], texts: [UUID: String] = [:]) {
        self.notes = notes
        self.deleted = deleted
        self.folders = folders
        self.texts = texts
    }

    public func note(_ id: UUID) -> Note? {
        notes.first { $0.id == id } ?? deleted.first { $0.id == id }
    }
}

public enum NotesSort: String, Codable, CaseIterable, Sendable {
    case modified, created, title

    public var label: String {
        switch self {
        case .modified: return "Date Edited"
        case .created: return "Date Created"
        case .title: return "Title"
        }
    }
}

/// `Documents/Notes/settings.json`.
public struct NotesSettings: Codable, Equatable, Sendable {
    public var sort: NotesSort
    /// Today / Yesterday / Previous 7 Days… headers when sorted by a date.
    public var groupByDate: Bool
    /// Recently Deleted keeps notes this many days.
    public var keepDeletedDays: Int

    public init(sort: NotesSort = .modified, groupByDate: Bool = true, keepDeletedDays: Int = 30) {
        self.sort = sort
        self.groupByDate = groupByDate
        self.keepDeletedDays = keepDeletedDays
    }

    private enum CodingKeys: String, CodingKey { case sort, groupByDate, keepDeletedDays }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sort = (try? c.decodeIfPresent(NotesSort.self, forKey: .sort)) ?? .modified
        groupByDate = (try? c.decodeIfPresent(Bool.self, forKey: .groupByDate)) ?? true
        keepDeletedDays = (try? c.decodeIfPresent(Int.self, forKey: .keepDeletedDays)) ?? 30
    }
}

/// Notes Claude created or added to through the connector, waiting on the Worker (`GET notes/inbox`) until the
/// app applies them and acknowledges their ids (`POST notes/inbox/ack`).
public struct NotesInbox: Codable, Equatable, Sendable {
    public var ops: [NotesInboxOp]

    public init(ops: [NotesInboxOp]) { self.ops = ops }
}

public struct NotesInboxOp: Codable, Equatable, Sendable {
    public var id: String
    /// "create" or "append".
    public var op: String
    public var title: String?
    /// Markdown.
    public var text: String?
    public var folder: String?
    /// The note to append to.
    public var noteId: String?
    /// Its file, relative to `Documents/Notes` ("Ideas/Plan.md"): for a note the backup had no id for yet.
    public var path: String?
    public var addedAt: String?

    public init(id: String, op: String, title: String?, text: String?, folder: String?, noteId: String?, path: String? = nil,
                addedAt: String? = nil) {
        self.path = path
        self.id = id
        self.op = op
        self.title = title
        self.text = text
        self.folder = folder
        self.noteId = noteId
        self.addedAt = addedAt
    }
}

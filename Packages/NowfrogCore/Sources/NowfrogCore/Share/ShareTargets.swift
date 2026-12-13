import Foundation

/// What a shared file becomes inside the item it goes to.
public enum ShareTargetRole: String, Codable, Sendable, CaseIterable {
    /// A game's save file (HalfFrog keeps one per game: a new one replaces it).
    case save
    /// A game's, film's or show's screenshot.
    case screenshot
    /// A game's or book's cover.
    case cover
    /// A Shop item's photo (added) or a Wardrobe item's photo (replaced).
    case photo
    /// A note's attachment.
    case attachment

    public var title: String {
        switch self {
        case .save: return "Save"
        case .screenshot: return "Screenshot"
        case .cover: return "Cover"
        case .photo: return "Photo"
        case .attachment: return "Attachment"
        }
    }
}

/// The item a shared file goes into: one picked from the library (`id`), or a new one named `title` (`id` nil).
public struct ShareTarget: Codable, Equatable, Sendable {
    public var id: String?
    public var title: String
    public var role: ShareTargetRole
    /// The owner already agreed to replace what is there (a game's save): the app does not ask again.
    public var replaceConfirmed: Bool

    public init(id: String?, title: String, role: ShareTargetRole, replaceConfirmed: Bool = false) {
        self.id = id
        self.title = title
        self.role = role
        self.replaceConfirmed = replaceConfirmed
    }

    public static func existing(_ entry: ShareCatalog.Entry, role: ShareTargetRole, replaceConfirmed: Bool = false) -> ShareTarget {
        ShareTarget(id: entry.id, title: entry.title, role: role, replaceConfirmed: replaceConfirmed)
    }

    /// nil for a blank name.
    public static func new(_ title: String, role: ShareTargetRole) -> ShareTarget? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return ShareTarget(id: nil, title: String(t.prefix(200)), role: role)
    }

    public var isNew: Bool { id == nil }
}

/// How a destination asks for the item a file goes into.
public struct ShareTargetSpec: Equatable, Sendable {
    /// What the file can become, the default first.
    public var roles: [ShareTargetRole]
    /// Send waits until an item is picked (otherwise nothing picked has a meaning, see `whenNone`).
    public var required: Bool
    /// "New game…": a new item named in the sheet.
    public var allowsNew: Bool
    /// "game", "note"…
    public var noun: String
    /// What happens with nothing picked (only when not required): "A new note named after the file".
    public var whenNone: String?

    public var newTitle: String { "New \(noun)…" }
}

/// Which destinations ask for an item, and whether a pick is complete.
public enum ShareTargets {
    public static func spec(_ d: ShareDestination, kind: ShareItemKind) -> ShareTargetSpec? {
        guard kind != .url && kind != .text else { return nil }
        let image = kind == .image
        switch d {
        case .games:
            return ShareTargetSpec(roles: image ? [.screenshot, .cover] : [.save], required: true, allowsNew: true, noun: "game")
        case .notes:
            return ShareTargetSpec(roles: [.attachment], required: false, allowsNew: true, noun: "note",
                                   whenNone: "A new note named after the file")
        case .wardrobe:
            guard image else { return nil }
            return ShareTargetSpec(roles: [.photo], required: false, allowsNew: false, noun: "item",
                                   whenNone: "A new item (like Add from Photos)")
        case .shop:
            guard image else { return nil }
            return ShareTargetSpec(roles: [.photo], required: true, allowsNew: true, noun: "item")
        case .books:
            guard image else { return nil }
            return ShareTargetSpec(roles: [.cover], required: true, allowsNew: true, noun: "book")
        case .movies:
            guard image else { return nil }
            return ShareTargetSpec(roles: [.screenshot], required: true, allowsNew: false, noun: "film")
        case .tvShows:
            guard image else { return nil }
            return ShareTargetSpec(roles: [.screenshot], required: true, allowsNew: false, noun: "show")
        default:
            return nil
        }
    }

    /// The pick as the destination can take it: a role it offers, a new item only where allowed. nil when not usable.
    public static func validated(_ target: ShareTarget?, for d: ShareDestination, kind: ShareItemKind) -> ShareTarget? {
        guard let target, let spec = spec(d, kind: kind), spec.roles.contains(target.role) else { return nil }
        if target.isNew && (!spec.allowsNew || target.title.trimmingCharacters(in: .whitespaces).isEmpty) { return nil }
        return target
    }

    /// The item can be sent: the destination needs no item, or the pick fits.
    public static func isReady(_ d: ShareDestination, kind: ShareItemKind, target: ShareTarget?) -> Bool {
        guard let spec = spec(d, kind: kind) else { return true }
        if validated(target, for: d, kind: kind) != nil { return true }
        return target == nil && !spec.required
    }

    /// Picking this item replaces something the owner should agree to first (a game's save).
    public static func needsReplaceConfirmation(_ target: ShareTarget, entry: ShareCatalog.Entry?) -> Bool {
        target.role == .save && !target.isNew && !target.replaceConfirmed && (entry?.hasFile ?? false)
    }
}

/// The library items the share sheet can put a file into, by destination. The app writes it into the App Group
/// (`ShareCatalog.json`) when it goes to the background; the share extension only reads it. Locked notes are never
/// in it, and there is no Journal list (the Journal takes nothing from outside).
public struct ShareCatalog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        /// A second line ("PS2", "Shirts", the folder).
        public var detail: String?
        /// It already has the file a pick would replace (a game's save).
        public var hasFile: Bool

        public init(id: String, title: String, detail: String? = nil, hasFile: Bool = false) {
            self.id = id
            self.title = title
            self.detail = detail?.isEmpty == true ? nil : detail
            self.hasFile = hasFile
        }
    }

    public static let fileName = "ShareCatalog.json"
    /// Enough for any library; the picker searches.
    public static let maxPerList = 5000

    public var updatedAt: Date
    var lists: [String: [Entry]]

    public init(updatedAt: Date = Date(), lists: [ShareDestination: [Entry]] = [:]) {
        self.updatedAt = updatedAt
        self.lists = [:]
        for (d, e) in lists { set(d, e) }
    }

    public func entries(_ d: ShareDestination) -> [Entry] { lists[d.rawValue] ?? [] }

    public mutating func set(_ d: ShareDestination, _ entries: [Entry]) {
        lists[d.rawValue] = Array(entries.prefix(Self.maxPerList))
    }

    public func entry(_ d: ShareDestination, id: String) -> Entry? { entries(d).first { $0.id == id } }

    /// Case- and accent-insensitive: every word of the query in the title or the detail. Empty query: all of them.
    public static func search(_ entries: [Entry], _ query: String) -> [Entry] {
        let words = fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { e in
            let hay = fold(e.title + " " + (e.detail ?? ""))
            return words.allSatisfy { hay.contains($0) }
        }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    // MARK: File

    public static func load(from directory: URL) -> ShareCatalog? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return nil }
        return try? JSONFileStore.makeDecoder().decode(ShareCatalog.self, from: data)
    }

    public func write(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONFileStore.makeEncoder().encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

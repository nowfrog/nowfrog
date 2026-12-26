import Foundation

// The widgets' pictures (`Widgets/Images/*.jpg` in the App Group) outlive the files that name them. A widget draws
// its pictures when WidgetKit renders an entry, which can be days after the timeline was made (timelines cover a
// week), from a timeline WidgetKit did not reload (the daily budget), or from the widget's own copy of an older file
// (`WidgetFallback`). So a picture is never removed when a new snapshot or sidecar stops naming it: only once no
// file the app wrote has named it for `WidgetPictureLedger.grace` (longer than any timeline), at most once a day.
// Names come from the picture's source (`WidgetImages.name`): another picture always gets another name, and a file is
// only ever written when its name is missing, never rewritten in place.

/// When each picture was last named by a file the app wrote (`Widgets/pictures.json`).
public struct WidgetPictureLedger: Codable, Equatable, Sendable {
    public static let fileName = "pictures.json"
    /// Longer than a timeline (7 days) plus a day: a picture any live entry can still draw is never removed.
    public static let grace: TimeInterval = 8 * 86_400
    /// Pruning runs at most this often.
    public static let pruneInterval: TimeInterval = 86_400

    /// Picture name → the last time a written snapshot or sidecar named it.
    public var lastUsed: [String: Date]
    public var lastPrune: Date?

    public init(lastUsed: [String: Date] = [:], lastPrune: Date? = nil) {
        self.lastUsed = lastUsed
        self.lastPrune = lastPrune
    }

    /// The names a file written at `now` uses.
    public mutating func touch(_ names: Set<String>, at now: Date) {
        for n in names where (lastUsed[n] ?? .distantPast) < now { lastUsed[n] = now }
    }

    /// Pictures on disk the ledger does not know (written by an older build, or the ledger was lost) start their grace
    /// period now, so they are kept as long as if they had just been used.
    public mutating func adopt(existing: [String], at now: Date) {
        for n in existing where n.hasSuffix(".jpg") && lastUsed[n] == nil { lastUsed[n] = now }
    }

    public func shouldPrune(now: Date) -> Bool {
        guard let last = lastPrune else { return true }
        return now.timeIntervalSince(last) >= Self.pruneInterval || now < last
    }

    /// The pictures to remove at `now`: on disk, not named by the files being written (`referenced`), and not named by
    /// any file for `grace`. Unknown files are never in it (adopt them first).
    public func prunable(existing: [String], referenced: Set<String>, now: Date) -> [String] {
        existing.filter { name in
            guard name.hasSuffix(".jpg"), !referenced.contains(name), let used = lastUsed[name] else { return false }
            return now.timeIntervalSince(used) > Self.grace
        }.sorted()
    }

    /// Forgets the names no longer on disk (after a prune), and records it.
    public mutating func pruned(remaining existing: [String], at now: Date) {
        let onDisk = Set(existing)
        lastUsed = lastUsed.filter { onDisk.contains($0.key) }
        lastPrune = now
    }

    public static func decode(_ data: Data) -> WidgetPictureLedger? {
        try? WidgetSnapshot.decoder().decode(WidgetPictureLedger.self, from: data)
    }

    public func encoded() throws -> Data {
        try WidgetSnapshot.encoder().encode(self)
    }
}

// MARK: - File protection

/// The protection every file the app and the widgets share gets, set explicitly (never the container's default, which
/// a provisioning profile can make "complete": unreadable 10 seconds after the phone locks, exactly when WidgetKit
/// renders most entries). Never less than "until the first unlock".
public enum WidgetFileProtection {
    /// The snapshot, the sidecar, the ledger, the log, the queues: readable once the phone was unlocked after a
    /// restart, locked or not.
    public static var data: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    /// The pictures: the same class. Book covers and game pictures can be the user's own photos, so they are never
    /// unprotected; a widget only needs them while the phone is locked after its first unlock.
    public static var pictures: Data.WritingOptions { data }

    /// A file the publisher moves to "until the first unlock" (`FileProtectionType.completeUntilFirstUserAuthentication`):
    /// one a widget can't read while the phone is locked ("complete", "complete unless open"), and one left
    /// unprotected ("none") or with no class at all (nil). Only a file already "until the first unlock" stays.
    public static func needsUpgrade(_ protection: String?) -> Bool {
        protection != FileProtectionType.completeUntilFirstUserAuthentication.rawValue
    }

    /// A protection class a widget can't read while the phone is locked.
    public static func locksWithThePhone(_ protection: String?) -> Bool {
        guard let protection else { return false }
        return protection == FileProtectionType.complete.rawValue || protection == FileProtectionType.completeUnlessOpen.rawValue
    }
}

// MARK: - Carrying covers over

/// The sections the widgets' cover lists come from.
public enum WidgetCoverSection: String, CaseIterable, Sendable {
    case tv, movies, books, games, music

    public static func of(_ kind: WidgetItem.Kind) -> WidgetCoverSection {
        switch kind {
        case .episode: return .tv
        case .movie: return .movies
        case .book: return .books
        case .game: return .games
        case .track, .playlist: return .music
        }
    }
}

/// What a snapshot or sidecar built before a section has read its files keeps from the file before it: a cover list
/// that came out empty while its own section has not finished loading in this process keeps what it had, so a
/// half-loaded app never takes every widget's covers away at once. Once the section has loaded (`loaded`), an empty
/// list is the truth: a deleted game, film or book goes from the widgets. Only the cover lists: reminders, events and
/// counters always take the new value.
public enum WidgetCarryOver {
    public struct Result<Value: Sendable>: Sendable {
        public var value: Value
        /// The fields kept from the previous file (for the diagnostics log).
        public var kept: [String]
    }

    public static func snapshot(_ new: WidgetSnapshot, previous: WidgetSnapshot?,
                                loaded: Set<WidgetCoverSection>) -> Result<WidgetSnapshot> {
        guard let previous, loaded != Set(WidgetCoverSection.allCases) else { return Result(value: new, kept: []) }
        var out = new
        var kept: [String] = []
        func keep(_ name: String, _ section: WidgetCoverSection, _ path: WritableKeyPath<WidgetSnapshot, [WidgetItem]>) {
            if !loaded.contains(section), out[keyPath: path].isEmpty, !previous[keyPath: path].isEmpty {
                out[keyPath: path] = previous[keyPath: path]
                kept.append(name)
            }
        }
        keep("tv", .tv, \.tv)
        keep("upcomingTV", .tv, \.upcomingTV)
        keep("books", .books, \.books)
        keep("games", .games, \.games)
        if !loaded.contains(.movies), out.movie == nil, let m = previous.movie {
            out.movie = m
            kept.append("movie")
        }
        if !loaded.contains(.music), out.music == nil, let m = previous.music {
            out.music = m
            kept.append("music")
        }
        // what is kept goes through the privacy filter again, like everything written
        return Result(value: kept.isEmpty ? out : WidgetPrivacy.sanitized(out), kept: kept)
    }

    public static func sidecar(_ new: WidgetSidecar, previous: WidgetSidecar?,
                               loaded: Set<WidgetCoverSection>) -> Result<WidgetSidecar> {
        guard let previous, loaded != Set(WidgetCoverSection.allCases) else { return Result(value: new, kept: []) }
        var out = new
        var kept: [String] = []
        // the backlog mixes games and films: only the items of a section still loading are kept
        if out.backlog.isEmpty {
            let items = previous.backlog.filter { !loaded.contains(.of($0.kind)) }
            if !items.isEmpty {
                out.backlog = items
                kept.append("backlog")
            }
        }
        if !loaded.contains(.books), out.shelf.isEmpty, !previous.shelf.isEmpty {
            out.shelf = previous.shelf
            kept.append("shelf")
        }
        if out.releases.isEmpty {
            let items = previous.releases.filter { !loaded.contains(.of($0.kind)) }
            if !items.isEmpty {
                out.releases = items
                kept.append("releases")
            }
        }
        if !loaded.contains(.movies), out.cinemas.films.isEmpty, !previous.cinemas.films.isEmpty {
            out.cinemas = previous.cinemas
            kept.append("cinemas")
        }
        if !loaded.contains(.music), out.musicShelf == nil, let m = previous.musicShelf {
            out.musicShelf = m
            kept.append("musicShelf")
        }
        return Result(value: kept.isEmpty ? out : WidgetSidecarPrivacy.sanitized(out), kept: kept)
    }
}

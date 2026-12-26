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
/// renders most entries).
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

    /// The pictures (film posters, game covers, artwork: public pictures): readable even before the first unlock,
    /// like the widget's own fallback copy, so a widget drawn then still has them.
    public static var pictures: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .noFileProtection]
        #else
        return [.atomic]
        #endif
    }

    /// A protection class a widget can't read while the phone is locked.
    public static func locksWithThePhone(_ protection: String?) -> Bool {
        guard let protection else { return false }
        return protection == FileProtectionType.complete.rawValue || protection == FileProtectionType.completeUnlessOpen.rawValue
    }
}

// MARK: - Carrying covers over

/// What a snapshot or sidecar built while the app's sections may not have their data (in the background, or just
/// launched) keeps from the file before it: a cover list that went from something to nothing keeps what it had, so a
/// half-loaded app never takes every widget's covers away at once. Only the cover lists (TV, films, books, games,
/// music, the backlog, the shelf, releases and cinemas): reminders, events and counters always take the new value,
/// since a reminder checked off in a widget must go away even in the background.
public enum WidgetCarryOver {
    public struct Result<Value: Sendable>: Sendable {
        public var value: Value
        /// The fields kept from the previous file (for the diagnostics log).
        public var kept: [String]
    }

    public static func snapshot(_ new: WidgetSnapshot, previous: WidgetSnapshot?) -> Result<WidgetSnapshot> {
        guard let previous else { return Result(value: new, kept: []) }
        var out = new
        var kept: [String] = []
        func keep<T>(_ name: String, _ path: WritableKeyPath<WidgetSnapshot, [T]>) {
            if out[keyPath: path].isEmpty, !previous[keyPath: path].isEmpty {
                out[keyPath: path] = previous[keyPath: path]
                kept.append(name)
            }
        }
        keep("tv", \.tv)
        keep("upcomingTV", \.upcomingTV)
        keep("books", \.books)
        keep("games", \.games)
        if out.movie == nil, let m = previous.movie {
            out.movie = m
            kept.append("movie")
        }
        if out.music == nil, let m = previous.music {
            out.music = m
            kept.append("music")
        }
        // what is kept goes through the privacy filter again, like everything written
        return Result(value: kept.isEmpty ? out : WidgetPrivacy.sanitized(out), kept: kept)
    }

    public static func sidecar(_ new: WidgetSidecar, previous: WidgetSidecar?) -> Result<WidgetSidecar> {
        guard let previous else { return Result(value: new, kept: []) }
        var out = new
        var kept: [String] = []
        func keep<T>(_ name: String, _ path: WritableKeyPath<WidgetSidecar, [T]>) {
            if out[keyPath: path].isEmpty, !previous[keyPath: path].isEmpty {
                out[keyPath: path] = previous[keyPath: path]
                kept.append(name)
            }
        }
        keep("backlog", \.backlog)
        keep("shelf", \.shelf)
        keep("releases", \.releases)
        if out.cinemas.films.isEmpty, !previous.cinemas.films.isEmpty {
            out.cinemas = previous.cinemas
            kept.append("cinemas")
        }
        if out.musicShelf == nil, let m = previous.musicShelf {
            out.musicShelf = m
            kept.append("musicShelf")
        }
        return Result(value: kept.isEmpty ? out : WidgetSidecarPrivacy.sanitized(out), kept: kept)
    }
}

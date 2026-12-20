import Foundation

// Recently Deleted: a deleted photo's original waits in the Google Drive trash for 30 days; the phone keeps what it knew
// about the photo as long, so Restore brings it back as it was (favorite, title, albums, edits).

/// A photo in Recently Deleted.
public struct PhotoTrashed: Codable, Sendable, Equatable, Identifiable {
    /// Where the photo was in an album.
    public struct Spot: Codable, Sendable, Equatable {
        public var album: String
        public var index: Int
        public var cover: Bool
    }

    public static let days = 30

    /// The photo as the manifest listed it.
    public var entry: PhotoEntry
    /// Its file on Drive (the same before, in and after the trash).
    public var fileID: String
    public var deletedAt: Date
    public var favorite: Bool
    public var meta: PhotoMeta?
    public var albums: [Spot]
    public var edit: PhotoEdit?

    public var id: String { entry.id }

    public init(entry: PhotoEntry, fileID: String, deletedAt: Date, favorite: Bool = false, meta: PhotoMeta? = nil,
                albums: [Spot] = [], edit: PhotoEdit? = nil) {
        self.entry = entry
        self.fileID = fileID
        self.deletedAt = deletedAt
        self.favorite = favorite
        self.meta = meta
        self.albums = albums
        self.edit = edit
    }

    public var expires: Date { deletedAt.addingTimeInterval(Double(Self.days) * 86400) }

    /// Whole days left, at least 1 until it expires.
    public func daysLeft(now: Date) -> Int {
        max(0, Int((expires.timeIntervalSince(now) / 86400).rounded(.up)))
    }
}

/// A restored photo, shown by the phone itself until the PC lists it again.
public struct PhotoRestored: Codable, Sendable, Equatable {
    public var entry: PhotoEntry
    public var at: Date

    public init(entry: PhotoEntry, at: Date) {
        self.entry = entry
        self.at = at
    }
}

/// What the deleter keeps of a photo it trashes.
public struct PhotoTrashRecord: Sendable {
    public var entry: PhotoEntry
    public var edit: PhotoEdit?

    public init(entry: PhotoEntry, edit: PhotoEdit? = nil) {
        self.entry = entry
        self.edit = edit
    }
}

extension PhotoLibraryState {
    /// Puts photos in Recently Deleted with their favorite, title and albums (call before `markDeleted`, which erases
    /// them).
    public mutating func keepInTrash(_ records: [(record: PhotoTrashRecord, fileID: String)], now: Date) {
        for (r, file) in records {
            let id = r.entry.id
            trash.removeAll { $0.id == id }
            trash.append(PhotoTrashed(
                entry: r.entry, fileID: file, deletedAt: now, favorite: favorites.contains(id), meta: meta[id],
                albums: albums.compactMap { a in
                    a.photos.firstIndex(of: id).map { .init(album: a.id, index: $0, cover: a.cover == id) }
                },
                edit: r.edit))
        }
    }

    /// The photos' originals are back on Drive: shown again, with their favorite, title and albums (an album deleted
    /// meanwhile stays deleted).
    public mutating func restoreFromTrash(_ ids: [String], now: Date) {
        for t in trash where ids.contains(t.id) {
            deleted.removeAll { $0 == t.id }
            restored.removeAll { $0.entry.id == t.id }
            restored.append(PhotoRestored(entry: t.entry, at: now))
            if t.favorite, !favorites.contains(t.id) { favorites.append(t.id) }
            if let m = t.meta, meta[t.id] == nil { meta[t.id] = m }
            for spot in t.albums {
                guard let i = albums.firstIndex(where: { $0.id == spot.album }), !albums[i].photos.contains(t.id) else { continue }
                albums[i].photos.insert(t.id, at: min(max(0, spot.index), albums[i].photos.count))
                if spot.cover, albums[i].cover == nil { albums[i].cover = t.id }
            }
        }
        trash.removeAll { ids.contains($0.id) }
    }

    /// Photos whose 30 days are over leave Recently Deleted; returns them.
    public mutating func expireTrash(now: Date) -> [PhotoTrashed] {
        let over = trash.filter { $0.expires <= now }
        if !over.isEmpty { trash.removeAll { $0.expires <= now } }
        return over
    }

    /// Restored photos the PC lists again (in a manifest made after the restore) need no copy here; nor does one it has
    /// not found in 30 days. Returns whether anything changed.
    @discardableResult
    public mutating func pruneRestored(manifestIDs: Set<String>, generated: Date?, now: Date) -> Bool {
        let kept = restored.filter { r in
            if manifestIDs.contains(r.entry.id), let generated, generated > r.at { return false }
            return now.timeIntervalSince(r.at) < Double(PhotoTrashed.days) * 86400
        }
        guard kept.count != restored.count else { return false }
        restored = kept
        return true
    }
}

extension PhotoManifest {
    /// When the PC made this manifest.
    public var generatedDate: Date? { generated.flatMap { ISO8601DateFormatter().date(from: $0) } }

    /// The manifest with photos it does not list yet, each at its date (newest first, undated last). `rows[i]` is the
    /// index in `self.photos` of photo i of the result, nil for an added one.
    public func adding(_ entries: [PhotoEntry]) -> (manifest: PhotoManifest, rows: [Int?]?) {
        let listed = Set(photos.map(\.id))
        let new = entries.filter { !listed.contains($0.id) }
        guard !new.isEmpty else { return (self, nil) }
        var out = self
        var rows: [Int?] = Array(photos.indices)
        for p in new {
            let at = p.taken.flatMap { t in out.photos.firstIndex { $0.taken.map { $0 < t } ?? true } } ?? out.photos.count
            out.photos.insert(p, at: at)
            rows.insert(nil, at: at)
            for f in p.faces {
                if let i = out.clusters.firstIndex(where: { $0.c == f.c }) { out.clusters[i].n += 1 }
            }
            for i in out.categories.indices where p.carries(out.categories[i].t) { out.categories[i].n += 1 }
        }
        return (out, rows)
    }

    /// Embedding rows following `adding`: an added photo has an empty one (it is found by everything but what it shows).
    public static func vectors(_ vectors: [Float]?, rows: [Int?]?, dim: Int) -> [Float]? {
        guard let vectors, let rows else { return vectors }
        guard vectors.count >= rows.lazy.compactMap({ $0 }).count * dim else { return nil }
        var out: [Float] = []
        out.reserveCapacity(rows.count * dim)
        for r in rows {
            if let r { out.append(contentsOf: vectors[(r * dim)..<((r + 1) * dim)]) } else { out.append(contentsOf: repeatElement(0, count: dim)) }
        }
        return out
    }
}

// MARK: - Restoring and deleting for good

/// The Drive trash (`GoogleDriveClient`; a fake in tests).
public protocol PhotoTrashCan: Sendable {
    func untrash(fileID: String) async throws
    func deleteForever(fileID: String) async throws
}

extension GoogleDriveClient: PhotoTrashCan {}

public struct PhotoTrashOutcome: Sendable, Equatable {
    /// The photos restored, or deleted for good.
    public var done: [PhotoTrashed] = []
    public var failed: [PhotoDeletionOutcome.Failure] = []
    public var blocking: GoogleDriveError?
    /// Photos left as they were because Stop was pressed.
    public var stopped = 0
}

/// Recently Deleted's two actions: exactly the Drive file that was trashed comes back, or goes for good.
public struct PhotoTrashKeeper: Sendable {
    let store: PhotoLibraryStore
    let drive: any PhotoTrashCan
    let now: @Sendable () -> Date

    public init(store: PhotoLibraryStore, drive: any PhotoTrashCan, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.drive = drive
        self.now = now
    }

    public func restore(_ ids: [String], step: PhotoStep = { _, _ in true }) async -> PhotoTrashOutcome {
        let drive = self.drive, at = now()
        return await run(ids, step: step, action: { try await drive.untrash(fileID: $0) }) { $0.restoreFromTrash($1, now: at) }
    }

    public func deleteForever(_ ids: [String], step: PhotoStep = { _, _ in true }) async -> PhotoTrashOutcome {
        let drive = self.drive
        return await run(ids, step: step, action: { try await drive.deleteForever(fileID: $0) }) { s, done in
            s.trash.removeAll { done.contains($0.id) }
        }
    }

    private func run(_ ids: [String], step: PhotoStep, action: @Sendable (String) async throws -> Void,
                     record: @escaping @Sendable (inout PhotoLibraryState, [String]) -> Void) async -> PhotoTrashOutcome {
        var out = PhotoTrashOutcome()
        let todo = await store.state().trash.filter { ids.contains($0.id) }
        for (i, t) in todo.enumerated() {
            guard await step(i, todo.count) else {
                out.stopped = todo.count - i
                break
            }
            if let b = out.blocking {
                out.failed.append(.init(id: t.id, reason: b.errorDescription ?? "Google Drive failed"))
                continue
            }
            do {
                try await action(t.fileID)
                // One by one: a photo that came back is never left hidden because a later one failed.
                try await store.update { record(&$0, [t.id]) }
                out.done.append(t)
            } catch GoogleDriveError.notFound {
                out.failed.append(.init(id: t.id, reason: "no longer in the Google Drive trash"))
            } catch {
                if let e = error as? GoogleDriveError, PhotoDeleter.blocks(e) { out.blocking = e }
                out.failed.append(.init(id: t.id, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        return out
    }
}

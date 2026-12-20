import Foundation

// MARK: - The manifest without deleted photos

extension PhotoManifest {
    /// The manifest as the phone shows it after deleting `ids`: those photos gone, people and categories recounted
    /// (a cover that was deleted moves to the best remaining photo; a cluster or category left empty is dropped; cluster
    /// numbers never change). Unknown ids are ignored.
    public func hiding(_ ids: Set<String>) -> PhotoManifest {
        guard !ids.isEmpty, photos.contains(where: { ids.contains($0.id) }) else { return self }
        let gone = photos.filter { ids.contains($0.id) }
        let kept = photos.filter { !ids.contains($0.id) }
        var out = self
        out.photos = kept

        var lostFaces: [Int: Int] = [:]
        for p in gone { for f in p.faces { lostFaces[f.c, default: 0] += 1 } }
        out.clusters = clusters.compactMap { c in
            var c = c
            c.n -= lostFaces[c.c] ?? 0
            guard c.n > 0 else { return nil }
            if let cover = c.cover, ids.contains(cover) { c.cover = Self.largestFace(of: c.c, in: kept) }
            return c
        }

        out.categories = categories.compactMap { cat in
            var cat = cat
            cat.n -= gone.filter { $0.carries(cat.t) }.count
            guard cat.n > 0 else { return nil }
            if let cover = cat.cover, ids.contains(cover) {
                cat.cover = PhotoCategories.photos(carrying: cat.t, in: kept).first.map { kept[$0].id }
            }
            return cat
        }
        return out
    }

    /// The photo with the largest face of a cluster.
    private static func largestFace(of cluster: Int, in photos: [PhotoEntry]) -> String? {
        var best: (area: Double, id: String)?
        for p in photos {
            for f in p.faces where f.c == cluster {
                let area = f.b.count == 4 ? f.b[2] * f.b[3] : 0
                if best == nil || area > best!.area { best = (area, p.id) }
            }
        }
        return best?.id
    }

    /// The embedding rows (row i = photo i of this manifest) of the photos left after hiding `ids`; nil when `vectors`
    /// does not match this manifest.
    public func vectors(_ vectors: [Float]?, hiding ids: Set<String>, dim: Int) -> [Float]? {
        guard let vectors, vectors.count >= photos.count * dim else { return nil }
        guard !ids.isEmpty else { return vectors }
        var out: [Float] = []
        out.reserveCapacity(vectors.count)
        for (i, p) in photos.enumerated() where !ids.contains(p.id) {
            out.append(contentsOf: vectors[(i * dim)..<((i + 1) * dim)])
        }
        return out
    }
}

// MARK: - Deleting

/// Moves originals to the Google Drive trash (`GoogleDriveClient`; a fake in tests): a path is resolved and checked
/// once, then exactly that file id is trashed.
public protocol PhotoTrashing: Sendable {
    func resolveForTrash(path: String) async throws -> String
    func trash(fileID: String) async throws
}

extension GoogleDriveClient: PhotoTrashing {}

/// What a delete did, photo by photo.
public struct PhotoDeletionOutcome: Sendable, Equatable {
    public struct Failure: Sendable, Equatable {
        public var id: String
        public var reason: String

        public init(id: String, reason: String) {
            self.id = id
            self.reason = reason
        }
    }

    /// Moved to the Drive trash (or already gone) and hidden in the app.
    public var deleted: [String] = []
    public var failed: [Failure] = []
    /// The error that stopped the batch (Drive not connected, or connected without the scope to delete).
    public var blocking: GoogleDriveError?
    /// Photos left as they were because Stop was pressed.
    public var stopped = 0

    public init(deleted: [String] = [], failed: [Failure] = [], blocking: GoogleDriveError? = nil) {
        self.deleted = deleted
        self.failed = failed
        self.blocking = blocking
    }

    /// One line for a toast or a command result.
    public var summary: String {
        let total = deleted.count + failed.count
        if deleted.isEmpty, let blocking { return blocking.errorDescription ?? "Google Drive failed" }
        let notDeleted = "Not deleted: " + failed.map { "\($0.id) (\($0.reason))" }.joined(separator: ", ")
        if failed.isEmpty {
            return "Moved \(deleted.count) photo\(deleted.count == 1 ? "" : "s") to the Google Drive trash"
        }
        if deleted.isEmpty { return notDeleted }
        return "Moved \(deleted.count) of \(total) to the Google Drive trash. \(notDeleted)"
    }
}

/// Called before each photo of a long job with how many are done and the total; false stops the job there (the photos
/// done stay done, the rest are left as they were).
public typealias PhotoStep = @Sendable (_ done: Int, _ total: Int) async -> Bool

/// Photos resolved to their Drive files, ready to trash (made before the confirmation, run after it).
public struct PhotoDeletionPlan: Sendable, Equatable {
    public struct Target: Sendable, Equatable {
        public var id: String
        public var fileID: String

        public init(id: String, fileID: String) {
            self.id = id
            self.fileID = fileID
        }
    }

    public var targets: [Target] = []
    /// Already deleted, or already gone from Drive: hidden without asking Drive.
    public var gone: [String] = []
    /// What the outcome will carry for the photos that cannot be deleted (and the error that stopped resolving).
    public var outcome = PhotoDeletionOutcome()

    public init() {}

    /// Photos the confirmation should count.
    public var count: Int { targets.count + gone.count }
}

/// Deletes photos: implemented by `PhotoDeleter` (the app wraps it to refresh the screens). Never throws: every photo
/// gets a result.
public protocol PhotoDeleting: Sendable {
    func delete(_ ids: [String]) async -> PhotoDeletionOutcome
}

/// Moves photos' originals to the Google Drive trash, then hides the ones that went (library.json `deleted`, also
/// dropping them from favorites, titles and albums). Two steps: `prepare` resolves and checks each path once (archive
/// file paths only, exactly one match on Drive), `delete(plan)` trashes exactly those file ids (a 404 = already gone).
/// A Drive that is not connected, or connected without the scope to delete, stops the batch: the rest fail with the
/// same reason.
public struct PhotoDeleter: PhotoDeleting {
    let store: PhotoLibraryStore
    let trash: any PhotoTrashing
    let path: @Sendable (String) async -> String?
    /// What Recently Deleted keeps of a photo (nil: nothing, it can only be restored from Drive).
    let record: @Sendable (String) async -> PhotoTrashRecord?
    let now: @Sendable () -> Date

    public init(store: PhotoLibraryStore, trash: any PhotoTrashing, record: @escaping @Sendable (String) async -> PhotoTrashRecord? = { _ in nil },
                now: @escaping @Sendable () -> Date = { Date() }, path: @escaping @Sendable (String) async -> String?) {
        self.store = store
        self.trash = trash
        self.record = record
        self.now = now
        self.path = path
    }

    static func blocks(_ e: GoogleDriveError) -> Bool {
        switch e {
        case .notConfigured, .notConnected, .needsReconnect, .auth, .libraryNotFound: return true
        case .notFound, .http, .notInArchive, .ambiguous: return false
        }
    }

    private static func reason(_ e: Error) -> String {
        (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
    }

    public func prepare(_ ids: [String], step: PhotoStep = { _, _ in true }) async -> PhotoDeletionPlan {
        var plan = PhotoDeletionPlan()
        var seen: Set<String> = []
        let already = Set(await store.state().deleted)
        let unique = ids.filter { seen.insert($0).inserted }
        for (i, id) in unique.enumerated() {
            guard await step(i, unique.count) else {
                plan.outcome.stopped = unique.count - i
                break
            }
            if let blocking = plan.outcome.blocking {
                plan.outcome.failed.append(.init(id: id, reason: blocking.errorDescription ?? "Google Drive failed"))
                continue
            }
            if already.contains(id) {
                plan.gone.append(id)
                continue
            }
            guard let p = await path(id) else {
                plan.outcome.failed.append(.init(id: id, reason: "not in the archive"))
                continue
            }
            do {
                plan.targets.append(.init(id: id, fileID: try await trash.resolveForTrash(path: p)))
            } catch GoogleDriveError.notFound {
                plan.gone.append(id)
            } catch let e as GoogleDriveError {
                if Self.blocks(e) { plan.outcome.blocking = e }
                plan.outcome.failed.append(.init(id: id, reason: Self.reason(e)))
            } catch {
                plan.outcome.failed.append(.init(id: id, reason: Self.reason(error)))
            }
        }
        return plan
    }

    public func delete(_ plan: PhotoDeletionPlan, step: PhotoStep = { _, _ in true }) async -> PhotoDeletionOutcome {
        var out = plan.outcome
        out.deleted = plan.gone
        var kept: [(record: PhotoTrashRecord, fileID: String)] = []
        for (i, t) in plan.targets.enumerated() {
            guard await step(i, plan.targets.count) else {
                out.stopped += plan.targets.count - i
                break
            }
            if let blocking = out.blocking {
                out.failed.append(.init(id: t.id, reason: blocking.errorDescription ?? "Google Drive failed"))
                continue
            }
            do {
                let r = await record(t.id)
                try await trash.trash(fileID: t.fileID)
                out.deleted.append(t.id)
                if let r { kept.append((r, t.fileID)) }
            } catch let e as GoogleDriveError {
                if Self.blocks(e) { out.blocking = e }
                out.failed.append(.init(id: t.id, reason: Self.reason(e)))
            } catch {
                out.failed.append(.init(id: t.id, reason: Self.reason(error)))
            }
        }
        let already = Set(await store.state().deleted)
        let done = out.deleted.filter { !already.contains($0) }
        if !done.isEmpty {
            do {
                let records = kept, at = now()
                try await store.update {
                    $0.keepInTrash(records, now: at)
                    $0.markDeleted(done)
                }
            } catch {
                // The originals are in the Drive trash already; the next manifest drops them anyway.
            }
        }
        return out
    }

    public func delete(_ ids: [String]) async -> PhotoDeletionOutcome {
        await delete(await prepare(ids))
    }
}

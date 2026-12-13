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

/// Moves an original to the Google Drive trash (`GoogleDriveClient`; a fake in tests).
public protocol PhotoTrashing: Sendable {
    func trash(path: String) async throws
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

/// Deletes photos: implemented by `PhotoDeleter` (the app wraps it to refresh the screens). Never throws: every photo
/// gets a result.
public protocol PhotoDeleting: Sendable {
    func delete(_ ids: [String]) async -> PhotoDeletionOutcome
}

/// Moves each photo's original to the Google Drive trash, one by one, then hides the ones that went (library.json
/// `deleted`, also dropping them from favorites, titles and albums). A Drive that is not connected, or connected
/// without the scope to delete, stops the batch: the rest fail with the same reason. A file already missing on Drive
/// counts as deleted.
public struct PhotoDeleter: PhotoDeleting {
    let store: PhotoLibraryStore
    let trash: any PhotoTrashing
    let path: @Sendable (String) async -> String?

    public init(store: PhotoLibraryStore, trash: any PhotoTrashing, path: @escaping @Sendable (String) async -> String?) {
        self.store = store
        self.trash = trash
        self.path = path
    }

    static func blocks(_ e: GoogleDriveError) -> Bool {
        switch e {
        case .notConfigured, .notConnected, .needsReconnect, .auth, .libraryNotFound: return true
        case .notFound, .http: return false
        }
    }

    public func delete(_ ids: [String]) async -> PhotoDeletionOutcome {
        var out = PhotoDeletionOutcome()
        var seen: Set<String> = []
        let already = Set(await store.state().deleted)
        for id in ids where seen.insert(id).inserted {
            if let blocking = out.blocking {
                out.failed.append(.init(id: id, reason: blocking.errorDescription ?? "Google Drive failed"))
                continue
            }
            if already.contains(id) {
                out.deleted.append(id)
                continue
            }
            guard let p = await path(id) else {
                out.failed.append(.init(id: id, reason: "not in the archive"))
                continue
            }
            do {
                try await trash.trash(path: p)
                out.deleted.append(id)
            } catch GoogleDriveError.notFound {
                out.deleted.append(id)
            } catch let e as GoogleDriveError {
                if Self.blocks(e) { out.blocking = e }
                out.failed.append(.init(id: id, reason: e.errorDescription ?? "Google Drive failed"))
            } catch {
                out.failed.append(.init(id: id, reason: error.localizedDescription))
            }
        }
        let done = out.deleted.filter { !already.contains($0) }
        if !done.isEmpty {
            do {
                try await store.update { $0.markDeleted(done) }
            } catch {
                // The originals are in the Drive trash already; the next manifest drops them anyway.
            }
        }
        return out
    }
}

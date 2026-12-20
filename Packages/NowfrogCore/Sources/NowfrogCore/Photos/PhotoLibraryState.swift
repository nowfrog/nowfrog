import Foundation

/// Title and caption Andrea gave a photo (Info › Add a caption). Empty values are never stored.
public struct PhotoMeta: Codable, Sendable, Equatable {
    public var title: String?
    public var caption: String?

    public init(title: String? = nil, caption: String? = nil) {
        self.title = title
        self.caption = caption
    }

    var isEmpty: Bool { (title ?? "").isEmpty && (caption ?? "").isEmpty }
}

public struct PhotoAlbum: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var photos: [String]
    public var cover: String?
    public var createdAt: String?

    public init(id: String, name: String, photos: [String] = [], cover: String? = nil, createdAt: String? = nil) {
        self.id = id
        self.name = name
        self.photos = photos
        self.cover = cover
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Album"
        photos = try c.decodeIfPresent([String].self, forKey: .photos) ?? []
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
    }

    /// The cover, or the first photo.
    public var coverID: String? { cover ?? photos.first }
}

public enum PhotoLibraryError: Error, Equatable, LocalizedError {
    case albumNotFound
    case albumExists
    case emptyName

    public var errorDescription: String? {
        switch self {
        case .albumNotFound: return "album not found"
        case .albumExists: return "an album with this id already exists"
        case .emptyName: return "the name is empty"
        }
    }
}

/// Andrea's own Photos data (`Documents/Photos/library.json`), keyed by manifest photo id: favorites, titles and
/// captions, albums, people names, merged face clusters and the photos he deleted (their originals are in the Google
/// Drive trash; hidden until the PC publishes a manifest without them).
public struct PhotoLibraryState: Codable, Sendable, Equatable {
    public var version: Int
    public var favorites: [String]
    public var meta: [String: PhotoMeta]
    public var albums: [PhotoAlbum]
    /// Cluster number (as a string key) → name.
    public var people: [String: String]
    /// Cluster → the cluster it was merged into.
    public var merges: [String: Int]
    /// Photos deleted in the app (original moved to the Google Drive trash) that the manifest still lists.
    public var deleted: [String]
    /// Groups of near duplicates Andrea kept whole (Duplicates › Keep All): not offered again.
    public var keptSimilar: [[String]]
    /// Recently Deleted (PhotoTrash.swift), oldest delete first.
    public var trash: [PhotoTrashed] = []
    /// Restored photos the PC may not list yet.
    public var restored: [PhotoRestored] = []

    public init(version: Int = 1, favorites: [String] = [], meta: [String: PhotoMeta] = [:], albums: [PhotoAlbum] = [],
                people: [String: String] = [:], merges: [String: Int] = [:], deleted: [String] = [],
                keptSimilar: [[String]] = []) {
        self.version = version
        self.favorites = favorites
        self.meta = meta
        self.albums = albums
        self.people = people
        self.merges = merges
        self.deleted = deleted
        self.keptSimilar = keptSimilar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? []
        meta = try c.decodeIfPresent([String: PhotoMeta].self, forKey: .meta) ?? [:]
        albums = try c.decodeIfPresent([PhotoAlbum].self, forKey: .albums) ?? []
        people = try c.decodeIfPresent([String: String].self, forKey: .people) ?? [:]
        merges = try c.decodeIfPresent([String: Int].self, forKey: .merges) ?? [:]
        deleted = try c.decodeIfPresent([String].self, forKey: .deleted) ?? []
        keptSimilar = ((try? c.decodeIfPresent([[String]].self, forKey: .keptSimilar)) ?? nil) ?? []
        trash = ((try? c.decodeIfPresent([PhotoTrashed].self, forKey: .trash)) ?? nil) ?? []
        restored = ((try? c.decodeIfPresent([PhotoRestored].self, forKey: .restored)) ?? nil) ?? []
    }

    // MARK: Deleted

    public func isDeleted(_ id: String) -> Bool { deleted.contains(id) }

    /// Hides photos whose originals went to the Drive trash, and forgets them in favorites, titles and albums.
    public mutating func markDeleted(_ ids: [String]) {
        for id in ids where !deleted.contains(id) { deleted.append(id) }
        let drop = Set(ids)
        favorites.removeAll { drop.contains($0) }
        restored.removeAll { drop.contains($0.entry.id) }
        for id in drop { meta[id] = nil }
        for i in albums.indices {
            albums[i].photos.removeAll { drop.contains($0) }
            if let c = albums[i].cover, drop.contains(c) { albums[i].cover = nil }
        }
    }

    /// Forgets deleted ids the manifest no longer lists (the PC pruned them). Returns whether anything changed.
    @discardableResult
    public mutating func pruneDeleted(manifestIDs: Set<String>) -> Bool {
        let kept = deleted.filter { manifestIDs.contains($0) }
        guard kept.count != deleted.count else { return false }
        deleted = kept
        return true
    }

    // MARK: Copies

    /// The PC script deleted copies of a photo: favorite, title, caption and albums of each copy pass to the photo
    /// that stays (what that one already has wins). Returns whether anything changed.
    @discardableResult
    public mutating func applyMerged(_ merged: [String: String]) -> Bool {
        guard !merged.isEmpty else { return false }
        let before = self
        func moved(_ ids: [String]) -> [String] {
            guard ids.contains(where: { merged[$0] != nil }) else { return ids }
            var seen = Set<String>()
            return ids.map { merged[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        favorites = moved(favorites)
        for (old, m) in meta.sorted(by: { $0.key < $1.key }) {
            guard let keep = merged[old] else { continue }
            var k = meta[keep] ?? PhotoMeta()
            if k.title == nil { k.title = m.title }
            if k.caption == nil { k.caption = m.caption }
            meta[keep] = k.isEmpty ? nil : k
            meta[old] = nil
        }
        for i in albums.indices {
            albums[i].photos = moved(albums[i].photos)
            if let c = albums[i].cover, let keep = merged[c] { albums[i].cover = keep }
        }
        return self != before
    }

    // MARK: Favorites

    public func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    public mutating func setFavorite(_ ids: [String], _ on: Bool) {
        if on {
            for id in ids where !favorites.contains(id) { favorites.append(id) }
        } else {
            let drop = Set(ids)
            favorites.removeAll { drop.contains($0) }
        }
    }

    // MARK: Title and caption

    /// nil leaves a field as it is; an empty (or blank) string clears it.
    public mutating func setMeta(_ id: String, title: String?, caption: String?) {
        var m = meta[id] ?? PhotoMeta()
        if let title { m.title = Self.clean(title) }
        if let caption { m.caption = Self.clean(caption) }
        meta[id] = m.isEmpty ? nil : m
    }

    static func clean(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    // MARK: Albums

    private func albumIndex(_ id: String) -> Int? {
        albums.firstIndex { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    public func album(_ id: String) -> PhotoAlbum? { albumIndex(id).map { albums[$0] } }

    public func albums(containing photo: String) -> [PhotoAlbum] { albums.filter { $0.photos.contains(photo) } }

    public mutating func createAlbum(id: String, name: String, photos: [String], createdAt: String?) throws {
        guard albumIndex(id) == nil else { throw PhotoLibraryError.albumExists }
        guard let n = Self.clean(name) else { throw PhotoLibraryError.emptyName }
        var a = PhotoAlbum(id: id, name: n, createdAt: createdAt)
        for p in photos where !a.photos.contains(p) { a.photos.append(p) }
        albums.append(a)
    }

    public mutating func renameAlbum(_ id: String, _ name: String) throws {
        guard let i = albumIndex(id) else { throw PhotoLibraryError.albumNotFound }
        guard let n = Self.clean(name) else { throw PhotoLibraryError.emptyName }
        albums[i].name = n
    }

    public mutating func deleteAlbum(_ id: String) throws {
        guard let i = albumIndex(id) else { throw PhotoLibraryError.albumNotFound }
        albums.remove(at: i)
    }

    public mutating func addToAlbum(_ id: String, _ photos: [String]) throws {
        guard let i = albumIndex(id) else { throw PhotoLibraryError.albumNotFound }
        for p in photos where !albums[i].photos.contains(p) { albums[i].photos.append(p) }
    }

    public mutating func removeFromAlbum(_ id: String, _ photos: [String]) throws {
        guard let i = albumIndex(id) else { throw PhotoLibraryError.albumNotFound }
        let drop = Set(photos)
        albums[i].photos.removeAll { drop.contains($0) }
        if let c = albums[i].cover, drop.contains(c) { albums[i].cover = nil }
    }

    /// The cover joins the album if it was not in it.
    public mutating func setCover(_ id: String, _ photo: String) throws {
        guard let i = albumIndex(id) else { throw PhotoLibraryError.albumNotFound }
        if !albums[i].photos.contains(photo) { albums[i].photos.append(photo) }
        albums[i].cover = photo
    }

    // MARK: People

    /// The cluster a face cluster stands for after merges (followed until a cluster that is not merged; a cycle stops).
    public func effectiveCluster(_ c: Int) -> Int {
        var cur = c
        var seen: Set<Int> = [c]
        while let next = merges[String(cur)], !seen.contains(next) {
            seen.insert(next)
            cur = next
        }
        return cur
    }

    public func personName(_ c: Int) -> String? { people[String(effectiveCluster(c))] }

    /// Names the person a cluster stands for; an empty name clears it.
    public mutating func setPersonName(_ c: Int, _ name: String) {
        let key = String(effectiveCluster(c))
        people[key] = Self.clean(name)
    }

    /// Folds `c` into `into`; a merge that would make a cycle is ignored. The merged cluster's name is kept only when
    /// the target has none.
    public mutating func merge(_ c: Int, into: Int) {
        let target = effectiveCluster(into)
        let source = effectiveCluster(c)
        guard source != target else { return }
        if people[String(target)] == nil, let n = people[String(source)] { people[String(target)] = n }
        people[String(source)] = nil
        merges[String(source)] = target
    }

    /// Every distinct name of the photo's people (merges followed).
    public func names(for photo: PhotoEntry) -> [String] {
        var out: [String] = []
        for f in photo.faces {
            if let n = personName(f.c), !out.contains(n) { out.append(n) }
        }
        return out
    }
}

/// `Documents/Photos/library.json`, read once and written back atomically after every change.
public actor PhotoLibraryStore {
    public static let fileName = "library.json"
    public nonisolated let directory: URL
    private var current: PhotoLibraryState?
    /// The manifest's ids (set by the app once the manifest is loaded): commands skip unknown photos. nil = accept all.
    private var known: Set<String>?

    public init(directory: URL) {
        self.directory = directory
    }

    public nonisolated var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    public func state() -> PhotoLibraryState {
        if let current { return current }
        // A file that does not decode is moved aside by JSONFileStore (kept for recovery); the library starts empty.
        let s: PhotoLibraryState? = try? JSONFileStore(directory: directory).read(PhotoLibraryState.self, name: "library")
        let loaded = s ?? PhotoLibraryState()
        current = loaded
        return loaded
    }

    /// Drops the in-memory copy (the backup restored the file).
    public func reload() { current = nil }

    public func setKnownIDs(_ ids: Set<String>?) { known = ids }

    public func knownIDs() -> Set<String>? { known }

    @discardableResult
    public func update<T>(_ body: (inout PhotoLibraryState) throws -> T) throws -> T {
        var s = state()
        let out = try body(&s)
        if s != current {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONFileStore(directory: directory).write(s, name: "library")
            current = s
        }
        return out
    }
}

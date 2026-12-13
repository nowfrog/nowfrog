import Foundation

/// Metadata edits and Revert, shared by the Info screen and Claude's commands (`photos.set_date`, `photos.set_location`,
/// `photos.rotate`, `photos.revert`). Throws with a readable reason; returns a short note.
public protocol PhotoEditing: Sendable {
    func setDate(_ id: String, _ date: String) async throws -> String?
    func setLocation(_ id: String, _ location: PhotoEditLocation) async throws -> String?
    func rotate(_ id: String, by degrees: Int) async throws -> String?
    func revert(_ id: String) async throws -> String?
}

public enum PhotoEditError: Error, Equatable, LocalizedError {
    case notFound(String)
    case badDate(String)
    case badLocation
    case video
    case nothingToRevert

    public var errorDescription: String? {
        switch self {
        case .notFound(let id): return "photo \(id) is not in the archive"
        case .badDate(let d): return "not a valid date and time: \(d) (expected YYYY-MM-DDTHH:MM:SS)"
        case .badLocation: return "latitude must be −90…90 and longitude −180…180"
        case .video: return "videos can't be rotated"
        case .nothingToRevert: return "the photo has no edits"
        }
    }
}

/// The edits store plus what the app knows: the photo as the manifest publishes it (not overlaid), the place name of a
/// location, and a callback once an edit changed (the app refreshes its screens and starts the upload).
public struct PhotoEditor: PhotoEditing {
    let store: PhotoEditStore
    let entry: @Sendable (String) async -> PhotoEntry?
    let placeName: @Sendable (PhotoEditLocation) async -> String?
    let changed: @Sendable ([String]) async -> Void
    let now: @Sendable () -> Date

    public init(store: PhotoEditStore, entry: @escaping @Sendable (String) async -> PhotoEntry?,
                placeName: @escaping @Sendable (PhotoEditLocation) async -> String? = { _ in nil },
                changed: @escaping @Sendable ([String]) async -> Void = { _ in },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.entry = entry
        self.placeName = placeName
        self.changed = changed
        self.now = now
    }

    private func load(_ id: String) async throws -> (PhotoEntry, PhotoEdit) {
        guard let p = await entry(id) else { throw PhotoEditError.notFound(id) }
        return (p, await store.edit(id) ?? PhotoEdit.new(for: p))
    }

    private func save(_ e: PhotoEdit) async throws {
        var e = e
        if let p = await entry(e.id) { e.path = p.path }
        try await store.save(e, now: now())
        await changed([e.id])
    }

    public func setDate(_ id: String, _ date: String) async throws -> String? {
        guard PhotoEdit.isValidDate(date) else { throw PhotoEditError.badDate(date) }
        var (p, e) = try await load(id)
        guard e.setDate(date, current: p) else { return "the date was already \(date)" }
        try await save(e)
        return nil
    }

    public func setLocation(_ id: String, _ location: PhotoEditLocation) async throws -> String? {
        guard location.isValid else { throw PhotoEditError.badLocation }
        var (p, e) = try await load(id)
        let name = await placeName(location)
        guard e.setLocation(location, place: name, current: p) else { return "the location was already there" }
        try await save(e)
        return name.map { "place: \($0)" }
    }

    public func rotate(_ id: String, by degrees: Int) async throws -> String? {
        var (p, e) = try await load(id)
        guard !p.isVideo else { throw PhotoEditError.video }
        e.rotate(by: degrees)
        try await save(e)
        return nil
    }

    public func revert(_ id: String) async throws -> String? {
        guard let p = await entry(id) else { throw PhotoEditError.notFound(id) }
        guard let e = await store.edit(id), !e.isRestore else {
            // No local edit, but the script published one (edited on another phone): remove its files on Drive.
            guard p.edit != nil, await store.edit(id) == nil else { throw PhotoEditError.nothingToRevert }
            try await store.remove(id)
            await changed([id])
            return "removed the edit files on Google Drive"
        }
        try await store.remove(id)
        if case .restore(let r) = e.revert(applied: p.edit, now: PhotoEditStore.stamp(now())) {
            try await store.saveLocal(r)
        }
        await changed([id])
        return nil
    }

    /// Restore markers whose photo the script restored (the manifest dropped its `edit`): forgotten. Returns the ids.
    @discardableResult
    public func finishRestores(_ photos: [PhotoEntry]) async -> [String] {
        let all = await store.all()
        guard all.values.contains(where: \.isRestore) else { return [] }
        let done = PhotoEditor.finishedRestores(all, photos)
        for id in done { await store.forget(id) }
        if !done.isEmpty { await changed(done) }
        return done
    }

    /// The restore markers whose photo no longer shows an edit in the manifest.
    public static func finishedRestores(_ edits: [String: PhotoEdit], _ photos: [PhotoEntry]) -> [String] {
        photos.compactMap { p in
            guard let e = edits[p.id], e.isRestore, p.edit == nil else { return nil }
            return p.id
        }
    }
}

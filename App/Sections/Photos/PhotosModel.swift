import SwiftUI
import NowfrogCore

/// Library › Photos: the archive the PC publishes (manifest, thumbnail packs, embeddings, vocabulary on R2 through the
/// nowfrog Worker) plus Andrea's own data (`Documents/Photos/library.json`: favorites, titles, albums, people names).
/// Originals come from Google Drive (`PhotoOriginals`). Nothing here is indexed for search, Spotlight, Siri or Today.
@MainActor @Observable
final class PhotosModel {
    private(set) var photos: [PhotoEntry] = []
    private(set) var clusters: [PhotoCluster] = []
    private(set) var sections: [PhotoMonthSection] = []
    private(set) var library = PhotoLibraryState()
    private(set) var index: PhotoSearchIndex?
    private(set) var loading = false
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// Short confirmation shown at the bottom ("Added 3 photos to Sicily").
    var toast: String?
    private(set) var byID: [String: Int] = [:]
    /// The values the grid's filter chips offer (years, places, cameras…).
    private(set) var facets = PhotoFacets(photos: [])

    @ObservationIgnored let store: PhotoLibraryStore
    @ObservationIgnored let data: PhotoDataCache
    @ObservationIgnored let thumbs: PhotoThumbnails
    let originals: PhotoOriginals
    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    init(documents: URL, stateDirectory: URL, transport: any HTTPTransport) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog-photos", isDirectory: true)
        store = PhotoLibraryStore(directory: documents.appendingPathComponent("Photos", isDirectory: true))
        data = PhotoDataCache(directory: caches)
        thumbs = PhotoThumbnails(packsDirectory: caches.appendingPathComponent("packs", isDirectory: true))
        originals = PhotoOriginals(cacheDirectory: caches.appendingPathComponent("originals", isDirectory: true),
                                   stateDirectory: stateDirectory, transport: transport)
    }

    func start() {
        Task {
            library = await store.state()
            await loadCached()
            await refresh()
        }
    }

    func becameActive() {
        Task { await refresh() }
    }

    /// Re-reads library.json (a backup restore, Claude's commands).
    func reloadLibrary() async {
        await store.reload()
        library = await store.state()
    }

    // MARK: Loading

    private func loadCached() async {
        if let m = await data.cachedManifest() { await apply(m) }
    }

    /// Revalidates the manifest (ETag) and fetches embeddings and vocabulary when they changed.
    func refresh() async {
        if let refreshing { return await refreshing.value }
        let task = Task { await self.refreshNow() }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func refreshNow() async {
        guard let api = await api?() else {
            if photos.isEmpty { error = "Log in to nowfrog (Settings) to load the photo archive." }
            loadedOnce = true
            return
        }
        loading = true
        defer { loading = false; loadedOnce = true }
        await thumbs.setAPI(api)
        do {
            let changed = try await data.refresh(api: api)
            error = nil
            if changed || index == nil, let m = await data.cachedManifest() { await apply(m) }
        } catch APIError.rejected(404, _) {
            if photos.isEmpty { error = "No photos published yet. Run “Elabora foto” on the PC." }
        } catch {
            if photos.isEmpty { self.error = "Could not load the archive: \(error.localizedDescription)" }
        }
        await thumbs.prefetchPacks(photos.compactMap(\.pack))
    }

    private func apply(_ m: PhotoManifest) async {
        photos = m.photos
        clusters = m.clusters
        byID = Dictionary(m.photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        sections = PhotoGrid.sections(m.photos)
        facets = PhotoFacets(photos: m.photos)
        await store.setKnownIDs(Set(m.photos.map(\.id)))
        let vectors = await data.embeddings(expected: m.photos.count)
        let vocab = await data.vocab()
        let photos = m.photos
        index = await Task.detached(priority: .userInitiated) {
            PhotoSearchIndex(photos: photos, vectors: vectors, vocab: vocab?.entries ?? [], vocabVectors: vocab?.vectors,
                             dim: vocab?.dim ?? 512)
        }.value
    }

    func photo(_ id: String) -> PhotoEntry? { byID[id].map { photos[$0] } }

    // MARK: Search

    func search(_ text: String, filter: PhotoFilter = PhotoFilter()) async -> [Int] {
        guard let index else { return [] }
        let lib = library
        return await Task.detached(priority: .userInitiated) {
            index.search(text, library: lib, filter: filter).map(\.index)
        }.value
    }

    /// Indices of a filter alone (album, person, favorites), in the library's order.
    func indices(_ filter: PhotoFilter) -> [Int] {
        index?.search("", library: library, filter: filter).map(\.index) ?? []
    }

    // MARK: People

    struct Person: Identifiable, Hashable {
        var id: Int { cluster }
        let cluster: Int
        let name: String?
        let count: Int
        let cover: String?
    }

    /// Face clusters with merged ones folded into their target, named first, then by size.
    var people: [Person] {
        var counts: [Int: Int] = [:]
        var cover: [Int: String] = [:]
        for c in clusters {
            let e = library.effectiveCluster(c.c)
            counts[e, default: 0] += c.n
            if cover[e] == nil || e == c.c, let cv = c.cover { cover[e] = cv }
        }
        return counts.map { Person(cluster: $0.key, name: library.personName($0.key), count: $0.value, cover: cover[$0.key]) }
            .sorted { a, b in
                if (a.name == nil) != (b.name == nil) { return a.name != nil }
                if a.count != b.count { return a.count > b.count }
                return a.cluster < b.cluster
            }
    }

    /// The face box of `cluster` in a photo (to crop the person's avatar).
    func faceBox(_ cluster: Int, in photo: PhotoEntry) -> CGRect? {
        guard let f = photo.faces.first(where: { library.effectiveCluster($0.c) == library.effectiveCluster(cluster) }),
              f.b.count == 4 else { return nil }
        return CGRect(x: f.b[0], y: f.b[1], width: f.b[2], height: f.b[3])
    }

    // MARK: Changes (library.json; the backup carries them)

    private func change(_ toast: String? = nil, _ body: @Sendable (inout PhotoLibraryState) throws -> Void) async {
        do {
            try await store.update(body)
            library = await store.state()
            if let toast { self.toast = toast }
        } catch {
            self.toast = error.localizedDescription
        }
    }

    func setFavorite(_ ids: [String], _ on: Bool) async {
        await change { $0.setFavorite(ids, on) }
    }

    func toggleFavorite(_ id: String) async {
        await setFavorite([id], !library.isFavorite(id))
    }

    func setMeta(_ id: String, title: String?, caption: String?) async {
        await change { $0.setMeta(id, title: title, caption: caption) }
    }

    @discardableResult
    func createAlbum(_ name: String, photos ids: [String] = []) async -> String {
        let id = UUID().uuidString.lowercased()
        let created = ISO8601DateFormatter().string(from: Date())
        await change(ids.isEmpty ? nil : "Added \(ids.count) to “\(name)”") {
            try $0.createAlbum(id: id, name: name, photos: ids, createdAt: created)
        }
        return id
    }

    func renameAlbum(_ id: String, _ name: String) async { await change { try $0.renameAlbum(id, name) } }
    func deleteAlbum(_ id: String) async { await change { try $0.deleteAlbum(id) } }
    func setCover(_ album: String, _ photo: String) async { await change("Cover set") { try $0.setCover(album, photo) } }

    func addToAlbum(_ album: String, _ ids: [String]) async {
        let name = library.album(album)?.name ?? "album"
        await change("Added \(ids.count) to “\(name)”") { try $0.addToAlbum(album, ids) }
    }

    func removeFromAlbum(_ album: String, _ ids: [String]) async {
        await change { try $0.removeFromAlbum(album, ids) }
    }

    func namePerson(_ cluster: Int, _ name: String) async { await change { $0.setPersonName(cluster, name) } }
    func merge(_ cluster: Int, into: Int) async { await change("People merged") { $0.merge(cluster, into: into) } }
}

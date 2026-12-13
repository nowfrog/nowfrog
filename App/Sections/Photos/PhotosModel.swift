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
    private(set) var library = PhotoLibraryState() {
        didSet { if library.favorites != oldValue.favorites { favoriteIDs = Set(library.favorites) } }
    }
    /// The favorites as a set: `isFavorite` is asked per cell and per photo when choosing key photos.
    private(set) var favoriteIDs: Set<String> = []
    private(set) var index: PhotoSearchIndex?
    private(set) var loading = false
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// Short confirmation shown at the bottom ("Added 3 photos to Sicily").
    var toast: String?
    private(set) var byID: [String: Int] = [:]
    /// The values the grid's filter chips offer (years, places, cameras…).
    private(set) var facets = PhotoFacets(photos: [])
    /// Tags, colours, flags and categories (absent until the indexing pipeline publishes them).
    private(set) var extras = PhotoManifestExtras.empty
    private(set) var categories: [PhotoCategory] = []
    /// Category key (lower-cased text) → photo indices, newest first: tags, colours and flags alike.
    @ObservationIgnored private(set) var members: [String: [Int]] = [:]
    private(set) var places: [PhotoPlaceSpot] = []
    /// Photos the phone saw arrive after its first sync, newest arrival first (else the newest captures).
    private(set) var recent: [Int] = []
    /// The Library's quick filter (All Items, Favorites, Photos, Videos, No Date).
    var libraryFilter = PhotoFilter() {
        didSet { if libraryFilter != oldValue { rebuildLibrary() } }
    }
    /// The Library in display order: oldest at the top, newest at the bottom.
    private(set) var libraryOrder: [Int] = []
    private(set) var monthCards: [PhotoMonthCard] = []
    private(set) var yearCards: [PhotoYearCard] = []
    /// The photo the viewer shows (grids keep it in view so the zoom transition returns to its cell).
    var viewerFocus: String?
    /// Large key photos (Years cards), decoded from the originals.
    @ObservationIgnored let keyImages = NSCache<NSString, UIImage>()

    @ObservationIgnored let store: PhotoLibraryStore
    @ObservationIgnored let data: PhotoDataCache
    @ObservationIgnored let thumbs: PhotoThumbnails
    let originals: PhotoOriginals
    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private let seenURL: URL
    /// The manifest as published (deleted photos included): re-applied after a delete.
    @ObservationIgnored private var published: PhotoManifest?
    @ObservationIgnored private var rebuildGeneration = 0
    @ObservationIgnored private var viewersOpen = 0
    @ObservationIgnored private var reapplyWhenViewerCloses = false

    init(documents: URL, stateDirectory: URL, transport: any HTTPTransport) {
        seenURL = stateDirectory.appendingPathComponent("photos-seen.json")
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
        let before = library.deleted
        library = await store.state()
        if library.deleted != before { await reapply() }
    }

    /// Builds everything again from the published manifest (after photos were deleted).
    func reapply() async {
        if let published { await apply(published) }
    }

    /// After a delete: library.json changed (deleted ids, favorites, albums), the grids drop the photos. While a viewer
    /// is open (it holds positions in `photos`) the rebuild waits until it closes; the viewer drops the photo itself.
    func didDelete(_ any: Bool) async {
        library = await store.state()
        guard any else { return rebuildLibrary() }
        if viewersOpen > 0 { reapplyWhenViewerCloses = true } else { await reapply() }
    }

    func viewerAppeared() { viewersOpen += 1 }

    func viewerDisappeared() async {
        viewersOpen = max(0, viewersOpen - 1)
        guard viewersOpen == 0, reapplyWhenViewerCloses else { return }
        reapplyWhenViewerCloses = false
        await reapply()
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

    /// Shows a manifest without the photos Andrea deleted (library.json `deleted`); ids the manifest no longer lists
    /// (the PC pruned them) are forgotten.
    private func apply(_ raw: PhotoManifest) async {
        published = raw
        let listed = Set(raw.photos.map(\.id))
        if library.deleted.contains(where: { !listed.contains($0) }) {
            let prune: @Sendable (inout PhotoLibraryState) -> Void = { _ = $0.pruneDeleted(manifestIDs: listed) }
            try? await store.update(prune)
            library = await store.state()
        }
        let hidden = Set(library.deleted)
        let m = raw.hiding(hidden)
        // The O(n) tables are built off the main thread (no hitch while the grid scrolls).
        let list = m.photos
        let built = await Task.detached(priority: .userInitiated) {
            (Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }),
             PhotoGrid.sections(list), PhotoFacets(photos: list))
        }.value
        photos = m.photos
        clusters = m.clusters
        byID = built.0
        sections = built.1
        facets = built.2
        if libraryFilter.isEmpty { rebuildLibrary() }
        await store.setKnownIDs(Set(m.photos.map(\.id)))
        let extras = PhotoManifestExtras(manifest: m)
        let all = m.photos
        let derived = await Task.detached(priority: .userInitiated) { PhotoDerived.build(photos: all, extras: extras) }.value
        self.extras = extras
        members = derived.members
        categories = derived.categories
        places = derived.places
        let seenURL = self.seenURL
        let ids = all.map(\.id)
        let arrivals = await Task.detached(priority: .utility) { PhotoSeen.update(seenURL, ids: ids) }.value
        let recentIDs = arrivals.compactMap { id, t in byID[id].map { (i: $0, t: t) } }
            .sorted { $0.t != $1.t ? $0.t > $1.t : $0.i < $1.i }.map(\.i)
        recent = recentIDs.isEmpty ? Array(all.indices.prefix(100)) : recentIDs
        let vectors = raw.vectors(await data.embeddings(expected: raw.photos.count), hiding: hidden, dim: 512)
        let vocab = await data.vocab()
        let photos = m.photos
        index = await Task.detached(priority: .userInitiated) {
            PhotoSearchIndex(photos: photos, vectors: vectors, vocab: vocab?.entries ?? [], vocabVectors: vocab?.vectors,
                             dim: vocab?.dim ?? 512)
        }.value
        rebuildLibrary()
    }

    // MARK: Library (All, Months, Years)

    /// Rebuilds the Library's order and its Months/Years cards (after a manifest, a filter or a favorite change), off
    /// the main thread; a newer rebuild supersedes an older one still running.
    func rebuildLibrary() {
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let input = LibraryBuild.Input(photos: photos, filter: libraryFilter, index: index, library: library,
                                       favorites: favoriteIDs)
        Task {
            let state = photoSignposter.beginInterval("library.rebuild")
            let out = await Task.detached(priority: .userInitiated) { LibraryBuild.make(input) }.value
            photoSignposter.endInterval("library.rebuild", state)
            guard generation == self.rebuildGeneration else { return }
            if libraryOrder != out.order { libraryOrder = out.order }
            if monthCards != out.months { monthCards = out.months }
            if yearCards != out.years { yearCards = out.years }
        }
    }

    // MARK: Collections

    /// The photos of a collection, newest first.
    func indices(for route: PhotosRoute) -> [Int] {
        switch route {
        case .favorites: return indices(PhotoFilter(favorites: true))
        case .videos: return photos.indices.filter { photos[$0].isVideo }
        case .recent: return recent
        case .undated: return photos.indices.filter { photos[$0].taken == nil }
        case .album(let id): return indices(PhotoFilter(album: id))
        case .person(let c): return indices(PhotoFilter(person: c))
        case .place(let p): return photos.indices.filter { photos[$0].place == p }
        case .country(let c): return photos.indices.filter { photos[$0].country == c }
        case .category(let t): return members[t.lowercased()] ?? []
        case .camera(let c): return photos.indices.filter { photos[$0].cam == c }
        case .search(let q, let f): return q.isEmpty ? indices(f) : []
        case .allAlbums, .allPeople, .places, .categoryGroup: return []
        }
    }

    func category(_ t: String) -> PhotoCategory? {
        let k = t.lowercased()
        return categories.first { $0.key == k }
    }

    func categories(in group: String) -> [PhotoCategory] {
        categories.filter { $0.group == group }
    }

    func person(_ cluster: Int) -> Person? {
        let e = library.effectiveCluster(cluster)
        return people.first { $0.cluster == e }
    }

    func photo(_ id: String) -> PhotoEntry? { byID[id].map { photos[$0] } }

    func isFavorite(_ id: String) -> Bool { favoriteIDs.contains(id) }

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
            rebuildLibrary()
            if let toast { self.toast = toast }
        } catch {
            self.toast = error.localizedDescription
        }
    }

    func setFavorite(_ ids: [String], _ on: Bool) async {
        await change { $0.setFavorite(ids, on) }
    }

    func toggleFavorite(_ id: String) async {
        await setFavorite([id], !isFavorite(id))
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

/// The Library's order and Months/Years cards, computed from a snapshot off the main thread.
enum LibraryBuild {
    struct Input: Sendable {
        let photos: [PhotoEntry]
        let filter: PhotoFilter
        let index: PhotoSearchIndex?
        let library: PhotoLibraryState
        let favorites: Set<String>
    }

    struct Output: Sendable {
        let order: [Int]
        let months: [PhotoMonthCard]
        let years: [PhotoYearCard]
    }

    static func make(_ input: Input) -> Output {
        let photos = input.photos
        let base = input.filter.isEmpty ? Array(photos.indices)
            : (input.index?.search("", library: input.library, filter: input.filter).map(\.index) ?? [])
        let sections = PhotoGrid.sections(photos, indices: base).filter { $0.year != nil }
        let months = sections.reversed().map { sec in
            PhotoMonthCard(id: sec.id, year: sec.year ?? 0, month: sec.month ?? 1, key: keyPhoto(sec.indices, input),
                           indices: sec.indices, places: topCities(sec.indices, photos, limit: 3))
        }
        var years: [PhotoYearCard] = []
        for card in months {
            if years.last?.year == card.year {
                years[years.count - 1].months.append(card)
            } else {
                years.append(PhotoYearCard(year: card.year, months: [card]))
            }
        }
        years = years.map { y in
            var y = y
            let all = y.months.reversed().flatMap(\.indices)
            y.key = keyPhoto(all, input)
            y.count = all.count
            y.places = topCities(all, photos, limit: 3)
            return y
        }
        return Output(order: base.reversed(), months: months, years: years)
    }

    /// Favorite > titled > with faces > a photo rather than a video; ties go to the middle of the period.
    private static func keyPhoto(_ list: [Int], _ input: Input) -> Int {
        guard !list.isEmpty else { return 0 }
        let mid = list.count / 2
        var best = list[mid]
        var bestScore = -1.0
        for (n, i) in list.enumerated() {
            let p = input.photos[i]
            var s = 0.0
            if input.favorites.contains(p.id) { s += 8 }
            if input.library.meta[p.id]?.title?.isEmpty == false { s += 3 }
            s += Double(min(p.faces.count, 3)) * 0.6
            if !p.isVideo { s += 1 }
            if p.hasThumbnail { s += 2 }
            s -= Double(abs(n - mid)) / Double(max(list.count, 1))
            if s > bestScore {
                bestScore = s
                best = i
            }
        }
        return best
    }

    private static func topCities(_ list: [Int], _ photos: [PhotoEntry], limit: Int) -> [String] {
        var counts: [String: Int] = [:]
        for i in list { if let c = photos[i].city { counts[c, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }
}

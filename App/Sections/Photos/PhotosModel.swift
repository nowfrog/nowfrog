import SwiftUI
import NowfrogCore

/// Library › Photos: the archive the PC publishes (manifest, thumbnail packs, embeddings, vocabulary on R2 through the
/// nowfrog Worker) plus Andrea's own data (`Documents/Photos/library.json`: favorites, titles, albums, people names).
/// Originals come from Google Drive (`PhotoOriginals`). Nothing here is indexed for search, Spotlight, Siri or Today.
@MainActor @Observable
final class PhotosModel {
    private(set) var photos: [PhotoEntry] = []
    /// Bumped each time `photos` is rebuilt: positions taken before (an open viewer's) must be looked up again.
    private(set) var photosGeneration = 0
    /// Photos deleted while a viewer was open: still in `photos` (the rebuild waits until the viewer closes), but the
    /// grids already leave them out.
    private(set) var unappliedDeletes: Set<String> = []
    private(set) var clusters: [PhotoCluster] = []
    private(set) var sections: [PhotoMonthSection] = []
    private(set) var library = PhotoLibraryState() {
        didSet {
            if library.favorites != oldValue.favorites { favoriteIDs = Set(library.favorites) }
            if library.people != oldValue.people || library.merges != oldValue.merges { rebuildPeople() }
            if library.favorites != oldValue.favorites || library.deleted != oldValue.deleted
                || library.keptSimilar != oldValue.keptSimilar { rebuildSimilar() }
        }
    }
    /// The favorites as a set: `isFavorite` is asked per cell and per photo when choosing key photos.
    private(set) var favoriteIDs: Set<String> = []
    private(set) var index: PhotoSearchIndex?
    private(set) var loading = false
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// Short confirmation shown at the bottom ("Added 3 photos to Sicily").
    var toast: String?
    /// A long job on several photos (deleting, restoring): shown with a bar and Stop in place of the toast.
    private(set) var work: PhotoWork?
    /// Stop was pressed: the job ends after the photo it is on.
    private(set) var stopping = false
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
    /// The newest video and the newest undated file (the Pinned tiles' covers), found once per manifest.
    private(set) var pinned = PhotoPinned()
    /// Face clusters with merged ones folded in, named first then by size: kept here (rebuilt when clusters, names or
    /// merges change) rather than recomputed by every view that reads it.
    private(set) var people: [Person] = []
    /// Groups of near duplicates still to look at (Collections › Duplicates), newest first.
    private(set) var similar: [PhotoSimilarGroup] = []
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
    /// Andrea's edits (`Documents/Photos/edits`), by photo id: shown at once, written to Drive by `editSync`.
    var edits: [String: PhotoEdit] = [:]
    /// Edits still to be written to Google Drive, and why they wait (nil while it goes well).
    var editsWaiting = 0
    var editSyncProblem: String?
    @ObservationIgnored let editStore: PhotoEditStore
    @ObservationIgnored var editSync: PhotoEditSync?
    /// manifest index of each photo id in `published` (the manifest as published, no overlay).
    @ObservationIgnored var publishedIndex: [String: Int] = [:]
    @ObservationIgnored let editsAppliedURL: URL

    @ObservationIgnored let store: PhotoLibraryStore
    @ObservationIgnored let data: PhotoDataCache
    @ObservationIgnored let thumbs: PhotoThumbnails
    let originals: PhotoOriginals
    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private let seenURL: URL
    /// The manifest as the PC made it: re-applied after a delete, a restore or an edit.
    @ObservationIgnored private var fetched: PhotoManifest?
    /// The same with the restored photos it does not list yet (deleted photos included).
    @ObservationIgnored private(set) var published: PhotoManifest?
    @ObservationIgnored private var rebuildGeneration = 0
    @ObservationIgnored var viewersOpen = 0
    @ObservationIgnored var reapplyWhenViewerCloses = false

    init(documents: URL, stateDirectory: URL, transport: any HTTPTransport) {
        seenURL = stateDirectory.appendingPathComponent("photos-seen.json")
        editsAppliedURL = stateDirectory.appendingPathComponent("photos-edits-applied.json")
        editStore = PhotoEditStore(directory: documents.appendingPathComponent("Photos", isDirectory: true))
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog-photos", isDirectory: true)
        store = PhotoLibraryStore(directory: documents.appendingPathComponent("Photos", isDirectory: true))
        data = PhotoDataCache(directory: caches)
        thumbs = PhotoThumbnails(packsDirectory: caches.appendingPathComponent("packs", isDirectory: true))
        originals = PhotoOriginals(cacheDirectory: caches.appendingPathComponent("originals", isDirectory: true),
                                   stateDirectory: stateDirectory, transport: transport)
        editSync = PhotoEditSync(store: editStore, drive: LiveEditDrive(originals: originals)) { [weak self] e in
            guard let self else { throw GoogleDriveError.notConnected }
            return try await self.renderForUpload(e)
        }
        originals.onConnected = { [weak self] in self?.syncEdits() }
    }

    func start() {
        Task {
            library = await store.state()
            edits = await editStore.all()
            await loadCached()
            await refresh()
            await expireTrash()
        }
    }

    func becameActive() {
        Task {
            await refresh()
            syncEdits()
            await expireTrash()
        }
    }

    /// The index as the phone already has it (library.json and the cached manifest), for the Wrapped: nothing is fetched.
    func prepareForWrapped() async {
        guard !loadedOnce, photos.isEmpty else { return }
        library = await store.state()
        await loadCached()
    }

    /// Re-reads library.json (a backup restore, Claude's commands).
    func reloadLibrary() async {
        await store.reload()
        await editStore.reload()
        let before = library.deleted, restoredBefore = library.restored
        library = await store.state()
        let editsBefore = edits
        edits = await editStore.all()
        if library.deleted != before || library.restored != restoredBefore || edits != editsBefore { await reapply() }
    }

    /// Builds everything again from the published manifest (after photos were deleted).
    func reapply() async {
        if let fetched { await apply(fetched) }
    }

    /// After a delete: library.json changed (deleted ids, favorites, albums), the grids drop the photos. While a viewer
    /// is open (it holds positions in `photos`) the rebuild waits until it closes; the viewer drops the photo itself.
    func didDelete(_ ids: [String]) async {
        library = await store.state()
        guard !ids.isEmpty else { return rebuildLibrary() }
        if viewersOpen > 0 {
            unappliedDeletes.formUnion(ids)
            reapplyWhenViewerCloses = true
        } else {
            await reapply()
        }
    }

    /// The step a long job calls before each photo: shows "<verb> 3 of 40" (from two photos up) and says whether to go on.
    func step(_ verb: String) -> PhotoStep {
        { done, total in await self.report(verb, done, total) }
    }

    private func report(_ verb: String, _ done: Int, _ total: Int) -> Bool {
        if total > 1, !stopping { work = PhotoWork(verb: verb, done: done, total: total) }
        return !stopping
    }

    func stopWork() {
        guard work != nil else { return }
        stopping = true
    }

    func endWork() {
        work = nil
        stopping = false
    }

    /// The stored state again, after Recently Deleted changed it (nothing to re-filter: those photos are hidden already).
    func refreshLibrary() async {
        library = await store.state()
    }

    /// Restored photos show again (and a grid waiting for its rebuild stops hiding them).
    func didRestore(_ ids: [String]) async {
        library = await store.state()
        unappliedDeletes.subtract(ids)
        await reapply()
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
    /// (the PC pruned them) are forgotten. Nothing O(n) runs on the main actor: the grid's data (photos, ids, the
    /// Library's order and cards) is built first in one background pass and published together, so the Library can
    /// draw; the Collections data, Recently Added and the search index follow in the background.
    private func apply(_ fetched: PhotoManifest) async {
        let signpost = photoSignposter.beginInterval("photos.apply")
        defer { photoSignposter.endInterval("photos.apply", signpost) }
        self.fetched = fetched
        // Photos restored from Recently Deleted that the PC does not list yet are added from the phone's own copy.
        var raw = fetched
        var addedRows: [Int?]?
        if !library.restored.isEmpty {
            let copies = library.restored.map(\.entry)
            let (listed, all) = await Task.detached(priority: .userInitiated) {
                (Set(fetched.photos.map(\.id)), fetched.adding(copies))
            }.value
            raw = all.manifest
            addedRows = all.rows
            let generated = fetched.generatedDate
            let prune: @Sendable (inout PhotoLibraryState) -> Void = {
                _ = $0.pruneRestored(manifestIDs: listed, generated: generated, now: Date())
            }
            try? await store.update(prune)
            library = await store.state()
        }
        let rows = addedRows
        published = raw
        if !library.deleted.isEmpty {
            let deleted = library.deleted
            let stale = await Task.detached(priority: .userInitiated) { () -> Set<String>? in
                let listed = Set(raw.photos.map(\.id))
                return deleted.contains(where: { !listed.contains($0) }) ? listed : nil
            }.value
            if let listed = stale {
                let prune: @Sendable (inout PhotoLibraryState) -> Void = { _ = $0.pruneDeleted(manifestIDs: listed) }
                try? await store.update(prune)
                library = await store.state()
            }
        }
        // Copies deleted by the PC script: their favorites, titles and albums pass to the photo that stayed.
        var check = library
        if check.applyMerged(raw.merged) {
            let merged = raw.merged
            let move: @Sendable (inout PhotoLibraryState) -> Void = { _ = $0.applyMerged(merged) }
            try? await store.update(move)
            library = await store.state()
        }
        let hidden = Set(library.deleted)

        // 1. What the Library needs to draw.
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let filter = libraryFilter, lib = library, favorites = favoriteIDs, edits = self.edits
        let first = await Task.detached(priority: .userInitiated) {
            () -> (PhotoManifest, [String: Int], LibraryBuild.Output?, [Int]?, [String: Int]) in
            let (m, order) = raw.hiding(hidden).overlaying(edits)
            let ids = Dictionary(m.photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            let rawIDs = Dictionary(raw.photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            // A filtered Library needs the search index (built below); unfiltered, the order is the manifest's.
            let out = filter.isEmpty
                ? LibraryBuild.make(LibraryBuild.Input(photos: m.photos, filter: filter, index: nil, library: lib, favorites: favorites))
                : nil
            return (m, ids, out, order, rawIDs)
        }.value
        let m = first.0
        let order = first.3
        publishedIndex = first.4
        editsApplied(raw)
        photos = m.photos
        clusters = m.clusters
        byID = first.1
        photosGeneration &+= 1
        if !unappliedDeletes.isEmpty { unappliedDeletes = unappliedDeletes.filter { first.1[$0] != nil } }
        rebuildPeople()
        rebuildSimilar()
        if let out = first.2 {
            if generation == rebuildGeneration {
                if libraryOrder != out.order { libraryOrder = out.order }
                if monthCards != out.months { monthCards = out.months }
                if yearCards != out.years { yearCards = out.years }
            } else {
                rebuildLibrary()  // a favorite changed meanwhile: build again from the new photos
            }
        }
        warmNewest()
        originals.prefetch.setLibrary(m.photos)

        // 2. Collections: sections, facets, categories, places, pinned covers.
        let list = m.photos
        let second = await Task.detached(priority: .userInitiated) {
            () -> ([PhotoMonthSection], PhotoFacets, PhotoManifestExtras, PhotoDerived, PhotoPinned, Set<String>) in
            let extras = PhotoManifestExtras(manifest: m)
            return (PhotoGrid.sections(list), PhotoFacets(photos: list), extras, PhotoDerived.build(photos: list, extras: extras),
                    PhotoPinned(list), Set(list.map(\.id)))
        }.value
        sections = second.0
        facets = second.1
        extras = second.2
        members = second.3.members
        categories = second.3.categories
        places = second.3.places
        pinned = second.4
        await store.setKnownIDs(second.5)

        // 3. Recently Added (the phone's own arrival dates) and the search index.
        let seenURL = self.seenURL
        let byID = self.byID
        let recentIDs = await Task.detached(priority: .utility) { () -> [Int] in
            let arrivals = PhotoSeen.update(seenURL, ids: list.map(\.id))
            return arrivals.compactMap { id, t in byID[id].map { (i: $0, t: t) } }
                .sorted { $0.t != $1.t ? $0.t > $1.t : $0.i < $1.i }.map(\.i)
        }.value
        recent = recentIDs.isEmpty ? Array(list.indices.prefix(100)) : recentIDs
        let embeddings = await data.embeddings(expected: fetched.photos.count)
        let vocab = await data.vocab()
        index = await Task.detached(priority: .userInitiated) {
            let vectors = PhotoManifest.vectors(raw.vectors(PhotoManifest.vectors(embeddings, rows: rows, dim: 512), hiding: hidden, dim: 512), order: order, dim: 512)
            return PhotoSearchIndex(photos: list, vectors: vectors, vocab: vocab?.entries ?? [], vocabVectors: vocab?.vectors,
                                    dim: vocab?.dim ?? 512)
        }.value
        if !libraryFilter.isEmpty { rebuildLibrary() }
    }

    /// Decodes the newest screenful of the Library at the size its cells will ask for, so opening Photos draws the
    /// grid's first frame from memory (the packs are on disk; this runs at utility priority after a manifest).
    private func warmNewest() {
        guard !libraryOrder.isEmpty else { return }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let screen = scene?.screen.bounds.size ?? CGSize(width: 393, height: 852)
        let scale = scene?.screen.scale ?? 3
        let stored = UserDefaults.standard.integer(forKey: "photos.columns")
        let cols = PhotoGridLayout.steps.min { abs($0 - (stored == 0 ? 5 : stored)) < abs($1 - (stored == 0 ? 5 : stored)) } ?? 5
        let side = (screen.width - CGFloat(cols - 1) * PhotoGridLayout.spacing) / CGFloat(cols)
        let count = (Int(screen.height / max(side, 1)) + 2) * cols
        let entries = libraryOrder.suffix(count).reversed().compactMap { photos.indices.contains($0) ? photos[$0] : nil }
        thumbs.prefetch(entries, maxPixel: PhotoThumbnails.bucket(side * scale))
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
        Self.indices(for: route, photos: photos, index: index, library: library, members: members, recent: recent)
    }

    /// The same, computed off the main thread (a collection screen asks while its push animates).
    func indicesInBackground(for route: PhotosRoute) async -> [Int] {
        let photos = self.photos, index = self.index, library = self.library, members = self.members, recent = self.recent
        return await Task.detached(priority: .userInitiated) {
            PhotosModel.indices(for: route, photos: photos, index: index, library: library, members: members, recent: recent)
        }.value
    }

    nonisolated private static func indices(for route: PhotosRoute, photos: [PhotoEntry], index: PhotoSearchIndex?,
                                            library: PhotoLibraryState, members: [String: [Int]], recent: [Int]) -> [Int] {
        func filtered(_ f: PhotoFilter) -> [Int] { index?.search("", library: library, filter: f).map(\.index) ?? [] }
        switch route {
        case .favorites: return filtered(PhotoFilter(favorites: true))
        case .videos: return photos.indices.filter { photos[$0].isVideo }
        case .recent: return recent
        case .undated: return photos.indices.filter { photos[$0].taken == nil }
        case .album(let id): return filtered(PhotoFilter(album: id))
        case .person(let c): return filtered(PhotoFilter(person: c))
        case .place(let p): return photos.indices.filter { photos[$0].place == p }
        case .country(let c): return photos.indices.filter { photos[$0].country == c }
        case .category(let t): return members[t.lowercased()] ?? []
        case .camera(let c): return photos.indices.filter { photos[$0].cam == c }
        case .search(let q, let f): return q.isEmpty ? filtered(f) : []
        case .allAlbums, .allPeople, .places, .categoryGroup, .duplicates, .recentlyDeleted: return []
        }
    }

    /// The cover of a Pinned tile (the newest photo of it), without filtering the library.
    func pinnedCover(_ route: PhotosRoute) -> PhotoEntry? {
        if route == .recentlyDeleted { return library.trash.last?.entry }
        let i: Int?
        switch route {
        case .favorites: i = favoriteIDs.compactMap { byID[$0] }.min()
        case .recent: i = recent.first
        case .videos: i = pinned.video
        case .undated: i = pinned.undated
        case .duplicates: i = similar.first.flatMap { byID[$0.best] }
        default: i = nil
        }
        return i.flatMap { photos.indices.contains($0) ? photos[$0] : nil }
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

    // MARK: Duplicates

    private func rebuildSimilar() {
        let list = PhotoSimilarGroup.groups(published?.similar ?? [], library: library) { byID[$0] != nil }
        if list != similar { similar = list }
    }

    /// Keep All: the group is never offered again (unless it gains a photo).
    func keepSimilar(_ ids: [String]) async {
        await change("Kept all \(ids.count)") { $0.keepSimilar(ids) }
    }

    /// After Keep Best: what the deleted photos had in the app passes to the one that stays.
    func inherit(_ deleted: [String], by keep: String, from before: PhotoLibraryState) async {
        await change { $0.inherit(deleted, by: keep, from: before) }
    }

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
    private func rebuildPeople() {
        var counts: [Int: Int] = [:]
        var cover: [Int: String] = [:]
        for c in clusters {
            let e = library.effectiveCluster(c.c)
            counts[e, default: 0] += c.n
            if cover[e] == nil || e == c.c, let cv = c.cover { cover[e] = cv }
        }
        let list = counts.map { Person(cluster: $0.key, name: library.personName($0.key), count: $0.value, cover: cover[$0.key]) }
            .sorted { a, b in
                if (a.name == nil) != (b.name == nil) { return a.name != nil }
                if a.count != b.count { return a.count > b.count }
                return a.cluster < b.cluster
            }
        if list != people { people = list }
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

/// The covers of the Pinned tiles that need a scan of the library (newest first = lowest index).
struct PhotoPinned: Sendable, Equatable {
    var video: Int?
    var undated: Int?

    init() {}

    init(_ photos: [PhotoEntry]) {
        video = photos.firstIndex { $0.isVideo }
        undated = photos.firstIndex { $0.taken == nil }
    }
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

/// "Deleting 37 of 200": the photo being worked on (1-based) of the total.
struct PhotoWork: Equatable {
    let verb: String
    let done: Int
    let total: Int

    var text: String { "\(verb) \(min(done + 1, total).formatted()) of \(total.formatted())…" }
}

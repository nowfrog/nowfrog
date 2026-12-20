import SwiftUI
import MapKit
import NowfrogCore

// MARK: - Collections page

/// Collections, as in Photos: People & Pets, Places (map), Albums, Pinned (Favorites, Recently Added, Videos, No Date),
/// the categories the index found (Things, Scenes, Food, Animals, Nature, Events, Activities, Colors, Types) and the
/// cameras. Every header opens the whole list; every tile opens its photos.
struct PhotoCollectionsPage: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var page: PhotosPage
    /// The bars' insets: the page runs edge to edge behind them.
    let insets: EdgeInsets
    /// False until the swipe that opens the page has come to rest: building a live map would stall it.
    let showsMap: Bool
    @State private var newAlbum = false
    @State private var albumName = ""

    private var model: PhotosModel { env.photos }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if model.photos.isEmpty && !model.loadedOnce {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                }
                people
                places
                albums
                pinned
                ForEach(PhotoCategory.groups, id: \.id) { g in
                    categoryRow(g.id, g.title)
                }
                cameras
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        // Clear bars exactly where the real ones are: the rows scroll clear of them and get their soft edge.
        .safeAreaBar(edge: .top, spacing: 0) { Color.clear.frame(height: insets.top).allowsHitTesting(false) }
        .safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: insets.bottom).allowsHitTesting(false) }
        .refreshable { await model.refresh() }
        .alert("New Album", isPresented: $newAlbum) {
            TextField("Name", text: $albumName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let n = albumName
                Task { await model.createAlbum(n) }
            }
        }
    }

    @ViewBuilder
    private var people: some View {
        let list = Array(model.people.prefix(24))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                PhotoSectionHeader(title: "People & Pets", route: .allPeople)
                    .accessibilityAction(named: PhotosPage.collections.switchTitle) { page = .library }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(list) { p in
                            NavigationLink(value: PhotosRoute.person(p.cluster)) {
                                PersonCell(person: p, size: 78)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private var places: some View {
        if model.places.contains(where: { $0.lat != nil }) {
            VStack(alignment: .leading, spacing: 12) {
                PhotoSectionHeader(title: "Places", route: .places)
                    .accessibilityAction(named: PhotosPage.collections.switchTitle) { page = .library }
                NavigationLink(value: PhotosRoute.places) {
                    Group {
                        if showsMap {
                            PhotoPlacesMap(limit: 40, interactive: false)
                        } else {
                            Color(.secondarySystemFill)
                        }
                    }
                    .frame(height: 210)
                    .clipShape(.rect(cornerRadius: 24, style: .continuous))
                    .contentShape(.rect(cornerRadius: 24, style: .continuous))
                }
                .buttonStyle(PhotoCardPressStyle())
                .padding(.horizontal, 16)
            }
        }
    }

    private var albums: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PhotoSectionHeader(title: "Albums", route: .allAlbums)
                    .accessibilityAction(named: PhotosPage.collections.switchTitle) { page = .library }
                Spacer()
                Button {
                    albumName = ""
                    newAlbum = true
                } label: {
                    Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 34, height: 34)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(.trailing, 20)
                .accessibilityLabel("New Album")
            }
            if model.library.albums.isEmpty {
                Text("Make an album from a selection, or with +.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(model.library.albums) { a in
                            NavigationLink(value: PhotosRoute.album(a.id)) {
                                PhotoCollectionTile(cover: a.coverID.flatMap(model.photo), title: a.name, count: a.photos.count,
                                                    symbol: "rectangle.stack", size: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var pinned: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pinned").font(.title2.weight(.bold)).padding(.horizontal, 20)
                    .accessibilityAction(named: PhotosPage.collections.switchTitle) { page = .library }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    pinTile(.favorites, "Favorites", "heart.fill", model.library.favorites.count)
                    pinTile(.recent, "Recently Added", "clock.fill", model.recent.count)
                    if model.facets.videos > 0 { pinTile(.videos, "Videos", "video.fill", model.facets.videos) }
                    if model.facets.undated > 0 { pinTile(.undated, "No Date", "calendar.badge.exclamationmark", model.facets.undated) }
                    if !model.similar.isEmpty { pinTile(.duplicates, "Duplicates", "square.on.square", model.similar.count) }
                    if !model.library.trash.isEmpty { pinTile(.recentlyDeleted, "Recently Deleted", "trash", model.library.trash.count) }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func pinTile(_ route: PhotosRoute, _ title: String, _ symbol: String, _ count: Int) -> some View {
        let first = model.pinnedCover(route)
        return NavigationLink(value: route) {
            PhotoCollectionTile(cover: first, title: title, count: count, symbol: symbol, size: 150, badge: symbol)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func categoryRow(_ group: String, _ title: String) -> some View {
        let list = Array(model.categories(in: group).prefix(16))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                PhotoSectionHeader(title: title, route: .categoryGroup(group))
                    .accessibilityAction(named: PhotosPage.collections.switchTitle) { page = .library }
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(list) { c in
                            NavigationLink(value: PhotosRoute.category(c.t)) {
                                PhotoCategoryTile(category: c, size: 128)
                            }
                            .buttonStyle(PhotoCardPressStyle())
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private var cameras: some View {
        let list = model.facets.cameras
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cameras").font(.title2.weight(.bold)).padding(.horizontal, 20)
                    .accessibilityAction(named: PhotosPage.collections.switchTitle) { page = .library }
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.value) { n, c in
                        NavigationLink(value: PhotosRoute.camera(c.value)) {
                            HStack(spacing: 12) {
                                Image(systemName: c.value.localizedCaseInsensitiveContains("iphone") ? "iphone" : "camera")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26)
                                Text(c.value).lineLimit(1)
                                Spacer()
                                Text(c.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if n < list.count - 1 { Divider().padding(.leading, 54) }
                    }
                }
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }
}

/// "People & Pets ›": a section title that opens the whole list.
struct PhotoSectionHeader: View {
    let title: String
    let route: PhotosRoute

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: 5) {
                Text(title).font(.title2.weight(.bold))
                Image(systemName: "chevron.right").font(.headline.weight(.bold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .accessibilityHint("Shows all")
    }
}

/// A square cover with the collection's name and count under it (albums, pinned).
struct PhotoCollectionTile: View {
    let cover: PhotoEntry?
    let title: String
    let count: Int?
    let symbol: String
    var size: CGFloat = 150
    /// A small glyph over the cover (Favorites' heart).
    var badge: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .frame(width: size, height: size)
                .overlay {
                    if let cover {
                        PhotoThumb(entry: cover)
                    } else {
                        ZStack {
                            Rectangle().fill(Color(.secondarySystemFill))
                            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let badge, cover != nil {
                        Image(systemName: badge)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.4), radius: 3)
                            .padding(10)
                    }
                }
                .clipShape(.rect(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let count { Text(count.formatted()).font(.footnote).foregroundStyle(.secondary).monospacedDigit() }
            }
            .frame(width: size, alignment: .leading)
        }
    }
}

/// A category: its cover with the name over it.
struct PhotoCategoryTile: View {
    @Environment(AppEnvironment.self) private var env
    let category: PhotoCategory
    var size: CGFloat = 128

    var body: some View {
        let cover = category.cover.flatMap(env.photos.photo)
        let swatch = category.group == "colors" ? PhotoColorName.rgb(category.t) : nil
        Color.clear
            .frame(width: size, height: size)
            .overlay {
                if let cover { PhotoThumb(entry: cover) } else { Rectangle().fill(Color(.secondarySystemFill)) }
            }
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    if let swatch {
                        Circle().fill(Color(hex: swatch)).overlay(Circle().stroke(.white, lineWidth: 1.5)).frame(width: 12, height: 12)
                    }
                    Text(category.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                .foregroundStyle(.white)
                .padding(10)
            }
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect(cornerRadius: 16, style: .continuous))
            .accessibilityLabel("\(category.title), \(category.n) items")
    }
}

// MARK: - Routes

/// The screen of a route: a collection of photos, or a list of collections.
struct PhotoRouteScreen: View {
    let route: PhotosRoute

    var body: some View {
        switch route {
        case .allAlbums: PhotoAlbumsScreen()
        case .allPeople: PhotoPeopleScreen()
        case .places: PhotoPlacesScreen()
        case .duplicates: PhotoDuplicatesScreen()
        case .recentlyDeleted: PhotoRecentlyDeletedScreen()
        case .categoryGroup(let g): PhotoCategoryGroupScreen(group: g)
        default: PhotoCollectionScreen(route: route)
        }
    }
}

/// The photos of one collection (album, person, place, category, camera, favorites…), oldest at the top and opening
/// at the newest, with Select and the collection's own actions (name a person, rename an album…).
struct PhotoCollectionScreen: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let route: PhotosRoute
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var naming = false
    @State private var name = ""
    @State private var merging = false
    @State private var deleting = false
    @State private var results: [Int]?
    /// The collection's photos, computed when the route or the data changes (not on every render: a selection change
    /// must not re-filter the whole library on the main thread).
    @State private var computed: [Int]?

    private var model: PhotosModel { env.photos }

    private struct ListKey: Equatable {
        let route: PhotosRoute
        let photos: Int
        let indexed: Bool
        let categories: Int
        let recent: Int
        let library: PhotoLibraryState
    }

    private var listKey: ListKey {
        ListKey(route: route, photos: model.photos.count, indexed: model.index != nil, categories: model.categories.count,
                recent: model.recent.count, library: model.library)
    }

    private var isSearch: Bool {
        if case .search(let q, _) = route { return !q.isEmpty }
        return false
    }

    private var albumID: String? {
        if case .album(let id) = route { return id }
        return nil
    }

    private var person: Int? {
        if case .person(let c) = route { return c }
        return nil
    }

    private var list: [Int] {
        isSearch ? (results ?? []) : (computed ?? [])
    }

    var body: some View {
        let list = self.list
        Group {
            if isSearch && results == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !isSearch && computed == nil {
                Color.clear
            } else if list.isEmpty && person == nil {
                ContentUnavailableView("No Photos", systemImage: emptySymbol, description: Text(emptyText))
            } else {
                PhotoGridView(indices: list, selecting: $selecting, selection: $selection, anchorBottom: !isSearch) {
                    header
                }
            }
        }
        .navigationTitle(selecting ? PhotoSelectionBar.title(for: selection, model: model) : title)
        .navigationSubtitle(selecting || list.isEmpty ? "" : "\(list.count.formatted()) Item\(list.count == 1 ? "" : "s")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if selecting {
                PhotoSelectionBar(selection: $selection, selecting: $selecting, album: albumID)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) { PhotoToast() }
        .photoViewerHost()
        .task(id: [AnyHashable(route), AnyHashable(model.photos.count)]) {
            if case .search(let q, let f) = route, !q.isEmpty { results = await model.search(q, filter: f) }
        }
        .task(id: listKey) {
            // Off the main thread: the push animates while a person's or an album's photos are gathered.
            guard !isSearch else { return }
            let list = await model.indicesInBackground(for: route)
            guard !Task.isCancelled else { return }
            computed = Array(list.reversed())
        }
        .alert(person == nil ? "Rename Album" : "Name", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let n = name
                if let person { Task { await model.namePerson(person, n) } }
                if let albumID { Task { await model.renameAlbum(albumID, n) } }
            }
        }
        .sheet(isPresented: $merging) {
            if let person { PhotoMergePicker(cluster: person).environment(env) }
        }
        .confirmationDialog("Delete “\(title)”?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Album", role: .destructive) {
                if let albumID {
                    Task { await model.deleteAlbum(albumID) }
                    dismiss()
                }
            }
        } message: {
            Text("The photos stay in the library.")
        }
    }

    private var title: String {
        switch route {
        case .favorites: return "Favorites"
        case .videos: return "Videos"
        case .recent: return "Recently Added"
        case .undated: return "No Date"
        case .album(let id): return model.library.album(id)?.name ?? "Album"
        case .person(let c): return model.library.personName(c) ?? "Unnamed"
        case .place(let p): return PhotoFacetPicker.cityTitle(p)
        case .country(let c): return PhotoFacetPicker.countryName(c)
        case .category(let t): return model.category(t)?.title ?? PhotoCategory.display(t)
        case .camera(let c): return c
        case .search(let q, _): return q.isEmpty ? "Filtered" : "“\(q)”"
        default: return "Photos"
        }
    }

    private var emptySymbol: String {
        switch route {
        case .favorites: return "heart"
        case .album: return "rectangle.stack"
        case .videos: return "video"
        default: return "photo"
        }
    }

    private var emptyText: String {
        switch route {
        case .favorites: return "Tap the heart on a photo to add it here."
        case .album: return "Select photos and choose Add to Album."
        default: return "Nothing here yet."
        }
    }

    @ViewBuilder
    private var header: some View {
        switch route {
        case .person(let c):
            VStack(spacing: 10) {
                if let p = model.person(c), let id = p.cover, let e = model.photo(id) {
                    PhotoFaceThumb(entry: e, box: model.faceBox(c, in: e)).frame(width: 112, height: 112)
                }
                Button {
                    name = model.library.personName(c) ?? ""
                    naming = true
                } label: {
                    Text(model.library.personName(c) ?? "Add Name")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(model.library.personName(c) == nil ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        case .place(let p):
            if let spot = model.places.first(where: { $0.place == p }), let lat = spot.lat, let lon = spot.lon {
                Map(initialPosition: .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                                                latitudinalMeters: 8000, longitudinalMeters: 8000)),
                    interactionModes: []) {
                    Marker(spot.city, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
                }
                .frame(height: 170)
                .allowsHitTesting(false)
                .padding(.bottom, 1)
            }
        default:
            EmptyView()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(selecting ? "Done" : "Select") {
                withAnimation(.snappy) {
                    selecting.toggle()
                    selection = []
                }
            }
            .fontWeight(selecting ? .semibold : .regular)
        }
        if !selecting, let person {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Name…", systemImage: "pencil") {
                        name = model.library.personName(person) ?? ""
                        naming = true
                    }
                    Button("Merge With…", systemImage: "person.2") { merging = true }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("More")
            }
        }
        if !selecting, let albumID {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        name = model.library.album(albumID)?.name ?? ""
                        naming = true
                    }
                    Button("Delete Album", systemImage: "trash", role: .destructive) { deleting = true }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("More")
            }
        }
    }
}

// MARK: - Lists of collections

/// Every album: cover, name and count; create, rename, delete (the photos stay in the library).
struct PhotoAlbumsScreen: View {
    @Environment(AppEnvironment.self) private var env
    @State private var naming: AlbumNaming?
    @State private var deleting: PhotoAlbum?

    struct AlbumNaming: Identifiable {
        let id = UUID()
        var album: PhotoAlbum?
        var name: String
    }

    private var model: PhotosModel { env.photos }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], alignment: .leading, spacing: 18) {
                NavigationLink(value: PhotosRoute.favorites) {
                    PhotoCollectionTile(cover: model.library.favorites.first.flatMap(model.photo), title: "Favorites",
                                        count: model.library.favorites.count, symbol: "heart.fill", size: 160, badge: "heart.fill")
                }
                ForEach(model.library.albums) { album in
                    NavigationLink(value: PhotosRoute.album(album.id)) {
                        PhotoCollectionTile(cover: album.coverID.flatMap(model.photo), title: album.name, count: album.photos.count,
                                            symbol: "rectangle.stack", size: 160)
                    }
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") { naming = AlbumNaming(album: album, name: album.name) }
                        Button("Delete Album", systemImage: "trash", role: .destructive) { deleting = album }
                    }
                }
            }
            .buttonStyle(.plain)
            .padding()
        }
        .navigationTitle("Albums")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Album", systemImage: "plus") { naming = AlbumNaming(album: nil, name: "") }
            }
        }
        .alert(naming?.album == nil ? "New Album" : "Rename Album", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming?.name ?? "" }, set: { naming?.name = $0 }))
            Button("Cancel", role: .cancel) { naming = nil }
            Button("Save") {
                guard let n = naming else { return }
                let name = n.name
                Task {
                    if let a = n.album { await model.renameAlbum(a.id, name) } else { await model.createAlbum(name) }
                }
                naming = nil
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Album", role: .destructive) {
                if let a = deleting { Task { await model.deleteAlbum(a.id) } }
                deleting = nil
            }
        } message: {
            Text("The photos stay in the library.")
        }
    }
}

/// People: one circle per person (merged clusters folded in), named first; name and merge from the context menu.
struct PhotoPeopleScreen: View {
    @Environment(AppEnvironment.self) private var env
    @State private var naming: PhotosModel.Person?
    @State private var name = ""
    @State private var merging: PhotosModel.Person?

    var body: some View {
        let people = env.photos.people
        Group {
            if people.isEmpty {
                ContentUnavailableView("No People", systemImage: "person.2", description: Text("Faces appear here once the PC has indexed them."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 16)], spacing: 20) {
                        ForEach(people) { person in
                            NavigationLink(value: PhotosRoute.person(person.cluster)) {
                                PersonCell(person: person, size: 96)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(person.name == nil ? "Add Name…" : "Rename…", systemImage: "pencil") {
                                    name = person.name ?? ""
                                    naming = person
                                }
                                Button("Merge With…", systemImage: "person.2") { merging = person }
                            }
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("People & Pets")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Name", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let p = naming {
                    let n = name
                    Task { await env.photos.namePerson(p.cluster, n) }
                }
            }
        }
        .sheet(item: $merging) { p in PhotoMergePicker(cluster: p.cluster).environment(env) }
    }
}

struct PersonCell: View {
    @Environment(AppEnvironment.self) private var env
    let person: PhotosModel.Person
    var size: CGFloat = 84

    var body: some View {
        VStack(spacing: 6) {
            if let id = person.cover, let p = env.photos.photo(id) {
                PhotoFaceThumb(entry: p, box: env.photos.faceBox(person.cluster, in: p))
                    .frame(width: size, height: size)
            } else {
                Circle().fill(Color(.secondarySystemFill)).frame(width: size, height: size)
            }
            Text(person.name ?? "Add Name")
                .font(.footnote.weight(person.name == nil ? .regular : .semibold))
                .foregroundStyle(person.name == nil ? .secondary : .primary)
                .lineLimit(1)
                .frame(maxWidth: size + 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(person.name ?? "Unnamed person"), \(person.count) photos")
    }
}

/// Places on a map: the archive's places as thumbnails at their mean position. When there are many, nearby places
/// merge into one pin (by a grid that follows the zoom); tapping a merged pin zooms into it.
struct PhotoPlacesMap: View {
    @Environment(AppEnvironment.self) private var env
    var limit = 300
    var interactive = true
    var onPick: ((PhotoPlaceSpot) -> Void)?
    @State private var position: MapCameraPosition = .automatic
    @State private var span: MKCoordinateSpan?
    /// The region on screen once the camera has settled: only pins in or near it get an annotation (each one is a
    /// hosted view with a thumbnail decode), the rest of the world is built when it is scrolled to.
    @State private var region: MKCoordinateRegion?
    @State private var settled = false

    struct Pin: Identifiable {
        var id: String { cover.place }
        /// The place with the most photos: its thumbnail and name stand for the pin.
        let cover: PhotoPlaceSpot
        let spots: [PhotoPlaceSpot]
        let count: Int
        let coordinate: CLLocationCoordinate2D
    }

    var body: some View {
        let spots = Array(env.photos.places.filter { $0.lat != nil && $0.lon != nil }.prefix(limit))
        let pins = Self.visible(Self.cluster(spots, span: span), in: interactive ? region : nil)
        Map(position: $position, interactionModes: interactive ? .all : []) {
            ForEach(pins) { pin in
                Annotation(interactive ? pin.cover.city : "", coordinate: pin.coordinate) {
                    Button {
                        tap(pin)
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Group {
                                if let id = pin.cover.cover, let e = env.photos.photo(id) {
                                    PhotoThumb(entry: e)
                                } else {
                                    Color(.secondarySystemFill)
                                }
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(.rect(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white, lineWidth: 2))
                            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                            if interactive && pin.count > 1 {
                                Text(pin.count.formatted())
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor, in: .capsule)
                                    .offset(x: 8, y: -8)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .environment(env)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .onEnd) { ctx in
            // The first settled camera pins the position: with `.automatic` MapKit re-frames the map whenever the
            // annotations change, and the annotations follow the region (clusters, nearby pins only), so every
            // re-frame produced a new region, new pins and another re-frame — the main thread never got free and
            // opening the map froze the app.
            if !settled {
                settled = true
                position = .region(ctx.region)
            }
            guard Self.changed(region, ctx.region) else { return }
            span = ctx.region.span
            region = ctx.region
        }
    }

    private func tap(_ pin: Pin) {
        guard interactive, pin.spots.count > 1 else {
            onPick?(pin.cover)
            return
        }
        let lats = pin.spots.compactMap(\.lat), lons = pin.spots.compactMap(\.lon)
        guard let a = lats.min(), let b = lats.max(), let c = lons.min(), let d = lons.max() else { return }
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (a + b) / 2, longitude: (c + d) / 2),
                                        span: MKCoordinateSpan(latitudeDelta: max(0.02, (b - a) * 1.6),
                                                               longitudeDelta: max(0.02, (d - c) * 1.6)))
        withAnimation(.smooth(duration: 0.5)) { position = .region(region) }
    }

    /// Whether the camera moved enough (over 1% of the span, or zoomed over 1%) to rebuild the pins.
    static func changed(_ old: MKCoordinateRegion?, _ new: MKCoordinateRegion) -> Bool {
        guard let old else { return true }
        let dLat = max(old.span.latitudeDelta, 1e-6), dLon = max(old.span.longitudeDelta, 1e-6)
        return abs(old.center.latitude - new.center.latitude) > dLat * 0.01
            || abs(old.center.longitude - new.center.longitude) > dLon * 0.01
            || abs(old.span.latitudeDelta - new.span.latitudeDelta) > dLat * 0.01
            || abs(old.span.longitudeDelta - new.span.longitudeDelta) > dLon * 0.01
    }

    /// The pins inside `region` widened by half its size on every side (all of them before the camera settles).
    static func visible(_ pins: [Pin], in region: MKCoordinateRegion?) -> [Pin] {
        guard let region, pins.count > 30 else { return pins }
        let dLat = region.span.latitudeDelta, dLon = region.span.longitudeDelta
        guard dLat < 120, dLon < 240 else { return pins }
        let c = region.center
        return pins.filter { p in
            var dx = abs(p.coordinate.longitude - c.longitude)
            if dx > 180 { dx = 360 - dx }
            return abs(p.coordinate.latitude - c.latitude) <= dLat && dx <= dLon
        }
    }

    /// One pin per place when there are few; else places in the same cell of a grid (about 7 × 5 cells per screen)
    /// merge, weighted by their photo counts.
    static func cluster(_ spots: [PhotoPlaceSpot], span: MKCoordinateSpan?) -> [Pin] {
        func single(_ s: PhotoPlaceSpot) -> Pin {
            Pin(cover: s, spots: [s], count: s.count,
                coordinate: CLLocationCoordinate2D(latitude: s.lat ?? 0, longitude: s.lon ?? 0))
        }
        guard spots.count > 20 else { return spots.map(single) }
        var span = span
        if span == nil {
            let lats = spots.compactMap(\.lat), lons = spots.compactMap(\.lon)
            if let a = lats.min(), let b = lats.max(), let c = lons.min(), let d = lons.max() {
                span = MKCoordinateSpan(latitudeDelta: b - a, longitudeDelta: d - c)
            }
        }
        guard let span, span.latitudeDelta > 0, span.longitudeDelta > 0 else { return spots.map(single) }
        let cellLat = span.latitudeDelta / 7, cellLon = span.longitudeDelta / 5
        var groups: [String: [PhotoPlaceSpot]] = [:]
        var order: [String] = []
        for s in spots {
            guard let lat = s.lat, let lon = s.lon else { continue }
            let key = "\(Int(floor(lat / cellLat))):\(Int(floor(lon / cellLon)))"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(s)
        }
        return order.compactMap { key in
            guard let list = groups[key], let cover = list.max(by: { $0.count < $1.count }) else { return nil }
            if list.count == 1 { return single(cover) }
            let total = list.reduce(0) { $0 + $1.count }
            let w = Double(max(total, 1))
            let lat = list.reduce(0.0) { $0 + ($1.lat ?? 0) * Double($1.count) } / w
            let lon = list.reduce(0.0) { $0 + ($1.lon ?? 0) * Double($1.count) } / w
            return Pin(cover: cover, spots: list, count: total, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
    }
}

/// Places: the map (tap a photo to open the place) or a list of countries and towns.
struct PhotoPlacesScreen: View {
    @Environment(AppEnvironment.self) private var env
    @State private var mode = 0
    @State private var picked: PhotosRoute?

    var body: some View {
        let model = env.photos
        Group {
            if mode == 0 {
                PhotoPlacesMap { s in picked = .place(s.place) }
                    .ignoresSafeArea(edges: .bottom)
            } else {
                List {
                    Section("Countries") {
                        ForEach(model.facets.countries, id: \.value) { c in
                            NavigationLink(value: PhotosRoute.country(c.value)) {
                                LabeledContent(PhotoFacetPicker.countryName(c.value), value: c.count.formatted())
                            }
                        }
                    }
                    Section("Towns") {
                        ForEach(model.places.prefix(500)) { p in
                            NavigationLink(value: PhotosRoute.place(p.place)) {
                                LabeledContent(PhotoFacetPicker.cityTitle(p.place), value: p.count.formatted())
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $mode) {
                    Text("Map").tag(0)
                    Text("List").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
            }
        }
        .navigationDestination(item: $picked) { r in PhotoRouteScreen(route: r) }
    }
}

/// Every category of a group (Things, Food, Colors…).
struct PhotoCategoryGroupScreen: View {
    @Environment(AppEnvironment.self) private var env
    let group: String

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 10)], spacing: 10) {
                ForEach(env.photos.categories(in: group)) { c in
                    NavigationLink(value: PhotosRoute.category(c.t)) {
                        PhotoCategoryTile(category: c, size: 112)
                    }
                    .buttonStyle(PhotoCardPressStyle())
                }
            }
            .padding()
        }
        .navigationTitle(PhotoCategory.groupTitle(group))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Pickers

/// Picks the person a cluster is the same as.
struct PhotoMergePicker: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let cluster: Int

    var body: some View {
        NavigationStack {
            List {
                let me = env.photos.library.effectiveCluster(cluster)
                ForEach(env.photos.people.filter { $0.cluster != me }) { p in
                    Button {
                        Task { await env.photos.merge(cluster, into: p.cluster) }
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            if let id = p.cover, let e = env.photos.photo(id) {
                                PhotoFaceThumb(entry: e, box: env.photos.faceBox(p.cluster, in: e)).frame(width: 44, height: 44)
                            }
                            Text(p.name ?? "Unnamed (\(p.count))").foregroundStyle(p.name == nil ? .secondary : .primary)
                        }
                    }
                    .tint(.primary)
                }
            }
            .navigationTitle("Same Person As")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Adds photos to an album, or to a new one.
struct PhotoAlbumPicker: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let ids: [String]
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button("New Album…", systemImage: "plus") { creating = true }
                ForEach(env.photos.library.albums) { a in
                    Button {
                        Task { await env.photos.addToAlbum(a.id, ids) }
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if let c = a.coverID.flatMap(env.photos.photo) { PhotoThumb(entry: c) } else { Color(.secondarySystemFill) }
                            }
                            .frame(width: 44, height: 44)
                            .clipShape(.rect(cornerRadius: 8, style: .continuous))
                            Text(a.name)
                            Spacer()
                            Text(a.photos.count.formatted()).foregroundStyle(.secondary)
                        }
                    }
                    .tint(.primary)
                }
            }
            .navigationTitle("Add to Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New Album", isPresented: $creating) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let n = name
                    Task { await env.photos.createAlbum(n, photos: ids) }
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

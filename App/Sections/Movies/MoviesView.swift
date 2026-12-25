import SwiftUI
import NowfrogCore

/// A film opened from a list (the list gives the context: its date, "Watched it", "Remove from this list").
struct MovieRoute: Hashable, Identifiable {
    let id: Int
    let list: String
}

enum MoviesSheet: Identifiable {
    case add(list: String)
    case newList
    case editList(MovieList)
    case manageLists
    case stats(String?)
    case login
    case settings

    var id: String {
        switch self {
        case .add(let l): return "add-\(l)"
        case .newList: return "newList"
        case .editList(let l): return "edit-\(l.slug)"
        case .manageLists: return "manage"
        case .stats(let s): return "stats-\(s ?? "all")"
        case .login: return "login"
        case .settings: return "settings"
        }
    }
}

/// NowMovies: Favourites and Watchlist, the Watched years and the Collections, as cards or a poster wall,
/// with search, the ten sorts, stats, and every edit of the web admin panel.
struct MoviesView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage("movies.list") private var selected = ""
    @AppStorage("movies.viewMode") private var viewMode = "cards"
    /// Movies › Settings › Open On (applied once each time Movies opens, when the lists are there).
    @AppStorage(MovieStartList.storageKey) private var startRaw = MovieStartList.lastOpened.rawValue
    @State private var startApplied = false
    @State private var sort: MovieSort = .addedDescending
    @State private var query = ""
    @State private var allLists = false
    @State private var route: MovieRoute?
    @State private var sheet: MoviesSheet?
    @State private var confirmDelete: MovieList?

    private var model: MoviesModel { env.movies }

    var body: some View {
        @Bindable var model = env.movies
        let catalog = model.catalog
        let current = currentList(catalog)
        content(catalog, current)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(current?.displayName ?? "Movies")
            .navigationBarTitleDisplayMode(.inline)
            .contentSearchable(text: $query, prompt: allLists ? "Search all lists" : "Search this list",
                               scope: $allLists, scopes: [(false, "This List"), (true, "All Lists")])
            .refreshable { await model.refresh() }
            .toolbar { toolbar(catalog, current) }
            .navigationDestination(item: $route) { r in
                MovieDetailView(route: r)
            }
            .sheet(item: $sheet) { s in sheetView(s) }
            .confirmationDialog("Delete \(confirmDelete?.displayName ?? "list")?", isPresented: Binding(
                get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
                Button("Delete List", role: .destructive) {
                    if let l = confirmDelete { model.deleteList(l) }
                    confirmDelete = nil
                }
            } message: {
                Text("The films stay in your other lists. Screenshots are kept on the server.")
            }
            .alert("Movies", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onChange(of: selected) { sort = MovieSort.defaultSort(for: catalog.movies(in: selected)) }
            .onChange(of: catalog.count(in: selected) > 0) { sort = MovieSort.defaultSort(for: catalog.movies(in: selected)) }
            .onChange(of: catalog.isEmpty) { applyStartList(model.catalog) }
            .task {
                model.start()
                applyStartList(model.catalog)
                await model.refreshLogin()
                sort = MovieSort.defaultSort(for: model.catalog.movies(in: selected))
                if model.lastPulled == nil || Date().timeIntervalSince(model.lastPulled ?? .distantPast) > 600 {
                    await model.refresh()
                }
                await model.refreshCinemas()
            }
    }

    /// Opens on the list chosen in Settings (a deleted one falls back to the last list viewed, then the newest diary).
    private func applyStartList(_ catalog: MovieCatalog) {
        guard !startApplied, !catalog.isEmpty else { return }
        startApplied = true
        let choice = MovieStartList(rawValue: startRaw) ?? .lastOpened
        if let start = catalog.startList(choice, lastOpened: selected), start.slug != selected { selected = start.slug }
    }

    private func currentList(_ catalog: MovieCatalog) -> MovieList? {
        if let l = catalog.list(selected) { return l }
        // First open: the newest diary, like opening the site on this year's list.
        return catalog.watchedLists.last ?? catalog.favourites ?? catalog.lists.first
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ catalog: MovieCatalog, _ current: MovieList?) -> some View {
        if catalog.isEmpty {
            emptyState
        } else {
            let listEmpty = catalog.count(in: current?.slug ?? "") == 0
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PageSearchField()
                        .padding(.horizontal, 16)
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        CinemasShelf()
                    }
                    MoviesListPicker(catalog: catalog, selected: current?.slug ?? "") { selected = $0 }
                    if !model.loggedIn && model.pending > 0 {
                        loginBanner
                    }
                    if allLists && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        globalResults(catalog)
                    } else if let current {
                        if !current.description.isEmpty {
                            Text(current.description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                        }
                        listContent(catalog, current)
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(listEmpty ? .basedOnSize : .automatic)
            .onAppear {
                if selected.isEmpty, let current { selected = current.slug }
            }
        }
    }

    private var emptyState: some View {
        Group {
            if model.baseURL == nil {
                ContentUnavailableView {
                    Label("NowMovies", systemImage: "film.stack")
                } description: {
                    Text("Set the NowMovies address in Settings › Connections.")
                } actions: {
                    Button("Open Settings") { env.showSettings = true }.buttonStyle(.borderedProminent)
                }
            } else if model.refreshing || !model.loaded {
                ProgressView("Loading your lists…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Lists Yet", systemImage: "film.stack")
                } description: {
                    Text("Pull to refresh when you're online.")
                } actions: {
                    Button("Try Again") { Task { await model.refresh() } }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var loginBanner: some View {
        HStack {
            Image(systemName: "arrow.triangle.2.circlepath")
            Text("\(model.pending) change\(model.pending == 1 ? "" : "s") waiting. Log in to NowMovies to send them.")
                .font(.footnote)
            Spacer()
            Button("Log In") { sheet = .login }.buttonStyle(.bordered)
        }
        .padding(12)
        .background(Color.orange.opacity(0.15), in: .rect(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func listContent(_ catalog: MovieCatalog, _ list: MovieList) -> some View {
        let movies = sort.sorted(catalog.movies(in: list.slug).filter { MovieFilter.matches($0, query: query) })
        HStack {
            Text("\(movies.count) film\(movies.count == 1 ? "" : "s")")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(MovieSort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } label: {
                Label(sort.label, systemImage: "arrow.up.arrow.down").font(.footnote)
            }
        }
        .padding(.horizontal, 16)
        if movies.isEmpty {
            ContentUnavailableView(query.isEmpty ? "No movies yet" : "No movies found.", systemImage: "film",
                                   description: Text(query.isEmpty ? "Add one with +." : "Try another word."))
                .padding(.top, 30)
        } else if viewMode == "posters" {
            MediaGrid(.adaptive(minimum: 104), spacing: 10) {
                ForEach(movies) { m in
                    Button { route = MovieRoute(id: m.id, list: list.slug) } label: { MoviePosterCell(movie: m) }
                        .buttonStyle(.plain)
                        .contextMenu { rowMenu(m, list) }
                }
            }
            .padding(.horizontal, 16)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(movies) { m in
                    Button { route = MovieRoute(id: m.id, list: list.slug) } label: {
                        MovieCard(movie: m, otherLists: catalog.otherLists(containing: m.id, excluding: list.slug))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { rowMenu(m, list) }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func globalResults(_ catalog: MovieCatalog) -> some View {
        let hits = catalog.search(query)
        if hits.isEmpty {
            ContentUnavailableView.search(text: query).padding(.top, 30)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(hits) { hit in
                    Button {
                        route = MovieRoute(id: hit.movie.id, list: hit.lists.first ?? "")
                    } label: {
                        HStack(spacing: 12) {
                            MoviePoster(path: hit.movie.posterPath, size: .w92, corner: 6).frame(width: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(hit.movie.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text([hit.movie.year, hit.movie.directors.map(\.name).joined(separator: ", "),
                                      MovieRating.value(catalog.rating(for: hit.movie.id)).map { "★ " + MovieRating.text($0) }]
                                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                                MovieListTags(lists: hit.lists.compactMap { catalog.list($0) })
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func rowMenu(_ m: Movie, _ list: MovieList) -> some View {
        if list.kind == .watchlist {
            Button { route = MovieRoute(id: m.id, list: list.slug) } label: { Label("Watched It…", systemImage: "eye") }
        }
        if let imdb = MovieImages.imdb(m.imdbId) {
            Link(destination: imdb) { Label("Open IMDb", systemImage: "safari") }
        }
        Button(role: .destructive) { model.remove(m, from: list.slug) } label: {
            Label("Remove from \(list.displayName)", systemImage: "trash")
        }
    }

    // MARK: Toolbar and sheets

    @ToolbarContentBuilder
    private func toolbar(_ catalog: MovieCatalog, _ current: MovieList?) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { sheet = .stats(current?.slug) } label: { Image(systemName: "chart.bar.xaxis") }
                .accessibilityLabel("Stats")
                .disabled(catalog.isEmpty)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { sheet = .add(list: current?.slug ?? "watchlist") } label: { Label("Add Movie", systemImage: "plus") }
                Divider()
                Button { sheet = .newList } label: { Label("New List", systemImage: "text.badge.plus") }
                if let current {
                    Button { sheet = .editList(current) } label: { Label("Edit \(current.displayName)", systemImage: "pencil") }
                    if current.canDelete {
                        Button(role: .destructive) { confirmDelete = current } label: {
                            Label("Delete \(current.displayName)", systemImage: "trash")
                        }
                    }
                }
                Button { sheet = .manageLists } label: { Label("Reorder Lists", systemImage: "arrow.up.arrow.down") }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add")
            .disabled(catalog.isEmpty)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("View", selection: $viewMode) {
                    Label("Cards", systemImage: "rectangle.grid.1x2").tag("cards")
                    Label("Grid", systemImage: "square.grid.3x3").tag("posters")
                }
                Divider()
                if let current {
                    Button {
                        model.refreshMetadata(catalog.movies(in: current.slug).map(\.id))
                    } label: {
                        Label("Refresh TMDB Data for This List", systemImage: "arrow.clockwise")
                    }
                }
                Button { sheet = .settings } label: { Label("Movies Settings", systemImage: "gearshape") }
                Button {
                    Task { await downloadPosters(catalog) }
                } label: {
                    Label("Keep All Posters Offline", systemImage: "arrow.down.circle")
                }
                if !model.loggedIn {
                    Button { sheet = .login } label: { Label("Log In to NowMovies", systemImage: "person.badge.key") }
                }
                if let when = model.lastPulled {
                    Text("Updated \(when.formatted(.relative(presentation: .named)))")
                }
                if model.pending > 0 {
                    Text("\(model.pending) change\(model.pending == 1 ? "" : "s") to send")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
    }

    @ViewBuilder
    private func sheetView(_ s: MoviesSheet) -> some View {
        switch s {
        case .add(let list):
            MovieAddSheet(initialList: list)
        case .newList:
            MovieListEditor(list: nil) { selected = $0 }
        case .editList(let l):
            MovieListEditor(list: l) { _ in }
        case .manageLists:
            MovieListsManager()
        case .stats(let slug):
            NavigationStack { MovieStatsView(initial: slug) }
        case .login:
            LoginSheet(service: .nowmovies)
                .onDisappear { Task { await model.refreshLogin(); await model.refresh() } }
        case .settings:
            MoviesSettingsSheet()
        }
    }

    private func downloadPosters(_ catalog: MovieCatalog) async {
        var seen = Set<Int>()
        for l in catalog.lists {
            for m in catalog.movies(in: l.slug) where seen.insert(m.id).inserted {
                if let url = MovieImages.poster(m.posterPath, size: .w342) {
                    _ = await MoviesImageCache.shared.prefetch(url)
                }
            }
        }
    }
}

/// The web app's two rows: Favourites and Watchlist pills, then the Watched and Collections menus.
struct MoviesListPicker: View {
    let catalog: MovieCatalog
    let selected: String
    /// Stats only: an "All Watched" pill first, selected when `selected` equals this.
    var allWatchedSlug: String? = nil
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let all = allWatchedSlug {
                    pill(MovieList(slug: all, name: "All Watched", color: "#ff9500"))
                }
                if let f = catalog.favourites { pill(f) }
                if let w = catalog.watchlist { pill(w) }
                menu("Watched", catalog.watchedLists)
                menu("Collections", catalog.collections)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private func pill(_ list: MovieList) -> some View {
        let on = list.slug == selected
        return Button { onSelect(list.slug) } label: {
            Text(list.displayName)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(on ? .white : .primary)
                .background(on ? Color(movieHex: list.color) : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func menu(_ title: String, _ lists: [MovieList]) -> some View {
        if !lists.isEmpty {
            let chosen = lists.first { $0.slug == selected }
            Menu {
                ForEach(lists) { l in
                    Button {
                        onSelect(l.slug)
                    } label: {
                        if l.slug == selected {
                            Label("\(l.displayName) (\(catalog.count(in: l.slug)))", systemImage: "checkmark")
                        } else {
                            Text("\(l.displayName) (\(catalog.count(in: l.slug)))")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(chosen?.displayName ?? title)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(chosen != nil ? .white : .primary)
                .background(chosen.map { Color(movieHex: $0.color) } ?? Color(.secondarySystemGroupedBackground), in: Capsule())
            }
        }
    }
}

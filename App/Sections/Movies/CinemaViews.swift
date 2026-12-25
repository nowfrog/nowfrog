import SwiftUI
import NowfrogCore

/// "Now in Cinemas" at the top of Movies: a row of posters of what is playing in Italy (TMDB through the
/// NowMovies bridge), with "See All" for the full grid.
struct CinemasShelf: View {
    @Environment(AppEnvironment.self) private var env

    private var model: MoviesModel { env.movies }

    var body: some View {
        let films = model.cinemaFilms
        if !films.isEmpty || model.cinemasState != .idle {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Now in Cinemas").font(.headline)
                    Spacer()
                    if !films.isEmpty {
                        NavigationLink { CinemasPage() } label: {
                            Text("See All").font(.subheadline)
                        }
                    }
                }
                .padding(.horizontal, 16)
                if films.isEmpty {
                    CinemasStatus().padding(.horizontal, 16)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 10) {
                            ForEach(films) { f in
                                CinemaTile(film: f).frame(width: 104)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
    }
}

/// Every film now in cinemas, as a poster grid.
struct CinemasPage: View {
    @Environment(AppEnvironment.self) private var env

    private var model: MoviesModel { env.movies }

    var body: some View {
        let films = model.cinemaFilms
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if films.isEmpty {
                    CinemasStatus().padding(.top, 30)
                } else {
                    MediaGrid(.adaptive(minimum: 104), spacing: 10, rowSpacing: 14) {
                        ForEach(films) { f in CinemaTile(film: f) }
                    }
                    if let when = model.cinemas?.fetchedAt {
                        Text("Films playing in Italy, from TMDB. Updated \(when.formatted(.relative(presentation: .named))).")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Now in Cinemas")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshCinemas(force: true) }
        .task { await model.refreshCinemas() }
    }
}

/// Why there is nothing to show (login missing, server not updated yet, offline), or a spinner.
struct CinemasStatus: View {
    @Environment(AppEnvironment.self) private var env
    @State private var showLogin = false

    private var model: MoviesModel { env.movies }

    var body: some View {
        Group {
            switch model.cinemasState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity)
            case .needsLogin:
                HStack {
                    Text("Log in to NowMovies to see what's playing.").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Log In") { showLogin = true }.buttonStyle(.bordered)
                }
            case .serverOutdated:
                Text("Upload the updated admin/api.php to the NowMovies server to see what's playing.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .failed(let message):
                HStack {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Try Again") { Task { await model.refreshCinemas(force: true) } }.buttonStyle(.bordered)
                }
            case .idle:
                Text("Nothing playing right now.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showLogin, onDismiss: {
            Task {
                await model.refreshLogin()
                await model.refreshCinemas(force: true)
            }
        }) {
            LoginSheet(service: .nowmovies)
        }
    }
}

/// A poster with the title, the Italian release day, runtime and genres when known, and a Watchlist or Watched
/// badge. Opens the film; holding it adds it to the watchlist or logs a watch.
struct CinemaTile: View {
    let film: CinemaFilm
    @Environment(AppEnvironment.self) private var env
    @State private var watching: Movie?

    private var model: MoviesModel { env.movies }

    var body: some View {
        let catalog = model.catalog
        let f = NowInCinemas.enriched(film, catalog: catalog)
        let badge = NowInCinemas.badge(f.id, catalog: catalog)
        NavigationLink { CinemaFilmPage(id: f.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                MoviePoster(path: f.posterPath, size: .w342, corner: 8)
                    .overlay(alignment: .topLeading) {
                        if let badge { CinemaBadgeView(badge: badge).padding(4) }
                    }
                Text(f.title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                let meta = NowInCinemas.meta(f)
                if !meta.isEmpty {
                    Text(meta).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { CinemaActions(film: f, watching: $watching) }
        .sheet(item: $watching) { m in
            MovieWatchedSheet(movie: m, from: Self.watchlistSlug(containing: m.id, catalog) ?? "")
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([f.title, NowInCinemas.meta(f), badge?.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

extension CinemaTile {
    /// The watchlist's slug when the film is on it: logging a watch then moves it out, like from the watchlist.
    static func watchlistSlug(containing id: Int, _ catalog: MovieCatalog) -> String? {
        guard let w = catalog.watchlist, catalog.movie(id, in: w.slug) != nil else { return nil }
        return w.slug
    }
}

/// "Add to Watchlist" and "Mark Watched…" for a film from the cinemas.
struct CinemaActions: View {
    let film: CinemaFilm
    @Binding var watching: Movie?
    @Environment(AppEnvironment.self) private var env

    private var model: MoviesModel { env.movies }

    var body: some View {
        let catalog = model.catalog
        if CinemaTile.watchlistSlug(containing: film.id, catalog) == nil {
            Button { model.addToWatchlist(film) } label: { Label("Add to Watchlist", systemImage: "plus") }
        }
        Button { watching = catalog.record(film.id) ?? film.placeholder } label: {
            Label("Mark Watched…", systemImage: "eye")
        }
    }
}

struct CinemaBadgeView: View {
    let badge: CinemaBadge

    var body: some View {
        Label(badge.label, systemImage: badge == .watched ? "eye.fill" : "bookmark.fill")
            .labelStyle(.iconOnly)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(5)
            .background(badge == .watched ? Color.green : Color.blue, in: Circle())
            .accessibilityLabel(badge.label)
    }
}

/// A film from the cinemas: the usual movie page when it is in a list, else a preview with the two actions.
struct CinemaFilmPage: View {
    let id: Int
    @Environment(AppEnvironment.self) private var env
    @State private var full: Movie?
    @State private var watching: Movie?

    private var model: MoviesModel { env.movies }

    var body: some View {
        let catalog = model.catalog
        let lists = catalog.lists(containing: id)
        if !lists.isEmpty {
            let list = catalog.watchlist.flatMap { lists.contains($0.slug) ? $0.slug : nil } ?? lists[0]
            MovieDetailView(route: MovieRoute(id: id, list: list))
        } else if let film = model.cinemaFilm(id) {
            preview(NowInCinemas.enriched(film, catalog: catalog))
        } else {
            ContentUnavailableView("Not in cinemas anymore", systemImage: "film",
                                   description: Text("It left TMDB's list of films playing in Italy."))
        }
    }

    /// The release day, runtime and genres, with the full record's runtime once it has loaded.
    private func meta(_ film: CinemaFilm, _ movie: Movie) -> String {
        var f = film
        if f.runtime == nil, let r = movie.runtime, r > 0 { f.runtime = r }
        if f.genres.isEmpty { f.genres = movie.genres }
        return NowInCinemas.meta(f)
    }

    private func preview(_ film: CinemaFilm) -> some View {
        let movie = full ?? film.placeholder
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let backdrop = movie.backdropPath ?? film.backdropPath {
                    MediaFrame(aspect: MediaAspect.screenshot, cornerRadius: 20) {
                        MoviesRemoteImage(MovieImages.poster(backdrop, size: .w780), maxPixel: 1200, placeholder: "photo")
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    MoviePoster(path: movie.posterPath ?? film.posterPath, size: .w500, corner: 12)
                        .frame(width: 120)
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(film.title).font(.title2.weight(.bold))
                        if let local = film.localizedTitle {
                            Text(local).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Label("Now in cinemas", systemImage: "ticket").font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                        Text(meta(film, movie)).font(.footnote).foregroundStyle(.secondary)
                        if !movie.directors.isEmpty {
                            Text("Dir. " + movie.directors.map(\.name).joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(spacing: 10) {
                    Button { model.addToWatchlist(film) } label: {
                        Label("Add to Watchlist", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Button { watching = movie } label: {
                        Label("Mark Watched…", systemImage: "eye").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                let overview = movie.overview.isEmpty ? film.overview : movie.overview
                if !overview.isEmpty {
                    Text(overview).font(.body)
                }
            }
            .padding(16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(film.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $watching) { m in MovieWatchedSheet(movie: m, from: "") }
        .task(id: film.id) {
            // the full TMDB record (director, runtime) when online and logged in
            if full == nil { full = try? await model.preview(film.id) }
        }
    }
}

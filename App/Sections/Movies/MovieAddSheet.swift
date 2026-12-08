import SwiftUI
import PhotosUI
import NowfrogCore

/// "Add/Update movie": search TMDB by title (or paste an IMDb/TMDB link), preview, pick the list, score, date
/// and screenshots. Films already in a list are found offline too.
struct MovieAddSheet: View {
    let initialList: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var list = ""
    @State private var query = ""
    @State private var results: [MovieSearchResult] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var needsLogin = false
    @State private var showLogin = false
    @State private var chosen: Movie?
    @State private var loadingPreview = false
    @State private var rated = false
    @State private var value = 7.0
    @State private var date = Date()
    @State private var photos: [PhotosPickerItem] = []

    private var model: MoviesModel { env.movies }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("List", selection: $list) {
                        ForEach(model.catalog.lists) { l in Text(l.displayName).tag(l.slug) }
                    }
                }
                if let chosen {
                    preview(chosen)
                } else {
                    searchSection
                }
            }
            .navigationTitle(chosen == nil ? "Add Movie" : "Add to \(model.catalog.list(list)?.displayName ?? "List")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if chosen != nil {
                        Button("Back") { chosen = nil }
                    } else {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let chosen {
                        Button(model.catalog.movie(chosen.id, in: list) == nil ? "Add" : "Update") { Task { await add(chosen) } }
                    }
                }
            }
            .task(id: query) { await search() }
            .sheet(isPresented: $showLogin, onDismiss: {
                Task {
                    await model.refreshLogin()
                    await search()
                }
            }) {
                LoginSheet(service: .nowmovies)
            }
            .onAppear { if list.isEmpty { list = initialList } }
        }
    }

    // MARK: Search

    @ViewBuilder
    private var searchSection: some View {
        Section {
            TextField("Title, IMDb link or tt… id", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
        } footer: {
            Text("Searches TMDB through your NowMovies server.")
        }
        let local = model.catalog.search(query)
        if !local.isEmpty {
            Section("In Your Lists") {
                ForEach(local.prefix(8)) { hit in
                    Button { pick(hit.movie) } label: {
                        resultRow(title: hit.movie.title, subtitle: hit.movie.year ?? "", poster: hit.movie.posterPath,
                                  lists: hit.lists.compactMap { model.catalog.list($0) })
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if needsLogin {
            Section {
                Button("Log In to NowMovies") { showLogin = true }
            } footer: {
                Text("Searching TMDB and adding films need the NowMovies login.")
            }
        } else if let searchError {
            Section { Text(searchError).foregroundStyle(.secondary) }
        }
        if searching {
            Section { ProgressView().frame(maxWidth: .infinity) }
        } else if !results.isEmpty {
            Section("TMDB") {
                ForEach(results) { r in
                    Button { Task { await choose(r) } } label: {
                        resultRow(title: r.originalTitle,
                                  subtitle: [r.year, r.title == r.originalTitle ? nil : r.title].compactMap { $0 }.joined(separator: " · "),
                                  poster: r.posterPath,
                                  lists: model.catalog.lists(containing: r.id).compactMap { model.catalog.list($0) })
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func resultRow(title: String, subtitle: String, poster: String?, lists: [MovieList]) -> some View {
        HStack(spacing: 12) {
            MoviePoster(path: poster, size: .w92, corner: 5).frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                MovieListTags(lists: lists)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchError = nil
        guard q.count >= 2 else {
            results = []
            return
        }
        switch MovieInput.parse(q) {
        case .imdb, .tmdb:
            searching = true
            defer { searching = false }
            do {
                let id = try await model.resolve(q)
                await choose(id: id)
            } catch {
                handle(error)
            }
        case .text(let text):
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                results = try await model.searchTMDB(text)
                needsLogin = false
                if results.isEmpty { searchError = "Nothing on TMDB for “\(text)”." }
            } catch {
                if Task.isCancelled { return }
                handle(error)
            }
        }
    }

    private func handle(_ error: Error) {
        results = []
        if case APIError.unauthorized = error {
            needsLogin = true
        } else {
            searchError = AppEnvironment.describe(error)
        }
    }

    private func choose(_ r: MovieSearchResult) async {
        pick(r.placeholder)
        await choose(id: r.id)
    }

    /// Shows the full TMDB record when online; the search row stays as a preview otherwise.
    private func choose(id: Int) async {
        if chosen == nil, let known = model.catalog.record(id) { pick(known) }
        loadingPreview = true
        defer { loadingPreview = false }
        if let full = try? await model.preview(id) {
            if chosen == nil || chosen?.id == id { pick(full) }
        } else if chosen == nil {
            searchError = "Couldn't load that film. Are you online and logged in?"
        }
    }

    private func pick(_ movie: Movie) {
        chosen = movie
        // Like the web admin: an existing score in any list is pre-filled.
        if let r = MovieRating.value(model.catalog.rating(for: movie.id)) {
            rated = true
            value = r
        }
        if let existing = model.catalog.movie(movie.id, in: list)?.addedDate.flatMap(MovieDates.date) {
            date = existing
        }
    }

    // MARK: Preview and add

    @ViewBuilder
    private func preview(_ m: Movie) -> some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                MoviePoster(path: m.posterPath, size: .w342, corner: 8).frame(width: 90)
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.title).font(.headline)
                    if let local = m.localizedTitle { Text(local).font(.subheadline).foregroundStyle(.secondary) }
                    Text(m.metaLine).font(.caption).foregroundStyle(.secondary)
                    MovieListTags(lists: model.catalog.lists(containing: m.id).compactMap { model.catalog.list($0) })
                    if loadingPreview { ProgressView().controlSize(.small) }
                }
            }
            if !m.overview.isEmpty {
                Text(m.overview).font(.footnote).foregroundStyle(.secondary).lineLimit(6)
            }
        } footer: {
            if model.catalog.movie(m.id, in: list) != nil {
                Text("Already in this list: adding again refreshes its TMDB data and keeps its date.")
            }
        }
        Section("My Score") {
            MovieRatingPicker(rated: $rated, value: $value)
        }
        Section {
            DatePicker(model.catalog.list(list)?.kind == .watched ? "Watched on" : "Added on", selection: $date,
                       in: ...Date(), displayedComponents: .date)
        }
        Section {
            PhotosPicker(selection: $photos, maxSelectionCount: 30, matching: .images) {
                Label(photos.isEmpty ? "Add Screenshots" : "\(photos.count) screenshot\(photos.count == 1 ? "" : "s")",
                      systemImage: "photo.on.rectangle.angled")
            }
        }
    }

    private func add(_ m: Movie) async {
        var images: [(name: String, data: Data)] = []
        for (i, item) in photos.enumerated() {
            if let data = try? await item.loadTransferable(type: Data.self) {
                images.append(MoviesPhotoPrep.prepare(data, types: item.supportedContentTypes, index: i + 1))
            }
        }
        let existing = model.catalog.movie(m.id, in: list)
        let day = MovieDates.string(date, calendar: .autoupdatingCurrent)
        // Re-adding keeps the date unless it was changed here.
        let untouchedUndated = existing != nil && existing?.addedDate == nil && Calendar.autoupdatingCurrent.isDateInToday(date)
        let keepDate = (existing != nil && existing?.addedDate == day) || untouchedUndated
        let previous = MovieRating.normalized(model.catalog.rating(for: m.id))
        let score = rated ? MovieRating.text(value) : nil
        model.add(m, to: list, rating: score == previous ? nil : score, date: keepDate ? nil : day, screenshots: images)
        if !rated, previous != nil { model.setRating(m, nil) }
        dismiss()
    }
}

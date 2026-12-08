import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import NowfrogCore

/// The web app's movie modal as a page: poster and backdrop, meta, lists, overview, IMDb, my score, cast,
/// screenshots (lightbox), share and poster download, and every admin action.
struct MovieDetailView: View {
    let route: MovieRoute
    @Environment(AppEnvironment.self) private var env
    @State private var showWatched = false
    @State private var showRating = false
    @State private var showDate = false
    @State private var confirmRemove = false
    @State private var lightbox: MoviesLightboxItem?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var waiting: [URL] = []
    @State private var posterToShare: UIImage?
    @State private var loadingPoster = false

    private var model: MoviesModel { env.movies }

    var body: some View {
        let catalog = model.catalog
        if let movie = resolved(catalog) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(movie, catalog)
                    actions(movie, catalog)
                    if !movie.overview.isEmpty {
                        Text(movie.overview).font(.body)
                    }
                    facts(movie)
                    if !movie.cast.isEmpty { castStrip(movie) }
                    screenshots(movie)
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(movie.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(movie, catalog) }
            .sheet(isPresented: $showWatched) {
                MovieWatchedSheet(movie: movie, from: route.list)
            }
            .sheet(isPresented: $showRating) {
                MovieRatingSheet(movie: movie)
            }
            .sheet(isPresented: $showDate) {
                MovieDateSheet(movie: movie, list: route.list)
            }
            .sheet(item: Binding(get: { posterToShare.map { MoviesShareImage(image: $0) } },
                                 set: { if $0 == nil { posterToShare = nil } })) { item in
                MoviesActivityView(items: [item.image])
            }
            .fullScreenCover(item: $lightbox) { item in
                MoviesLightbox(paths: item.paths, start: item.start, base: model.baseURL)
            }
            .confirmationDialog("Remove \(movie.title)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                removeButtons(movie, catalog)
            } message: {
                let others = catalog.otherLists(containing: movie.id, excluding: route.list)
                Text(others.isEmpty ? "It leaves \(catalog.list(route.list)?.displayName ?? "this list")."
                     : "It is also in \(others.map(\.displayName).joined(separator: ", ")).")
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await upload(items, to: movie) }
            }
            .task(id: catalog.screenshots(for: movie.id).count) {
                waiting = await model.pendingUploads(for: movie.id)
            }
        } else {
            ContentUnavailableView("Not in this list anymore", systemImage: "film",
                                   description: Text("It was removed or moved."))
        }
    }

    private func resolved(_ catalog: MovieCatalog) -> Movie? {
        let inList = catalog.movie(route.id, in: route.list)
        guard var m = catalog.record(route.id) ?? inList else { return nil }
        m.addedDate = inList?.addedDate
        return m
    }

    private var list: MovieList? { model.catalog.list(route.list) }

    // MARK: Header

    private func header(_ movie: Movie, _ catalog: MovieCatalog) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if movie.backdropPath != nil {
                MoviesRemoteImage(MovieImages.poster(movie.backdropPath, size: .w780), maxPixel: 1200, placeholder: "photo")
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 20, style: .continuous))
            }
            HStack(alignment: .top, spacing: 14) {
                MoviePoster(path: movie.posterPath, size: .w500, corner: 12)
                    .frame(width: 120)
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 6) {
                    Text(movie.title).font(.title2.weight(.bold))
                    if let local = movie.localizedTitle {
                        Text(local).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(metaLine(movie)).font(.footnote).foregroundStyle(.secondary)
                    if let tagline = movie.tagline {
                        Text(tagline).font(.footnote.italic()).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        MovieRatingBadge(rating: movie.rating, large: true)
                        Text("my score").font(.caption).foregroundStyle(.secondary)
                    }
                    .onTapGesture { showRating = true }
                    MovieListTags(lists: catalog.lists(containing: movie.id).compactMap { catalog.list($0) })
                }
            }
        }
    }

    private func metaLine(_ m: Movie) -> String {
        var parts: [String] = []
        if let y = m.year { parts.append(y) }
        if let r = m.runtime { parts.append("\(r) min.") }
        if !m.directors.isEmpty { parts.append("Dir. " + m.directors.map(\.name).joined(separator: ", ")) }
        if let added = m.addedDate { parts.append("Added \(MovieDates.display(added))") }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private func actions(_ movie: Movie, _ catalog: MovieCatalog) -> some View {
        VStack(spacing: 10) {
            if list?.kind == .watchlist {
                Button { showWatched = true } label: {
                    Label("Watched It", systemImage: "eye.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(movieHex: catalog.watchedLists.last?.color ?? "#007aff"))
                .controlSize(.large)
            }
            HStack(spacing: 10) {
                if let imdb = MovieImages.imdb(movie.imdbId) {
                    Link(destination: imdb) {
                        Text("IMDb").font(.subheadline.weight(.heavy)).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(Color(hex: 0xf5c518), in: .rect(cornerRadius: 10, style: .continuous))
                    }
                } else {
                    Text("IMDb N/A").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10, style: .continuous))
                }
                ShareLink(item: shareText(movie), subject: Text("\(movie.title) (\(movie.year ?? ""))")) {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                Button {
                    Task { await sharePoster(movie) }
                } label: {
                    Group {
                        if loadingPoster { ProgressView() } else { Label("Poster", systemImage: "arrow.down.circle") }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(movie.posterPath == nil || loadingPoster)
            }
        }
    }

    /// Like the web share: title (year), my rating, overview, IMDb link.
    private func shareText(_ m: Movie) -> String {
        var text = "\(m.title) (\(m.year ?? ""))"
        if let r = MovieRating.value(m.rating) { text += " — My rating: \(MovieRating.text(r))" }
        if !m.overview.isEmpty { text += "\n\(m.overview)" }
        if let url = MovieImages.imdb(m.imdbId) { text += "\n\(url.absoluteString)" }
        return text
    }

    private func sharePoster(_ m: Movie) async {
        guard let url = MovieImages.poster(m.posterPath, size: .original) else { return }
        loadingPoster = true
        posterToShare = await MoviesImageCache.shared.image(url, maxPixel: 4000)
        loadingPoster = false
        if posterToShare == nil { model.errorMessage = "The poster could not be downloaded. Are you online?" }
    }

    @ToolbarContentBuilder
    private func toolbar(_ movie: Movie, _ catalog: MovieCatalog) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { showRating = true } label: { Label("Rate", systemImage: "star") }
                Button { showDate = true } label: { Label("Change Date", systemImage: "calendar") }
                if list?.kind != .watchlist {
                    Button { showWatched = true } label: { Label("Log a Watch…", systemImage: "eye") }
                }
                let missing = catalog.lists.filter { $0.slug != route.list && catalog.movie(movie.id, in: $0.slug) == nil }
                if !missing.isEmpty {
                    Menu {
                        ForEach(missing) { l in Button(l.displayName) { model.copy(movie, to: l.slug) } }
                    } label: { Label("Add to List", systemImage: "plus.rectangle.on.rectangle") }
                    Menu {
                        ForEach(missing) { l in
                            Button(l.displayName) {
                                model.markWatched(movie, from: route.list, to: l.slug, rating: nil, date: nil)
                            }
                        }
                    } label: { Label("Move to List", systemImage: "arrow.right.square") }
                }
                Divider()
                Button { model.refreshMetadata([movie.id]) } label: {
                    Label("Refresh TMDB Data", systemImage: "arrow.clockwise")
                }
                Divider()
                Button(role: .destructive) { confirmRemove = true } label: { Label("Remove…", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Edit")
        }
    }

    @ViewBuilder
    private func removeButtons(_ movie: Movie, _ catalog: MovieCatalog) -> some View {
        let others = catalog.otherLists(containing: movie.id, excluding: route.list)
        Button("Remove from \(list?.displayName ?? "This List")", role: .destructive) {
            model.remove(movie, from: route.list)
        }
        if !others.isEmpty {
            Button("Remove from All Lists", role: .destructive) {
                model.removeEverywhere(movie, deleteScreenshots: false)
            }
        }
    }

    // MARK: Facts, cast, screenshots

    @ViewBuilder
    private func facts(_ m: Movie) -> some View {
        let rows: [(String, String)] = [
            ("Genres", m.genres.joined(separator: ", ")),
            ("Country", m.originCountry.joined(separator: ", ")),
            ("Collection", m.collection ?? ""),
            ("Released", m.releaseDate.map(MovieDates.display) ?? ""),
        ].filter { !$0.1.isEmpty }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(alignment: .top) {
                        Text(rows[i].0).font(.footnote.weight(.semibold)).frame(width: 84, alignment: .leading)
                        Text(rows[i].1).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .card()
        }
    }

    private func castStrip(_ m: Movie) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cast").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(m.cast) { p in
                        MoviePersonCell(name: p.name, detail: p.character, profilePath: p.profilePath)
                    }
                }
            }
        }
    }

    private func screenshots(_ m: Movie) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Screenshots").font(.headline)
                Spacer()
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 30, matching: .images) {
                    Label("Add", systemImage: "plus")
                }
            }
            let columns = [GridItem(.adaptive(minimum: 150), spacing: 8)]
            if m.screenshots.isEmpty && waiting.isEmpty {
                Text("No screenshots yet.").font(.footnote).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(m.screenshots.enumerated()), id: \.element) { index, path in
                    Button {
                        lightbox = MoviesLightboxItem(paths: m.screenshots, start: index)
                    } label: {
                        MoviesRemoteImage(urls: screenshotURLs(path, thumb: true), maxPixel: 500, placeholder: "photo")
                            .aspectRatio(16 / 9, contentMode: .fill)
                            .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { model.deleteScreenshot(m, path: path) } label: {
                            Label("Delete Screenshot", systemImage: "trash")
                        }
                    }
                }
                ForEach(waiting, id: \.self) { url in
                    MoviesLocalImage(url: url)
                        .aspectRatio(16 / 9, contentMode: .fill)
                        .clipShape(.rect(cornerRadius: 8, style: .continuous))
                        .overlay(alignment: .bottomLeading) {
                            Label("Waiting to upload", systemImage: "icloud.and.arrow.up")
                                .font(.caption2.weight(.semibold))
                                .padding(5)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(5)
                        }
                }
            }
        }
    }

    private func screenshotURLs(_ path: String, thumb: Bool) -> [URL] {
        guard let base = model.baseURL else { return [] }
        let full = MovieImages.screenshot(path, base: base)
        let small = thumb ? MovieImages.thumbnail(path, width: 600, base: base) : nil
        return [small, full].compactMap { $0 }
    }

    private func upload(_ items: [PhotosPickerItem], to movie: Movie) async {
        var images: [(name: String, data: Data)] = []
        for (i, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            images.append(MoviesPhotoPrep.prepare(data, types: item.supportedContentTypes, index: i + 1))
        }
        pickerItems = []
        model.addScreenshots(movie, images)
        try? await Task.sleep(for: .milliseconds(300))
        waiting = await model.pendingUploads(for: movie.id)
    }
}

/// Screenshots keep PNG and JPEG as they are; anything else (HEIC…) becomes JPEG so the website shows it too.
enum MoviesPhotoPrep {
    static func prepare(_ data: Data, types: [UTType], index: Int) -> (name: String, data: Data) {
        let stamp = Int(Date().timeIntervalSince1970)
        if types.contains(where: { $0.conforms(to: .png) }) { return ("IMG_\(stamp)_\(index).png", data) }
        if types.contains(where: { $0.conforms(to: .jpeg) }) { return ("IMG_\(stamp)_\(index).jpg", data) }
        if let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) {
            return ("IMG_\(stamp)_\(index).jpg", jpeg)
        }
        return ("IMG_\(stamp)_\(index).jpg", data)
    }
}

struct MoviesLocalImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color(.tertiarySystemFill))
            }
        }
        .task(id: url) {
            let u = url
            image = await Task.detached { MoviesImageCache.localImage(u, maxPixel: 500) }.value
        }
    }
}

struct MoviesLightboxItem: Identifiable {
    let paths: [String]
    let start: Int
    var id: String { "\(start)-\(paths.count)" }
}

/// Full-screen screenshots: swipe between them, pinch to zoom, tap × to close.
struct MoviesLightbox: View {
    let paths: [String]
    let start: Int
    let base: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(paths.enumerated()), id: \.offset) { i, path in
                    MoviesZoomable {
                        MoviesRemoteImage(urls: base.flatMap { MovieImages.screenshot(path, base: $0) }.map { [$0] } ?? [],
                                          maxPixel: 2400, contentMode: .fit, placeholder: "photo")
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: paths.count > 1 ? .automatic : .never))
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).padding(12)
            }
            .buttonStyle(.glass)
            .padding()
            .accessibilityLabel("Close")
        }
        .onAppear { index = start }
    }
}

struct MoviesZoomable<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var scale: CGFloat = 1
    @State private var last: CGFloat = 1

    var body: some View {
        content
            .scaleEffect(scale)
            .gesture(
                MagnifyGesture()
                    .onChanged { value in scale = max(1, min(5, last * value.magnification)) }
                    .onEnded { _ in last = scale }
            )
            .onTapGesture(count: 2) {
                withAnimation { scale = scale > 1 ? 1 : 2.5 }
                last = scale
            }
    }
}

struct MoviesShareImage: Identifiable {
    let image: UIImage
    var id: ObjectIdentifier { ObjectIdentifier(image) }
}

/// The system share sheet (Save Image, AirDrop…).
struct MoviesActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

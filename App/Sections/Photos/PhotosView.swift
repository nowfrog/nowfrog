import SwiftUI
import NowfrogCore

/// Library › Photos: Library (by month), Albums, People, Favorites; search across concepts (Italian or English words),
/// titles, captions, text in the photo, places, people, albums and dates.
struct PhotosView: View {
    enum Page: String, CaseIterable, Identifiable {
        case library = "Library", albums = "Albums", people = "People", favorites = "Favorites"
        var id: String { rawValue }
    }

    @Environment(AppEnvironment.self) private var env
    @State private var page: Page = .library
    @State private var query = ""
    @State private var results: [Int]?
    /// Results of filters alone are shown by month; a query's by relevance.
    @State private var resultsByDate = false
    @State private var filter = PhotoFilter()
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var showSettings = false

    private var model: PhotosModel { env.photos }

    var body: some View {
        content
            .navigationTitle("Photos")
            .searchable(text: $query, prompt: "Barca, mare 2019, Maria, Sicilia…")
            .task(id: SearchKey(query: query, filter: filter, loaded: model.photos.count)) {
                let q = query.trimmingCharacters(in: .whitespaces)
                if q.isEmpty {
                    results = filter.isEmpty ? nil : model.indices(filter)
                    resultsByDate = true
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                results = await model.search(q, filter: filter)
                resultsByDate = false
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if page == .library || page == .favorites || results != nil {
                        Button(selecting ? "Cancel" : "Select") {
                            selecting.toggle()
                            selection = []
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting { PhotoSelectionBar(selection: $selection, selecting: $selecting) }
            }
            .overlay(alignment: .bottom) { PhotoToast() }
            .sheet(isPresented: $showSettings) { PhotosSettingsView().environment(env) }
            .refreshable { await model.refresh() }
    }

    private struct SearchKey: Hashable {
        var query: String
        var filter: PhotoFilter
        var loaded: Int
    }

    @ViewBuilder
    private var content: some View {
        if let results {
            VStack(spacing: 0) {
                PhotoFilterBar(filter: $filter)
                if results.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView("No Matches", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("No photos match all these filters."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                } else if resultsByDate {
                    PhotoGridView(groups: PhotoGrid.sections(model.photos, indices: results)
                                    .map { PhotoGroup(id: $0.id, title: $0.title, indices: $0.indices) },
                                  selecting: $selecting, selection: $selection)
                } else {
                    PhotoGridView(groups: [PhotoGroup(id: "results", title: "\(results.count) result\(results.count == 1 ? "" : "s")", indices: results)],
                                  selecting: $selecting, selection: $selection)
                }
            }
        } else {
            VStack(spacing: 0) {
                Picker("Page", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 6)
                switch page {
                case .library:
                    if !model.photos.isEmpty { PhotoFilterBar(filter: $filter) }
                    library
                case .albums: PhotoAlbumsView()
                case .people: PhotoPeopleView()
                case .favorites:
                    collection(PhotoFilter(favorites: true), empty: "Tap the heart on a photo to add it here.")
                }
            }
        }
    }

    @ViewBuilder
    private var library: some View {
        if model.photos.isEmpty {
            if model.loading || !model.loadedOnce {
                ProgressView("Loading the archive…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle.angled",
                                       description: Text(model.error ?? "Run “Elabora foto” on the PC to publish the archive."))
            }
        } else {
            PhotoGridView(groups: model.sections.map { PhotoGroup(id: $0.id, title: $0.title, indices: $0.indices) },
                          selecting: $selecting, selection: $selection)
        }
    }

    @ViewBuilder
    private func collection(_ filter: PhotoFilter, empty: String) -> some View {
        let list = model.indices(filter)
        if list.isEmpty {
            ContentUnavailableView("Nothing Here", systemImage: "heart", description: Text(empty))
        } else {
            PhotoGridView(groups: [PhotoGroup(id: "c", title: nil, indices: list)], selecting: $selecting, selection: $selection)
        }
    }
}

/// The actions for a selection: favorite, add to album, the other sections, share.
struct PhotoSelectionBar: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selection: Set<String>
    @Binding var selecting: Bool
    /// In an album: also "Remove from Album".
    var album: String?
    @State private var pickingAlbum = false

    var body: some View {
        let ids = ordered
        HStack(spacing: 22) {
            Button {
                let on = !ids.allSatisfy(env.photos.library.isFavorite)
                Task { await env.photos.setFavorite(ids, on) }
            } label: { Image(systemName: "heart") }
            Button { pickingAlbum = true } label: { Image(systemName: "rectangle.stack.badge.plus") }
            if let album {
                Button(role: .destructive) {
                    Task {
                        await env.photos.removeFromAlbum(album, ids)
                        selection = []
                    }
                } label: { Image(systemName: "rectangle.stack.badge.minus") }
            }
            Spacer()
            Text(ids.isEmpty ? "Select Items" : "\(ids.count) Selected").font(.subheadline.weight(.semibold))
            Spacer()
            PhotoActionsMenu(ids: ids) { Image(systemName: "square.and.arrow.up") }
        }
        .font(.title3)
        .disabled(ids.isEmpty)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .sheet(isPresented: $pickingAlbum) { PhotoAlbumPicker(ids: ids).environment(env) }
    }

    /// The selection in library order (newest first).
    private var ordered: [String] {
        selection.sorted { (env.photos.byID[$0] ?? 0) < (env.photos.byID[$1] ?? 0) }
    }
}

/// "Send to…" for one or many photos.
struct PhotoActionsMenu<Label: View>: View {
    @Environment(AppEnvironment.self) private var env
    let ids: [String]
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            ForEach(PhotoAction.allCases) { action in
                Button {
                    run(action)
                } label: {
                    SwiftUI.Label(action.title, systemImage: action.symbol)
                }
            }
        } label: {
            label()
        }
    }

    private func run(_ action: PhotoAction) {
        let model = env.photos
        model.toast = action == .share ? nil : "Preparing \(ids.count) item\(ids.count == 1 ? "" : "s")…"
        Task {
            do {
                let msg = try await model.perform(action, ids: ids)
                model.toast = msg.isEmpty ? nil : msg
            } catch {
                model.toast = error.localizedDescription
            }
        }
    }
}

/// The model's short messages, at the bottom, for a few seconds.
struct PhotoToast: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let t = env.photos.toast {
            Text(t)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: Capsule())
                .padding(.bottom, 90)
                .transition(.opacity)
                .task(id: t) {
                    try? await Task.sleep(for: .seconds(3))
                    if env.photos.toast == t { env.photos.toast = nil }
                }
        }
    }
}

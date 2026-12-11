import SwiftUI
import NowfrogCore

/// Adding a show: one search across TVMaze, Kitsu, MyAnimeList (Jikan) and AniList, as the web app does.
struct TVSearchSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [TVSearchResult] = []
    @State private var searching = false
    @State private var searched = false
    @State private var path: [TVRoute] = []

    var body: some View {
        let model = env.tvShows
        NavigationStack(path: $path) {
            List {
                if searching {
                    HStack { ProgressView(); Text("Searching 4 sources…").foregroundStyle(.secondary) }
                }
                if searched && !searching && results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(results) { r in
                    NavigationLink(value: TVRoute.show(r.id)) {
                        HStack(spacing: 12) {
                            TVPoster(url: r.image, name: r.name, width: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.name).font(.headline).lineLimit(2)
                                Text(r.metaLine).font(.caption).foregroundStyle(.secondary)
                                Text(r.source.displayName).font(.caption2.weight(.semibold)).foregroundStyle(color(r.source))
                            }
                            Spacer(minLength: 0)
                            if model.doc.show(r.id) != nil {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x34c759))
                                    .accessibilityLabel("In your shows")
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Add Show")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Show or anime title")
            .onSubmit(of: .search) { run(model) }
            .navigationDestination(for: TVRoute.self) { route in
                switch route {
                case .show(let id): TVShowDetailView(id: id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func run(_ model: TVShowsModel) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        searching = true
        Task {
            let found = await model.metadata.search(q)
            results = found
            searching = false
            searched = true
        }
    }

    private func color(_ s: ShowSource) -> Color {
        switch s {
        case .tvmaze: return Color(hex: 0x3d7bff)
        case .jikan: return Color(hex: 0x2e51a2)
        case .kitsu: return Color(hex: 0xf75239)
        case .anilist: return Color(hex: 0x02a9ff)
        }
    }
}

/// Manage lists: the four standard ones and the user's own; Favourites, Watchlist and Seen can't be deleted.
struct TVListsSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var error: String?
    @State private var deleting: String?

    var body: some View {
        let model = env.tvShows
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New list name", text: $newName)
                            .onSubmit { create(model) }
                        Button("Create") { create(model) }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                Section("Lists") {
                    ForEach(model.doc.displayListNames, id: \.self) { name in
                        HStack {
                            Circle().fill(TVPage.listColor(name)).frame(width: 10, height: 10)
                            Text(name)
                            Spacer()
                            Text("\(model.doc.lists[name]?.count ?? 0)").foregroundStyle(.secondary)
                            if TVDocument.protectedLists.contains(name) {
                                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary)
                                    .accessibilityLabel("Can't be deleted")
                            }
                        }
                        .swipeActions {
                            if !TVDocument.protectedLists.contains(name) {
                                Button("Delete", role: .destructive) { deleting = name }
                            }
                        }
                    }
                }
                let orphans = model.doc.orphanShowKeys.count
                if orphans > 0 {
                    Section {
                        Button("Clean Up \(orphans) Unused Shows") { model.pruneOrphans() }
                    } footer: {
                        Text("Shows in no list, not followed and with nothing watched. Their saved details are removed from TVfrog.")
                    }
                }
            }
            .navigationTitle("Manage Lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete \(deleting ?? "")?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible) {
                Button("Delete List", role: .destructive) {
                    if let name = deleting { model.deleteList(name) }
                }
            } message: {
                Text("The shows stay in your other lists, followed and watched.")
            }
        }
    }

    private func create(_ model: TVShowsModel) {
        let name = newName
        Task {
            error = await model.createList(name)
            if error == nil { newName = "" }
        }
    }
}

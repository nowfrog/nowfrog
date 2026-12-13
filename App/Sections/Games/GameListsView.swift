import SwiftUI
import NowfrogCore

/// Lists (the web's tags page): one card per visible tag with up to four covers.
struct GameListsView: View {
    var pagePicker: Binding<GamesPage>?
    @Environment(AppEnvironment.self) private var env
    @State private var newName = ""
    @State private var creating = false

    var body: some View {
        let query = env.games.search
        let summaries = GameQuery.tagSummaries(env.games.games, tags: env.games.tags).filter { searchMatches($0.tag.label, query) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageSearchField()
                if let pagePicker {
                    SectionPagePicker(title: "Page", selection: pagePicker)
                }
                if summaries.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView.search(text: query)
                        .padding(.top, 40)
                } else if summaries.isEmpty {
                    ContentUnavailableView {
                        Label("No Lists", systemImage: "list.bullet.rectangle")
                    } description: {
                        Text("Lists group games: favourites of the year, to replay, couch co-op...")
                    } actions: {
                        Button("New List") { creating = true }.buttonStyle(.borderedProminent).tint(GamesPalette.accent)
                    }
                    .padding(.top, 40)
                }
                MediaGrid(.count(2), spacing: 12) {
                    ForEach(summaries) { s in
                        NavigationLink(value: GameRoute.tag(s.tag.id)) {
                            GameTagCard(summary: s)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    creating = true
                } label: {
                    Label("New List", systemImage: "plus")
                }
            }
        }
        .alert("New List", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { env.games.createTag(n) }
                newName = ""
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }
}

struct GameTagCard: View {
    let summary: TagSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let covers = Array(summary.games.prefix(4))
            HStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { i in
                    if i < covers.count {
                        GameCoverView(game: covers[i], px: 160, corner: 5)
                    } else {
                        MediaFrame(aspect: MediaAspect.poster, cornerRadius: 5) { Color(.tertiarySystemFill) }
                    }
                }
            }
            Text(summary.tag.label).font(.headline).lineLimit(1)
            Text(summary.games.count == 1 ? "1 game" : "\(summary.games.count) games")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// The games of one list, with rename, hide and delete.
struct GameTagDetailView: View {
    let tagId: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmDelete = false

    var body: some View {
        if let tag = env.games.tags.first(where: { $0.id == tagId }) {
            let games = GameQuery.sorted(GameQuery.visible(env.games.games, tags: env.games.tags).filter { $0.tags.contains(tag.label) },
                                         sort: .title, reverse: false)
            ScrollView {
                if games.isEmpty {
                    ContentUnavailableView("Empty List", systemImage: "list.bullet",
                                           description: Text("Add games to it from a game's Edit page."))
                        .padding(.top, 40)
                }
                GameGrid(games: games)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(tag.label)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            name = tag.label
                            renaming = true
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button {
                            env.games.setTagHidden(tag.id, !tag.hidden)
                        } label: {
                            Label(tag.hidden ? "Show List" : "Hide List", systemImage: tag.hidden ? "eye" : "eye.slash")
                        }
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("Delete List", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("List options")
                }
            }
            .alert("Rename List", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty && n != tag.label { env.games.renameTag(tag.id, n) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete \"\(tag.label)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete List", role: .destructive) {
                    env.games.deleteTag(tag.id)
                    dismiss()
                }
            } message: {
                Text("The games stay; only the list goes away.")
            }
        } else {
            ContentUnavailableView("List not found", systemImage: "list.bullet")
        }
    }
}

/// Screenshots of every game, grouped by game (A–Z), with a game filter.
struct GameScreenshotsPage: View {
    var pagePicker: Binding<GamesPage>?
    @Environment(AppEnvironment.self) private var env
    @State private var gameFilter: String?
    @State private var lightbox: GameLightboxTarget?

    private struct ShotGroup: Identifiable {
        let game: GameRecord
        let shots: [GameScreenshot]
        var id: String { game.id }
    }

    private var groups: [ShotGroup] {
        let visible = GameQuery.visible(env.games.games, tags: env.games.tags)
        let byGame = Dictionary(grouping: env.games.screenshots, by: \.gameId)
        return visible.compactMap { g in
            guard let shots = byGame[g.id], !shots.isEmpty else { return nil }
            return ShotGroup(game: g, shots: shots.sorted { $0.timestamp > $1.timestamp })
        }
        .sorted { $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending }
    }

    var body: some View {
        let all = groups
        let query = env.games.search
        let shown = (gameFilter.map { id in all.filter { $0.game.id == id } } ?? all).filter { searchMatches($0.game.title, query) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                PageSearchField()
                if let pagePicker {
                    SectionPagePicker(title: "Page", selection: pagePicker)
                }
                if all.isEmpty {
                    ContentUnavailableView("No Screenshots", systemImage: "photo.on.rectangle",
                                           description: Text("Add them from a game's page."))
                        .padding(.top, 40)
                }
                ForEach(shown) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink(value: GameRoute.game(group.game.id)) {
                            HStack {
                                Text(group.game.title).font(.headline)
                                Text("\(group.shots.count)").foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        MediaGrid(.count(2), spacing: 6) {
                            ForEach(Array(group.shots.enumerated()), id: \.element.filename) { i, shot in
                                Button {
                                    lightbox = GameLightboxTarget(shots: group.shots, index: i)
                                } label: {
                                    ScreenshotThumbView(shot: shot, px: 420)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        env.games.deleteScreenshot(shot.filename)
                                    } label: {
                                        Label("Delete Screenshot", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, MediaLayout.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Game", selection: $gameFilter) {
                        Text("All Games").tag(String?.none)
                        ForEach(all) { Text($0.game.title).tag(Optional($0.game.id)) }
                    }
                } label: {
                    Label(gameFilter.flatMap { id in all.first { $0.game.id == id }?.game.title } ?? "All Games",
                          systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .fullScreenCover(item: $lightbox) { target in
            GameScreenshotLightbox(shots: target.shots, start: target.index)
        }
    }
}

/// Full-screen pager over a game's screenshots (swipe, pinch to zoom, share, delete).
struct GameScreenshotLightbox: View {
    let shots: [GameScreenshot]
    let start: Int
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var confirmDelete = false
    @State private var shareFile: GameSharedFile?

    var body: some View {
        let live = shots.filter { s in env.games.screenshots.contains { $0.filename == s.filename } }
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(live.enumerated()), id: \.element.filename) { i, shot in
                    GameZoomableShot(shot: shot).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: live.count > 1 ? .automatic : .never))
        }
        .overlay(alignment: .top) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
                Spacer()
                if live.indices.contains(index) {
                    Text("\(index + 1) / \(live.count)").font(.subheadline.monospacedDigit())
                    Spacer()
                    Button {
                        let name = live[index].filename
                        Task { shareFile = await env.games.images.file(.asset(.screenshots, name)).map(GameSharedFile.init) }
                    } label: {
                        Image(systemName: "square.and.arrow.up").font(.headline).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Share")
                    Button {
                        confirmDelete = true
                    } label: {
                        Image(systemName: "trash").font(.headline).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Delete")
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
        }
        .onAppear { index = min(start, max(0, shots.count - 1)) }
        .onChange(of: live.count) { _, n in
            if n == 0 { dismiss() } else if index >= n { index = n - 1 }
        }
        .confirmationDialog("Delete this screenshot?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if live.indices.contains(index) { env.games.deleteScreenshot(live[index].filename) }
            }
        }
        .sheet(item: $shareFile) { GameShareSheet(items: [$0.url]) }
        .statusBarHidden()
    }
}

struct GameZoomableShot: View {
    let shot: GameScreenshot
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(zoom)
                    .simultaneousGesture(scale > 1 ? pan : nil)
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            if scale > 1 { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero } else { scale = 2.5; lastScale = 2.5 }
                        }
                    }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: shot.filename) {
            let loader = env.games.images
            // the thumbnail first, then the original
            if let thumb = await loader.image(.asset(.thumbs, shot.thumbName), px: 480), image == nil { image = thumb }
            if let full = await env.games.original(shot) { image = full }
        }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { v in scale = max(1, min(6, lastScale * v.magnification)) }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1 { withAnimation(.snappy) { offset = .zero; lastOffset = .zero } }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { v in offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) }
            .onEnded { _ in lastOffset = offset }
    }
}

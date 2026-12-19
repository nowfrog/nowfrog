import SwiftUI
import NowfrogCore

enum GameRoute: Hashable {
    case game(String)
    case tag(String)
    /// The Play Time screen, opened on a week, month, year or all time.
    case playTime(GameStats.PlayPeriod)
    /// The sessions of one game, or of every game, in a period.
    case sessions(game: String?, period: GameStats.PlayPeriod)
    /// The games behind a number of the Stats page.
    case stat(GameStats.Selection)
    case genres
}

enum GamesPage: String, CaseIterable, Identifiable {
    case collection = "Collection"
    case lists = "Lists"
    case screenshots = "Screenshots"
    case stats = "Stats"
    var id: String { rawValue }

    var searchPrompt: String {
        switch self {
        case .collection, .stats: return "Search games, developers, platforms..."
        case .lists: return "Search lists"
        case .screenshots: return "Search screenshots by game"
        }
    }
}

enum GameEditorTarget: Identifiable {
    case new
    case edit(GameRecord)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let g): return g.id
        }
    }
}

/// Games (HalfFrog): Collection, Lists, Screenshots and Stats, with add, sort and section settings.
struct GamesView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var page: GamesPage = .collection
    @State private var editor: GameEditorTarget?
    @State private var showSettings = false
    @State private var loggedIn = true

    var body: some View {
        @Bindable var model = env.games
        content
            .background(Color(.systemGroupedBackground))
            // One search for every page, attached here where it outlives the page switches; each page shows the
            // field as its first row (see `pagedSearchable`).
            .pagedSearchable($model.search, prompt: page.searchPrompt)
            .onChange(of: model.search) { _, q in
                // Stats has nothing to filter: typing there shows the matching games.
                if page == .stats, !q.trimmingCharacters(in: .whitespaces).isEmpty { page = .collection }
            }
            .toolbar { toolbar }
            .navigationDestination(for: GameRoute.self) { route in
                switch route {
                case .game(let id): GameDetailView(gameId: id)
                case .tag(let id): GameTagDetailView(tagId: id)
                case .playTime(let period): GamePlayTimeView(period: period)
                case .sessions(let game, let period): GameSessionsView(gameId: game, period: period)
                case .stat(let selection): GameStatGamesView(selection: selection)
                case .genres: GameGenresView()
                }
            }
            .sheet(item: $editor) { target in
                GameEditorView(target: target)
            }
            .sheet(isPresented: $showSettings) {
                GamesSettingsView()
            }
            .alert("Games", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .overlay(alignment: .bottom) { GamesToast() }
            .onChange(of: "\(model.sort.rawValue)|\(model.reverse)|\(model.columns)|\(model.showLabels)") {
                env.games.savePrefs()
            }
            .task {
                env.games.start()
                loggedIn = await env.isLoggedIn(.halffrog)
            }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .collection:
            GameCollectionView(loggedIn: loggedIn, onAdd: { editor = .new }, onLogIn: { showSettings = true }, pagePicker: $page)
        case .lists: GameListsView(pagePicker: $page)
        case .screenshots: GameScreenshotsPage(pagePicker: $page)
        case .stats: GameStatsView(pagePicker: $page)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let model = Bindable(env.games)
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if page == .collection {
                    Picker("Sort by", selection: model.sort) {
                        ForEach(GameSort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Direction", selection: model.reverse) {
                        Text(env.games.sort.directions.0).tag(false)
                        Text(env.games.sort.directions.1).tag(true)
                    }
                    Divider()
                    Picker("Columns", selection: model.columns) {
                        Text("3 columns").tag(3)
                        Text("2 columns").tag(2)
                    }
                    Toggle("Show titles", isOn: model.showLabels)
                    Divider()
                }
                Button {
                    showSettings = true
                } label: {
                    Label("Games Settings", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .accessibilityLabel("Sort and settings")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                editor = .new
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add game")
        }
    }
}

/// The web's toasts: a short line at the bottom that goes away by itself.
struct GamesToast: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let text = env.games.toast {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: Capsule())
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(2.5))
                    withAnimation { env.games.toast = nil }
                }
        }
    }
}

struct GameCollectionView: View {
    let loggedIn: Bool
    let onAdd: () -> Void
    let onLogIn: () -> Void
    /// The section's page switcher, shown as the first row (see `SectionPagePicker`).
    var pagePicker: Binding<GamesPage>?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        @Bindable var model = env.games
        let sections = model.sections
        ScrollView {
            // No horizontal padding on the stack: pinned section headers span the full width (their background
            // covers what scrolls under them edge to edge); every row adds the same margin itself.
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                Group {
                    PageSearchField()
                    if let pagePicker {
                        SectionPagePicker(title: "Page", selection: pagePicker)
                    }
                    GameStatusTiles()
                    if sections.isEmpty {
                        emptyState
                    }
                }
                .padding(.horizontal, MediaLayout.margin)
                ForEach(sections) { section in
                    Section {
                        GameGrid(games: section.games)
                            .padding(.horizontal, MediaLayout.margin)
                    } header: {
                        if section.header != nil { GameSectionHeader(section: section) }
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(sections.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await env.sync(.halffrog) }
    }

    @ViewBuilder private var emptyState: some View {
        if env.games.games.isEmpty && !loggedIn {
            ContentUnavailableView {
                Label("HalfFrog", systemImage: "gamecontroller")
            } description: {
                Text("Log in to HalfFrog to bring your game collection here. It stays available offline.")
            } actions: {
                Button("Log In", action: onLogIn).buttonStyle(.borderedProminent).tint(GamesPalette.accent)
            }
            .padding(.top, 40)
        } else if env.games.games.isEmpty && !env.games.loaded {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        } else if env.games.games.isEmpty {
            ContentUnavailableView {
                Label("No Games Yet", systemImage: "gamecontroller")
            } actions: {
                Button("Add Game", action: onAdd).buttonStyle(.borderedProminent).tint(GamesPalette.accent)
            }
            .padding(.top, 40)
        } else {
            ContentUnavailableView("No games found", systemImage: "magnifyingglass").padding(.top, 40)
        }
    }
}

/// Total / Playing / Completed / Backlog: counts of the visible games, and the status filter.
struct GameStatusTiles: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let c = env.games.counts
        HStack(spacing: 8) {
            tile("Total", c.total, nil)
            tile("Playing", c.playing, .playing)
            tile("Completed", c.completed, .completed)
            tile("Backlog", c.backlog, .backlog)
        }
    }

    private func tile(_ title: String, _ value: Int, _ status: GameStatus?) -> some View {
        let selected = env.games.filter == status
        return Button {
            // An instant swap, like the Photos filters. Animating this change made the lazy grid cross-fade: cells
            // that left faded out where they were, over the cells taking their place, while cells that came in
            // faded in still empty, so the covers looked as if they did not move with their boxes.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { env.games.filter = status }
        } label: {
            VStack(spacing: 2) {
                Text("\(value)").font(.title3.weight(.bold)).monospacedDigit()
                    .foregroundStyle(status.map(GamesPalette.status) ?? GamesPalette.accent)
                Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(selected ? GamesPalette.accent.opacity(0.15) : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? GamesPalette.accent : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GameSectionHeader: View {
    let section: GameSection

    var body: some View {
        HStack {
            if let r = section.rating, r > 0 {
                GameStarsView(rating: r, size: 13)
            } else {
                Text(section.header ?? "").font(.headline)
            }
            Spacer()
            Text("\(section.games.count)").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, MediaLayout.margin + 4)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

/// Poster cards in 3 or 2 columns.
struct GameGrid: View {
    let games: [GameRecord]
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let n = env.games.columns
        MediaGrid(.count(n), rowSpacing: env.games.showLabels ? 16 : nil) {
            ForEach(games) { g in
                NavigationLink(value: GameRoute.game(g.id)) {
                    GameCard(game: g, showLabels: env.games.showLabels, px: n == 2 ? 520 : 360)
                }
                .buttonStyle(.plain)
                .contextMenu { GameContextMenu(game: g) }
            }
        }
    }
}

struct GameCard: View {
    let game: GameRecord
    let showLabels: Bool
    var px: Int = 360

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GameCoverView(game: game, px: px)
                .overlay(alignment: .topLeading) {
                    if game.favorite {
                        Image(systemName: "heart.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.red)
                            .padding(5)
                            .background(.ultraThinMaterial, in: Circle())
                            .padding(5)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(GamesPalette.status(game.status))
                        .frame(width: 11, height: 11)
                        .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
                        .padding(7)
                }
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            if showLabels {
                MediaCaption(title: game.title, subtitle: game.platform)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(game.title), \(game.platform), \(game.status.label)")
    }
}

struct GameContextMenu: View {
    let game: GameRecord
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        ForEach(GameStatus.allCases, id: \.self) { s in
            Button {
                env.games.setStatus(game.id, s)
            } label: {
                Label(s.label, systemImage: game.status == s ? "checkmark" : GamesPalette.symbol(s))
            }
        }
        Divider()
        Button {
            env.games.setFavorite(game.id, !game.favorite)
        } label: {
            Label(game.favorite ? "Remove Favourite" : "Favourite", systemImage: game.favorite ? "heart.slash" : "heart")
        }
        Button {
            env.games.setHidden(game.id, !game.hidden)
        } label: {
            Label(game.hidden ? "Unhide" : "Hide", systemImage: game.hidden ? "eye" : "eye.slash")
        }
    }
}

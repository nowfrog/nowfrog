import NowfrogCore
import SwiftUI

/// Search, as in Apple Music (SF `search.tsx`): large title and, at rest, the grid of categories (YouTube Music moods
/// and genres). Touching the field starts the search: Catalog | Library scope bar, recent searches; the catalog is
/// searched 300 ms after the last letter with the filters All · Songs · Albums · Artists · Playlists (the "All" view:
/// best result, top 5 songs, album and artist carousels, top 4 playlists, each with Show All); the filtered views load
/// more pages while scrolling. Library searches the user's songs, albums, artists and playlists offline. Cancel empties
/// the field and goes back to the categories. The app's search field (system look, part of the page) does what SF's custom one imitates.
struct SearchScreen: View {
    static let topSongs = 5
    static let topPlaylists = 4
    static let categoryTileHeight: CGFloat = 100

    let ui: MusicUI
    @State private var moods: SourceQuery<[MoodCategory]>
    @State private var libraryIndex: LibraryIndex?
    @State private var startingArtist: String?
    @Environment(\.colorScheme) private var scheme

    init(ui: MusicUI) {
        self.ui = ui
        let youtube = ui.music.youtube
        _moods = State(initialValue: SourceQuery("moods", cache: ui.discovery.cache) { try await youtube.moodCategories() })
    }

    private var model: SearchModel { ui.music.searchModel }
    private var music: MusicService { ui.music }
    private var inLibrary: Bool { model.scope == .library }
    private var query: String? { model.normalized }
    private var idle: Bool { !model.active && query == nil }

    var body: some View {
        @Bindable var m = model
        List {
            PageSearchSection(margin: SFTheme.contentMargin)
            content
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 0)
        .background(SFTheme.background(scheme))
        .navigationTitle(SFText.t("tabs.search"))
        .toolbar { ToolbarItem(placement: .topBarTrailing) { ProfileTitleButton(ui: ui) } }
        // The page's own field, the list's first row (PageSearchSection), not the navigation bar's: it sits under the
        // large title, scrolls away with the content and slides with the page on push and pop (ContentSearchBar).
        .contentSearchable(text: Binding(get: { m.text }, set: { m.setText($0) }), isPresented: $m.active,
                           prompt: SFText.t("search.placeholder"), scope: $m.scope,
                           scopes: [(SearchModel.Scope.catalog, SFText.t("search.scope.catalog")),
                                    (SearchModel.Scope.library, SFText.t("search.scope.library"))]) {
            model.remember(model.text)
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onChange(of: m.active) { _, active in
            // Cancel empties the field and goes back to the categories
            if !active { model.setText("") }
        }
        .task(id: inLibrary ? nil : query) { model.update(inLibrary ? nil : query) }
        .task(id: LibraryKey(on: inLibrary, version: ui.version)) {
            guard inLibrary else { return }
            libraryIndex = await Self.readLibrary(music.library)
        }
        .task { await moods.load() }
    }

    private struct LibraryKey: Equatable { let on: Bool; let version: Int }

    private nonisolated static func readLibrary(_ library: MusicLibrary) async -> LibraryIndex? {
        async let songs = library.librarySongs()
        async let albums = library.savedAlbums()
        async let artists = library.followedArtists()
        async let playlists = library.listPlaylists()
        guard let s = try? await songs, let a = try? await albums, let r = try? await artists, let p = try? await playlists else { return nil }
        return LibraryIndex(songs: s, albums: a, artists: r, playlists: p)
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        if idle {
            categories
        } else {
            if !inLibrary, query != nil {
                FilterChips(options: SearchModel.Filter.allCases.map { ($0, SFText.t("search.filter.\($0.rawValue)")) },
                            selection: Binding(get: { model.filter }, set: { model.filter = $0 }))
                    .padding(.top, 4).padding(.bottom, 8)
                    .overlay(alignment: .trailing) {
                        if case .loading = model.status, model.shown != nil {
                            ProgressView().padding(.trailing, SFTheme.contentMargin)
                        }
                    }
                    .plainRow()
            }
            if query == nil {
                recentsOrEmpty
            } else if inLibrary {
                libraryContent
            } else {
                catalogContent
            }
        }
    }

    private var categories: some View {
        let groups = moods.data.map { RadioTab.moodGroups($0, SFText.translator) }
        let tiles = groups.map { ($0.moods + $0.genres).map { MoodTileItem(title: $0.title, params: $0.params) } }
        return SectionBody(data: tiles, failed: moods.failed, retry: { moods.retry() },
                           placeholderHeight: Self.categoryTileHeight * 3 + MoodGrid.gap * 2) { tiles in
            if !tiles.isEmpty {
                MoodGrid(ui: ui, tiles: tiles, palette: { _, i in i }, hint: SFText.t("radio.openPlaylistsHint"),
                         onPress: { tile in ui.open(.mood(params: tile.params, title: tile.title)) },
                         tileHeight: Self.categoryTileHeight, radius: 14, labelSize: 17)
            }
        }
        .padding(.top, 4).padding(.bottom, 24)
        .plainRow()
    }

    @ViewBuilder private var recentsOrEmpty: some View {
        if !model.recents.isEmpty {
            SectionHeader(title: SFText.t("search.recents"), action: (SFText.t("search.clear"), { model.clearRecents() })).plainRow()
            ForEach(model.recents, id: \.self) { q in
                RecentRow(query: q) {
                    model.setText(q)
                    model.remember(q)
                }
                .plainRow()
            }
        } else if inLibrary {
            SFEmptyState(symbol: "square.stack", title: SFText.t("search.library.empty.title"),
                         message: SFText.t("search.library.empty.message")).padding(.top, 60).plainRow()
        } else {
            SFEmptyState(symbol: "magnifyingglass", title: SFText.t("search.empty.title"),
                         message: SFText.t("search.empty.message")).padding(.top, 60).plainRow()
        }
    }

    private var spinner: some View {
        ProgressView().tint(SFTheme.secondaryText(scheme))
            .accessibilityLabel(SFText.t("search.inProgress"))
            .frame(maxWidth: .infinity).padding(.top, 80)
            .plainRow()
    }

    // MARK: Library

    @ViewBuilder private var libraryContent: some View {
        if let index = libraryIndex, let q = query {
            let r = LibrarySearch.search(index, q)
            let context = PlayContext(type: .search, title: q)
            if r.isEmpty {
                SFEmptyState(symbol: "magnifyingglass", title: SFText.t("search.library.noResults.title", ["query": .string(q)]),
                             message: SFText.t("search.library.noResults.message")).padding(.top, 60).plainRow()
            }
            if !r.songs.isEmpty {
                SectionHeader(title: SFText.t("search.filter.songs")).plainRow()
                songRows(r.songs, limit: nil, context: context) { model.remember(q) }
            }
            if !r.albums.isEmpty {
                SectionHeader(title: SFText.t("search.filter.albums")).plainRow()
                ForEach(r.albums, id: \.id) { albumRow($0) }
            }
            if !r.artists.isEmpty {
                SectionHeader(title: SFText.t("search.filter.artists")).plainRow()
                ForEach(r.artists, id: \.id) { artistRow($0) }
            }
            if !r.playlists.isEmpty {
                SectionHeader(title: SFText.t("search.filter.playlists")).plainRow()
                ForEach(r.playlists, id: \.id) { p in
                    let route = MusicRoute.playlist(id: p.id)
                    Button { rememberShown(); ui.open(route) } label: {
                        MediaRowView(title: p.name, subtitle: joinParts([SFText.t("search.kind.playlist"), SFText.translator.trackCount(p.trackCount)]), round: false) {
                            PlaylistArtwork(summary: p, size: 56, radius: 8)
                        }
                    }
                    .buttonStyle(RowPressStyle())
                    .musicZoomSource(route)
                    .plainRow()
                }
            }
        } else {
            spinner
        }
    }

    // MARK: Catalog

    @ViewBuilder private var catalogContent: some View {
        switch model.status {
        case .error:
            SFEmptyState(symbol: "wifi.exclamationmark", title: SFText.t("search.failed.title"),
                         message: SFText.t("search.failed.message"), retry: { model.retry() })
                .padding(.top, 60).plainRow()
        default:
            if let shown = model.shown {
                results(shown.results, query: shown.query)
            } else {
                spinner
            }
        }
    }

    @ViewBuilder private func results(_ r: SearchResults, query q: String) -> some View {
        let context = PlayContext(type: .search, title: q)
        let filter = model.filter
        let empty = filter.kind.map { r.count($0) == 0 } ?? (r.songs.isEmpty && r.albums.isEmpty && r.artists.isEmpty && r.playlists.isEmpty)
        if empty, case .done = model.status {
            SFEmptyState(symbol: "magnifyingglass", title: SFText.t("search.noResults.\(filter.rawValue)", ["query": .string(q)]),
                         message: SFText.t("search.noResults.message")).padding(.top, 60).plainRow()
        }
        switch filter {
        case .songs:
            songRows(r.songs, limit: nil, context: context) { model.remember(q) }
        case .albums:
            ForEach(r.albums, id: \.id) { albumRow($0) }
        case .artists:
            ForEach(r.artists, id: \.id) { artistRow($0) }
        case .playlists:
            ForEach(r.playlists, id: \.id) { playlistRow($0) }
        case .all:
            allView(r, context: context, query: q)
        }
        if let kind = filter.kind, case .done = model.status, !empty {
            moreFooter(kind)
        }
    }

    @ViewBuilder private func allView(_ r: SearchResults, context: PlayContext, query q: String) -> some View {
        if let best = r.artists.first {
            BestResultCard(artist: best, starting: startingArtist == best.id,
                           open: { openArtist(best) }, play: { playArtist(best) })
                .plainRow()
        }
        if !r.songs.isEmpty {
            SectionHeader(title: SFText.t("search.filter.songs"), action: r.songs.count > Self.topSongs ? showAll(.songs) : nil).plainRow()
            songRows(r.songs, limit: Self.topSongs, context: context) { model.remember(q) }
        }
        if !r.albums.isEmpty {
            SectionHeader(title: SFText.t("search.filter.albums"), action: showAll(.albums)).plainRow()
            Carousel {
                ForEach(r.albums, id: \.id) { a in
                    let route = MusicRoute.album(id: a.id, seed: a)
                    Button { rememberShown(); ui.open(route) } label: {
                        MediaTile(title: a.title, subtitle: a.artists.joined(separator: ", "), size: 118) {
                            SFArtwork(url: a.artworkUrl, size: 118, radius: 12).musicZoomSource(route)
                        }
                    }
                    .buttonStyle(PressOpacityStyle(pressed: 0.6))
                }
            }
            .plainRow()
        }
        let others = Array(r.artists.dropFirst())
        if !others.isEmpty {
            SectionHeader(title: SFText.t("search.filter.artists"), action: showAll(.artists)).plainRow()
            Carousel {
                ForEach(others, id: \.id) { a in
                    Button { openArtist(a) } label: {
                        VStack(spacing: 5) {
                            SFArtwork(url: a.artworkUrl, size: 118, radius: 59)
                            Text(a.name).font(.sf(14, weight: .semibold)).foregroundStyle(SFTheme.text(scheme))
                                .lineLimit(1).multilineTextAlignment(.center)
                        }
                        .frame(width: 118)
                    }
                    .buttonStyle(PressOpacityStyle(pressed: 0.6))
                }
            }
            .plainRow()
        }
        if !r.playlists.isEmpty {
            SectionHeader(title: SFText.t("search.filter.playlists"),
                          action: r.playlists.count > Self.topPlaylists ? showAll(.playlists) : nil).plainRow()
            ForEach(r.playlists.prefix(Self.topPlaylists), id: \.id) { playlistRow($0) }
        }
    }

    private func showAll(_ filter: SearchModel.Filter) -> (title: String, run: () -> Void) {
        (SFText.t("search.showAll"), { model.filter = filter })
    }

    @ViewBuilder private func moreFooter(_ kind: SearchResults.Kind) -> some View {
        if model.shownMoreLoading == kind {
            ProgressView().tint(SFTheme.secondaryText(scheme)).accessibilityLabel(SFText.t("search.loadingMore"))
                .frame(maxWidth: .infinity).padding(.vertical, 20).plainRow()
        } else if model.shownMoreFailed == kind {
            Button { model.loadMore(kind, force: true) } label: {
                Text(SFText.t("search.moreFailed")).font(.sf(15, weight: .medium)).foregroundStyle(SFTheme.accent(scheme))
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            .buttonStyle(PressOpacityStyle())
            .plainRow()
        } else {
            // reaching the end of the list asks for the next page (SF onEndReached)
            Color.clear.frame(height: 1).onAppear { model.loadMore(kind) }.plainRow()
        }
    }

    // MARK: rows

    @ViewBuilder private func songRows(_ songs: [Track], limit: Int?, context: PlayContext, remember: @escaping () -> Void) -> some View {
        let shown = limit.map { Array(songs.prefix($0)) } ?? songs
        ForEach(Array(shown.enumerated()), id: \.offset) { i, t in
            TrackRow(track: t, playing: music.state.queue.current?.id == t.id, liked: ui.isLiked(t),
                     menu: AnyView(TrackMenuItems(track: t, ui: ui, context: context)))
                .contentShape(Rectangle())
                .onTapGesture {
                    remember()
                    ui.playAll(songs, from: i, context: context)
                }
                .contextMenu { TrackMenuItems(track: t, ui: ui, context: context) }
                .trackSwipes(t, ui)
                .plainRow()
        }
    }

    private func albumRow(_ a: AlbumSummary) -> some View {
        let route = MusicRoute.album(id: a.id, seed: a)
        let subtitle = [SFText.t("search.kind.album"), a.artists.joined(separator: ", "), a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return Button { rememberShown(); ui.open(route) } label: {
            MediaRowView(title: a.title, subtitle: subtitle, round: false) {
                SFArtwork(url: a.artworkUrl, size: 56, radius: 8).musicZoomSource(route)
            }
        }
        .buttonStyle(RowPressStyle())
        .plainRow()
    }

    private func artistRow(_ a: ArtistSummary) -> some View {
        Button { openArtist(a) } label: {
            MediaRowView(title: a.name, subtitle: SFText.t("search.kind.artist"), round: true) {
                SFArtwork(url: a.artworkUrl, size: 56, radius: 28)
            }
        }
        .buttonStyle(RowPressStyle())
        .plainRow()
    }

    private func playlistRow(_ p: RemotePlaylistSummary) -> some View {
        let route = MusicRoute.ytplaylist(id: p.id, seed: p)
        return Button { rememberShown(); ui.open(route) } label: {
            MediaRowView(title: p.title, subtitle: joinParts([SFText.t("search.kind.playlist"), p.subtitle]), round: false) {
                SFArtwork(url: p.artworkUrl, size: 56, radius: 8).musicZoomSource(route)
            }
        }
        .buttonStyle(RowPressStyle())
        .plainRow()
    }

    // MARK: actions

    /// The search to remember when something is opened: the Library query, or the query of the results shown.
    private func rememberShown() {
        if inLibrary { model.remember(query ?? "") } else { model.remember(model.shown?.query ?? "") }
    }

    private func openArtist(_ a: ArtistSummary) {
        rememberShown()
        ui.open(.artist(id: a.id, seed: a))
    }

    /// Best result's play button: the artist's top songs (SF playArtist).
    private func playArtist(_ a: ArtistSummary) {
        guard startingArtist == nil else { return }
        model.remember(model.shown?.query ?? "")
        startingArtist = a.id
        let youtube = music.youtube
        Task {
            defer { startingArtist = nil }
            do {
                let detail = try await youtube.artist(a.id)
                guard !detail.topTracks.isEmpty else {
                    ui.toast.show(SFText.t("search.nothingToPlay", ["name": .string(a.name)]), symbol: "exclamationmark.triangle")
                    return
                }
                ui.playAll(detail.topTracks, from: 0, context: PlayContext(type: .artist, id: a.id, title: a.name))
            } catch {
                ui.toast.show(SFText.t("search.playFailed", ["name": .string(a.name)]), symbol: "exclamationmark.triangle")
            }
        }
    }
}

/// "Best result" card (SF BestResultCard): fill, radius 20, artist circle 76, label 12/700, name 22/800, kind 13, accent
/// play circle 48 (a spinner while the top songs are read).
private struct BestResultCard: View {
    let artist: ArtistSummary
    let starting: Bool
    let open: () -> Void
    let play: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            SFArtwork(url: artist.artworkUrl, size: 76, radius: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(SFText.t("search.bestResult")).font(.sf(12, weight: .bold)).tracking(0.5).foregroundStyle(SFTheme.secondaryText(scheme))
                Text(artist.name).font(.sf(22, weight: .heavy)).tracking(-0.4).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                Text(SFText.t("search.kind.artist")).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: play) {
                ZStack {
                    Circle().fill(SFTheme.accent(scheme))
                    if starting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white)
                    }
                }
                .frame(width: 48, height: 48)
            }
            .buttonStyle(PressOpacityStyle())
            .accessibilityLabel(SFText.t("common.playTitle", ["title": .string(artist.name)]))
        }
        .padding(14)
        .background(SFTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SFText.t("search.bestResultA11y", ["name": .string(artist.name)]))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .padding(.horizontal, SFTheme.contentMargin)
        .padding(.top, 12)
    }
}

/// Recent search row (SF RecentRow): clock symbol 18, text 16.
private struct RecentRow: View {
    let query: String
    let run: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: run) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 18)).foregroundStyle(SFTheme.secondaryText(scheme))
                Text(query).font(.sf(16)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SFTheme.contentMargin)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityHint(SFText.t("search.repeatHint"))
    }
}

/// Row of an album, artist or playlist (SF `MediaRow`): artwork 56 (round for artists), title 16/600, subtitle 13,
/// padding 20 × 6.
struct MediaRowView<Art: View>: View {
    let title: String
    let subtitle: String?
    let round: Bool
    @ViewBuilder let artwork: () -> Art
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            artwork()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sf(16, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SFTheme.contentMargin).padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Pressed row: the fill stays on the row, the content dims (SF ZoomPressable rows).
struct RowPressStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? SFTheme.fill(scheme) : .clear)
    }
}

private extension View {
    /// A full-width list row without insets, separator or background.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

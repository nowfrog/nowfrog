import NowfrogCore
import SwiftUI

/// Library tab (SF `library.tsx`): large title with layout toggle, +, settings and profile; chips Playlists / Albums /
/// Artists / Downloaded; list rows artwork 60 in rows of 76 or a 2-column grid (gap 16);
/// Liked always first.
struct LibraryScreen: View {
    let ui: MusicUI
    private enum Filter: Hashable { case playlists, albums, artists, downloaded }
    @State private var filter: Filter = .playlists
    @State private var width: CGFloat = 390
    @State private var playlists: [PlaylistSummary] = []
    @State private var likedCount = 0
    @State private var albums: [AlbumSummary] = []
    @State private var artists: [ArtistSummary] = []
    @State private var layouts: [LayoutFilter: CollectionLayout] = [:]
    @State private var readError = false
    @State private var naming: NameAlert?
    @State private var deleting: PlaylistSummary?
    /// Downloaded filter (SF downloadedRows): collections as "kind\0id" and every track with a download, in request order.
    @State private var downloadedCollections: Set<String> = []
    @State private var downloadedTracks: [Track] = []
    @State private var removingDownload: RemovingDownload?
    @Environment(\.colorScheme) private var scheme

    private var library: MusicLibrary { ui.music.library }
    private var current: Filter { filter }
    private var layoutFilter: LayoutFilter? { current == .playlists ? .playlists : current == .albums ? .albums : nil }
    private func layout(_ f: LayoutFilter) -> CollectionLayout { layouts[f] ?? f.defaultLayout }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                LargeTitleHeader(title: SFText.t("tabs.library")) { titleButtons }
                FilterChips(options: [(Filter.playlists, SFText.t("library.filter.playlists")),
                                      (Filter.albums, SFText.t("library.filter.albums")),
                                      (Filter.artists, SFText.t("library.filter.artists")),
                                      (Filter.downloaded, SFText.t("library.filter.downloaded"))],
                            selection: $filter)
                    .padding(.top, 6).padding(.bottom, 8)
                content
            }
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(SFTheme.background(scheme))
        .overlay(alignment: .top) { TopFade() }
        .task(id: ui.version) { await reload() }
        .task(id: ui.downloads.listVersion) { await reloadDownloads() }
        .alert(SFText.t("downloads.removeConfirm.title"),
               isPresented: Binding(get: { removingDownload != nil }, set: { if !$0 { removingDownload = nil } }),
               presenting: removingDownload) { r in
            Button(SFText.t("common.remove"), role: .destructive) { ui.downloads.removeCollectionDownload(r.kind, r.id) }
            Button(SFText.t("common.cancel"), role: .cancel) {}
        } message: { r in Text(SFText.t("downloads.removeConfirm.message", ["title": .string(r.title)])) }
        .namePrompt($naming) { alert, name in submit(alert, name) }
        .confirmationDialog(SFText.t("menu.deleteConfirm.title", ["name": .string(deleting?.name ?? "")]),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { p in
            Button(SFText.t("menu.delete"), role: .destructive) { delete(p) }
        }
    }

    private var titleButtons: some View {
        HStack(spacing: 10) {
            if let lf = layoutFilter {
                let toGrid = layout(lf) == .list
                GlassCircleButton(symbol: toGrid ? "square.grid.2x2" : "list.bullet",
                                  label: SFText.t(toGrid ? "library.layout.showGrid" : "library.layout.showList")) { toggleLayout(lf) }
            }
            GlassCircleButton(symbol: "plus", label: SFText.t("playlist.add.promptTitle")) {
                naming = .create
            }
            GlassCircleButton(symbol: "gearshape", label: SFText.t("nav.settings")) { ui.showSettings = true }
            ProfileTitleButton(ui: ui)
        }
    }

    @ViewBuilder private var content: some View {
        if readError {
            SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("library.readError.title"), retry: { Task { await reload() } })
        } else {
            switch current {
            case .playlists: playlistsView
            case .albums: albumsView
            case .artists: artistsView
            case .downloaded: downloadedView
            }
        }
    }

    // MARK: playlists

    private var likedSubtitle: String {
        SFText.t("library.playlistSubtitle", ["tracks": .string(SFText.t("common.trackCount", ["count": .number(Double(likedCount))]))])
    }

    @ViewBuilder private var playlistsView: some View {
        if layout(.playlists) == .list {
            CollectionRow(title: SFText.t("tabs.liked"), subtitle: likedSubtitle, download: (.liked, DownloadView.likedCollectionId)) { LikedArtwork(size: 60, radius: 10).musicZoomSource(.liked) }
                .onTapGesture { ui.open(.liked) }
                .contextMenu { likedMenu }
            ForEach(playlists, id: \.id) { p in
                CollectionRow(title: p.name, subtitle: subtitle(p), download: (.playlist, String(p.id))) { PlaylistArtwork(summary: p, size: 60, radius: 10).musicZoomSource(.playlist(id: p.id)) }
                    .onTapGesture { ui.open(.playlist(id: p.id)) }
                    .contextMenu { playlistMenu(p) }
            }
            if playlists.isEmpty { emptyPlaylists }
        } else {
            grid(count: playlists.count + 1) { i, tile in
                if i == 0 {
                    GridTile(title: SFText.t("tabs.liked"), subtitle: likedSubtitle, size: tile) { LikedArtwork(size: tile, radius: 12).musicZoomSource(.liked) }
                        .onTapGesture { ui.open(.liked) }
                        .contextMenu { likedMenu }
                } else {
                    let p = playlists[i - 1]
                    GridTile(title: p.name, subtitle: subtitle(p), size: tile) { PlaylistArtwork(summary: p, size: tile, radius: 12).musicZoomSource(.playlist(id: p.id)) }
                        .onTapGesture { ui.open(.playlist(id: p.id)) }
                        .contextMenu { playlistMenu(p) }
                }
            }
        }
    }

    private var emptyPlaylists: some View {
        SFEmptyState(symbol: "music.note.list", title: SFText.t("library.empty.playlists.title"), message: SFText.t("library.empty.playlists.message"))
    }

    private func subtitle(_ p: PlaylistSummary) -> String {
        SFText.t("library.playlistSubtitle", ["tracks": .string(SFText.t("common.trackCount", ["count": .number(Double(p.trackCount))]))])
    }

    /// Play and Shuffle of a collection read on demand (SF library `playItems`).
    @ViewBuilder private func playItems(_ context: PlayContext, _ load: @escaping @Sendable () async throws -> [Track]) -> some View {
        Section {
            Button { ui.playLoaded(context, shuffle: false, load) } label: { Label(SFText.t("common.play"), systemImage: "play.fill") }
            Button { ui.playLoaded(context, shuffle: true, load) } label: { Label(SFText.t("common.shuffle"), systemImage: "shuffle") }
        }
    }

    @ViewBuilder private var likedMenu: some View {
        let lib = self.library
        playItems(PlayContext(type: .liked, title: SFText.t("tabs.liked"))) { try await lib.likedTracks() }
    }

    @ViewBuilder private func playlistMenu(_ p: PlaylistSummary) -> some View {
        let lib = self.library, id = p.id
        let context = PlayContext(type: .playlist, id: String(p.id), title: p.name)
        let load: @Sendable () async throws -> [Track] = { try await lib.playlistTracks(id) }
        playItems(context, load)
        Section {
            Button { ui.enqueueLoaded(context, next: true, load) } label: { Label(SFText.t("common.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { ui.enqueueLoaded(context, next: false, load) } label: { Label(SFText.t("common.addToQueue"), systemImage: "text.line.last.and.arrowtriangle.forward") }
        }
        Section {
            Button { naming = .rename(p) } label: { Label(SFText.t("playlist.rename"), systemImage: "pencil") }
            Button(role: .destructive) { deleting = p } label: { Label(SFText.t("playlist.delete"), systemImage: "trash") }
        }
    }

    // MARK: albums and artists

    @ViewBuilder private var albumsView: some View {
        if albums.isEmpty {
            SFEmptyState(symbol: "square.stack", title: SFText.t("library.empty.albums.title"), message: SFText.t("library.empty.albums.message"))
        } else if layout(.albums) == .list {
            ForEach(albums, id: \.id) { a in
                CollectionRow(title: a.title, subtitle: albumSubtitle(a), download: (.album, a.id)) { SFArtwork(url: a.artworkUrl, size: 60, radius: 10).musicZoomSource(.album(id: a.id, seed: nil)) }
                    .onTapGesture { ui.open(.album(id: a.id, seed: a)) }
                    .contextMenu { albumMenu(a) }
            }
        } else {
            grid(count: albums.count) { i, tile in
                let a = albums[i]
                GridTile(title: a.title, subtitle: a.artists.joined(separator: ", "), size: tile) { SFArtwork(url: a.artworkUrl, size: tile, radius: 10).musicZoomSource(.album(id: a.id, seed: nil)) }
                    .onTapGesture { ui.open(.album(id: a.id, seed: a)) }
                    .contextMenu { albumMenu(a) }
            }
        }
    }

    private func albumSubtitle(_ a: AlbumSummary) -> String {
        ([SFText.t("home.release.album")] + [a.artists.joined(separator: ", ")]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func albumMenu(_ a: AlbumSummary) -> some View {
        let youtube = ui.music.youtube, id = a.id
        playItems(PlayContext(type: .album, id: a.id, title: a.title)) { try await youtube.album(id).tracks }
        Section {
            Button(role: .destructive) {
                Task {
                    do { try await library.unsaveAlbum(a.id); ui.toast.show(SFText.t("album.removed")) }
                    catch { ui.toast.show(SFText.t("library.albumRemoveFailed"), symbol: "exclamationmark.triangle") }
                }
            } label: { Label(SFText.t("library.removeFromLibrary"), systemImage: "minus.circle") }
        }
    }

    @ViewBuilder private var artistsView: some View {
        if artists.isEmpty {
            SFEmptyState(symbol: "music.microphone", title: SFText.t("library.empty.artists.title"), message: SFText.t("library.empty.artists.message"))
        } else {
            ForEach(artists, id: \.id) { a in
                CollectionRow(title: a.name, subtitle: nil) { SFArtwork(url: a.artworkUrl, size: 60, radius: 30) }
                    .onTapGesture { ui.open(.artist(id: a.id, seed: a)) }
                    .contextMenu { artistMenu(a) }
            }
        }
    }

    @ViewBuilder private func artistMenu(_ a: ArtistSummary) -> some View {
        let youtube = ui.music.youtube, id = a.id
        Section {
            Button { ui.playLoaded(PlayContext(type: .artist, id: a.id, title: a.name), shuffle: false) { try await youtube.artist(id).topTracks } } label: {
                Label(SFText.t("common.play"), systemImage: "play.fill")
            }
        }
        Section {
            Button(role: .destructive) {
                Task {
                    do { try await library.unfollowArtist(a.id); ui.toast.show(SFText.t("library.unfollowed", ["name": .string(a.name)])) }
                    catch { ui.toast.show(SFText.t("library.unfollowFailed"), symbol: "exclamationmark.triangle") }
                }
            } label: { Label(SFText.t("library.unfollow"), systemImage: "person.badge.minus") }
        }
    }

    // MARK: downloaded

    private struct RemovingDownload { let kind: CollectionKind; let id: String; let title: String }

    private func isDownloaded(_ kind: CollectionKind, _ id: String) -> Bool { downloadedCollections.contains("\(kind.rawValue)\u{0}\(id)") }
    private var downloadsContext: PlayContext { PlayContext(type: .downloads, title: SFText.t("library.filter.downloaded")) }

    /// Liked, playlists and albums with a download (in Library order), then every track with a download under "Songs"
    /// (SF downloadedRows); each collection has Remove Download in its menu, with the page button's confirmation.
    @ViewBuilder private var downloadedView: some View {
        let likedDown = isDownloaded(.liked, DownloadView.likedCollectionId)
        let lists = playlists.filter { isDownloaded(.playlist, String($0.id)) }
        let albumsDown = albums.filter { isDownloaded(.album, $0.id) }
        let hasCollections = likedDown || !lists.isEmpty || !albumsDown.isEmpty
        if !hasCollections && downloadedTracks.isEmpty {
            SFEmptyState(symbol: "arrow.down.circle", title: SFText.t("library.empty.downloaded.title"),
                         message: SFText.t("library.empty.downloaded.message"))
        } else {
            if likedDown {
                let menu = downloadedMenu(.liked, DownloadView.likedCollectionId, SFText.t("tabs.liked")) { likedMenu }
                CollectionRow(title: SFText.t("tabs.liked"), subtitle: likedSubtitle, download: (.liked, DownloadView.likedCollectionId),
                              menu: AnyView(menu)) {
                    LikedArtwork(size: 60, radius: 10)
                }
                .onTapGesture { ui.open(.liked) }
                .contextMenu { menu }
            }
            ForEach(lists, id: \.id) { p in
                let menu = downloadedMenu(.playlist, String(p.id), p.name) { playlistMenu(p) }
                CollectionRow(title: p.name, subtitle: subtitle(p), download: (.playlist, String(p.id)), menu: AnyView(menu)) { PlaylistArtwork(summary: p, size: 60, radius: 10) }
                    .onTapGesture { ui.open(.playlist(id: p.id)) }
                    .contextMenu { menu }
            }
            ForEach(albumsDown, id: \.id) { a in
                let menu = downloadedMenu(.album, a.id, a.title) { albumMenu(a) }
                CollectionRow(title: a.title, subtitle: albumSubtitle(a), download: (.album, a.id), menu: AnyView(menu)) { SFArtwork(url: a.artworkUrl, size: 60, radius: 10) }
                    .onTapGesture { ui.open(.album(id: a.id, seed: a)) }
                    .contextMenu { menu }
            }
            if hasCollections && !downloadedTracks.isEmpty { SectionHeader(title: SFText.t("library.section.tracks")) }
            ForEach(Array(downloadedTracks.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t, playing: ui.music.state.queue.current?.id == t.id, liked: ui.isLiked(t), menu: AnyView(TrackMenuItems(track: t, ui: ui)))
                    .onTapGesture { ui.playAll(downloadedTracks, from: i, context: downloadsContext) }
                    .contextMenu { TrackMenuItems(track: t, ui: ui) }
            }
        }
    }

    /// Menu of a collection in Downloaded (SF downloadedProps): Remove Download (with the page button's confirmation)
    /// above the collection's own menu.
    private func downloadedMenu<M: View>(_ kind: CollectionKind, _ id: String, _ title: String, @ViewBuilder _ menu: () -> M) -> some View {
        Group {
            Section {
                Button(role: .destructive) { removingDownload = RemovingDownload(kind: kind, id: id, title: title) } label: {
                    Label(SFText.t("menu.download.remove"), systemImage: "trash")
                }
            }
            menu()
        }
    }

    private func reloadDownloads() async {
        guard let rows = try? await library.downloadedCollections(), let records = try? await library.downloads() else { return }
        downloadedCollections = Set(rows.map { "\($0.kind)\u{0}\($0.id)" })
        downloadedTracks = records.map(\.track)
    }

    // MARK: grid

    private func grid<Cell: View>(count: Int, @ViewBuilder cell: @escaping (Int, CGFloat) -> Cell) -> some View {
        let tile = ((width - 2 * SFTheme.contentMargin - 16) / 2).rounded(.down)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(CollectionLayout.gridRows(Array(0..<count), columns: 2), id: \.self) { row in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(row, id: \.self) { i in cell(i, tile) }
                }
            }
        }
        .padding(.horizontal, SFTheme.contentMargin).padding(.top, 8)
    }

    // MARK: data

    private func reload() async {
        do {
            playlists = try await library.listPlaylists()
            likedCount = try await library.collectionCounts().likes
            albums = try await library.savedAlbums()
            artists = try await library.followedArtists()
            for f in LayoutFilter.allCases { layouts[f] = CollectionLayout.parse(try await library.setting(f.settingKey), filter: f) }
            readError = false
        } catch {
            readError = true
        }
    }

    private func toggleLayout(_ f: LayoutFilter) {
        let next = layout(f).other
        layouts[f] = next
        Task {
            do { try await library.setSetting(f.settingKey, next.rawValue) }
            catch { ui.toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle") }
        }
    }

    private func submit(_ alert: NameAlert, _ name: String) {
        Task {
            switch alert {
            case .create:
                do {
                    let id = try await library.createPlaylist(name)
                    filter = .playlists
                    ui.open(.playlist(id: id))   // as Apple Music: the new playlist opens
                } catch {
                    ui.toast.show(SFText.t("playlist.createFailed"), symbol: "exclamationmark.triangle")
                }
            case .rename(let p):
                do { try await library.renamePlaylist(p.id, name) }
                catch { ui.toast.show(SFText.t("playlist.renameFailed"), symbol: "exclamationmark.triangle") }
            case .missingName:
                break   // handled by NamePrompt
            }
        }
    }

    private func delete(_ p: PlaylistSummary) {
        Task {
            do {
                try await library.deletePlaylist(p.id)
                if let url = PlaylistCoverFiles.url(p.coverPath) { try? FileManager.default.removeItem(at: url) }
                ui.toast.show(SFText.t("playlist.deleted", ["name": .string(p.name)]))
            } catch {
                ui.toast.show(SFText.t("playlist.deleteFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }
}

/// List row of a collection: artwork 60, row height 76, title 17/600, subtitle 14.
struct CollectionRow<Art: View>: View {
    let title: String
    let subtitle: String?
    /// Downloaded collection: a filled arrow before the subtitle (SF CollectionDownloadMark).
    var download: (kind: CollectionKind, id: String)?
    /// Items of a "⋯" button at the end of the row (SF CollectionRow menuButton: Library › Downloaded).
    var menu: AnyView?
    @ViewBuilder let artwork: () -> Art
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 14) {
            artwork()
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.sf(17, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                if let subtitle {
                    HStack(spacing: 5) {
                        if let download { CollectionDownloadMark(kind: download.kind, id: download.id) }
                        Text(subtitle).font(.sf(14)).foregroundStyle(SFTheme.secondaryText(scheme)).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
            if let menu {
                Menu { menu } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(SFTheme.secondaryText(scheme))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .accessibilityLabel(SFText.t("menu.moreActions", ["title": .string(title)]))
                .padding(.trailing, -14)
            }
        }
        .padding(.horizontal, SFTheme.contentMargin)
        .frame(height: 76)
        .contentShape(Rectangle())
    }
}

/// Grid tile: artwork plus title 15/600 and subtitle 13.
struct GridTile<Art: View>: View {
    let title: String
    let subtitle: String
    let size: CGFloat
    @ViewBuilder let artwork: () -> Art
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            artwork()
            Text(title).font(.sf(15, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
            Text(subtitle).font(.sf(13)).foregroundStyle(SFTheme.secondaryText(scheme)).lineLimit(1)
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Name prompts: new playlist, rename, and the "name missing" alert whose OK reopens the prompt.
indirect enum NameAlert: Identifiable {
    case create
    case rename(PlaylistSummary)
    case missingName(then: NameAlert)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let p): return "rename-\(p.id)"
        case .missingName: return "missing"
        }
    }
    var title: String {
        switch self {
        case .create: return SFText.t("playlist.add.promptTitle")
        case .rename: return SFText.t("playlist.renameTitle")
        case .missingName: return SFText.t("menu.nameMissing.title")
        }
    }
    var message: String {
        switch self {
        case .create: return SFText.t("playlist.add.promptMessage")
        case .rename: return ""   // SF renames with the title only
        case .missingName: return SFText.t("menu.nameMissing.message")
        }
    }
    var initial: String { if case .rename(let p) = self { return p.name }; return "" }
}

/// Name prompt (SF `promptPlaylistName`): the draft lives in the presenting screen, the name is trimmed and checked
/// before the alert closes; a blank name shows "Name missing", whose OK reopens the prompt after the dismissal.
struct NamePrompt: ViewModifier {
    @Binding var alert: NameAlert?
    /// Called with a trimmed, non-blank name.
    let submit: (NameAlert, String) -> Void
    /// Message of "Name missing" (the Add to playlist sheet says "…for the new playlist").
    var missingMessage = SFText.t("menu.nameMissing.message")
    @State private var draft = ""

    func body(content: Content) -> some View {
        content
            .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }), presenting: alert) { a in
                if case .missingName(let then) = a {
                    Button(SFText.t("common.ok")) { reopen(then) }
                } else {
                    TextField(SFText.t("playlist.namePlaceholder"), text: $draft)
                    Button(SFText.t("common.cancel"), role: .cancel) {}
                    Button(a.initial.isEmpty ? SFText.t("playlist.add.create") : SFText.t("common.save")) {
                        if let name = MusicLibrary.normalizedPlaylistName(draft) { submit(a, name) } else { reopen(.missingName(then: a)) }
                    }
                }
            } message: { a in Text(a.isMissingName ? missingMessage : a.message) }
            .onChange(of: alert?.id, initial: true) { _, _ in
                if let a = alert, !(a.isMissingName) { draft = a.initial }
            }
    }

    /// A new alert only after the current one has finished closing (SF `afterDismissal`).
    private func reopen(_ next: NameAlert) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            alert = next
        }
    }
}

extension NameAlert {
    var isMissingName: Bool { if case .missingName = self { return true }; return false }
}

extension View {
    func namePrompt(_ alert: Binding<NameAlert?>, missingMessage: String = SFText.t("menu.nameMissing.message"),
                    submit: @escaping (NameAlert, String) -> Void) -> some View {
        modifier(NamePrompt(alert: alert, submit: submit, missingMessage: missingMessage))
    }
}

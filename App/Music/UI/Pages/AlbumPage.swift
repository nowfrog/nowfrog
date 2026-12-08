import NowfrogCore
import SwiftUI

/// Album (SF `album/[id].tsx`): cover page; title 22/700, artist 20/400 (link), meta "Album · year" 13/500; numbered
/// rows (separator inset 60); footer "3 brani, 10 minuti" 13; toolbar save toggle (plus.circle / checkmark.circle).
struct AlbumPage: View {
    let ui: MusicUI
    let id: String
    let seed: AlbumSummary?
    @State private var album: AlbumDetail?
    @State private var failed = false
    @State private var pageColor = PageColor.fallback
    @State private var saved: Bool?
    @State private var savedVersion: Int?
    @State private var toggle = ToggleState.idle

    private var summary: AlbumSummary? { album?.summary ?? seed }
    private var tracks: [Track] { album?.tracks ?? [] }
    private var context: PlayContext { PlayContext(type: .album, id: id, title: summary?.title ?? "") }

    var body: some View {
        Group {
            if failed && album == nil {
                SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("album.loadFailed"), message: SFText.t("common.checkConnection"),
                             retry: { Task { await load() } })
            } else {
                page
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let s = summary, album != nil {
                    // downloading an album saves it to the library first (a removed album loses its download)
                    CollectionDownloadButton(store: ui.downloads, kind: .album, id: id, title: s.title, tracks: tracks,
                                             prepare: {
                                                 let saved = try await ui.music.library.isAlbumSaved(s.id)
                                                 if !saved { try await ui.music.library.saveAlbum(s) }
                                             },
                                             onColor: true)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let shown = toggle.shown(stored: saved, dataVersion: savedVersion) {
                    Button { tapSave() } label: { Image(systemName: shown ? "checkmark.circle" : "plus.circle") }
                        .accessibilityLabel(SFText.t(shown ? "album.saved" : "album.save"))
                        .accessibilityHint(SFText.t(shown ? "album.removeHint" : "album.addHint"))
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let s = summary, !tracks.isEmpty {
                    // Export only for a saved album (SF hides it otherwise)
                    CollectionMoreMenu(ui: ui, radioId: id, title: s.title, tracks: tracks, exportable: saved == true,
                                       label: SFText.t("album.moreActions"))
                }
            }
        }
        .task { await load() }
        .task(id: ui.version) {
            saved = try? await ui.music.library.isAlbumSaved(id)
            savedVersion = ui.version
        }
    }

    private var page: some View {
        CoverPage(pageColor: Color(hexString: pageColor), title: summary?.title ?? "", hasTracks: !tracks.isEmpty,
                  play: { ui.playAll(tracks, context: context) },
                  shuffle: { ui.playAll(tracks, context: context, shuffle: true) }) { size in
            SFArtwork(url: summary?.artworkUrl, size: size, radius: 0)
        } header: {
            VStack(spacing: 6) {
                CoverHeaderText(title: summary?.title ?? "",
                                subtitle: summary.map { $0.artists.joined(separator: ", ") },
                                meta: [SFText.t("home.release.album"), summary?.year].compactMap { $0 }.joined(separator: " · "),
                                subtitleAction: summary?.artistId.map { artistId in
                                    { ui.open(.artist(id: artistId, seed: ArtistSummary(id: artistId, name: summary?.artists.first ?? ""))) }
                                })
                CollectionDownloadStatus(store: ui.downloads, kind: .album, id: id, tracks: tracks, onColor: true)
            }
        } rows: {
            if album == nil {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(40).accessibilityLabel(SFText.t("album.loading"))
            } else if tracks.isEmpty {
                Text(SFText.t("album.noTracks")).font(.sf(15)).foregroundStyle(SFTheme.onColorSecondary)
                    .frame(maxWidth: .infinity).padding(32)
            } else {
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    VStack(spacing: 0) {
                        TrackRow(track: t, playing: ui.music.state.queue.current?.id == t.id, number: i + 1, liked: ui.isLiked(t), onColor: true, menu: AnyView(TrackMenuItems(track: t, ui: ui)))
                        OnColorSeparator(inset: 60)
                    }
                    .onTapGesture { ui.playAll(tracks, from: i, context: context) }
                    .contextMenu { TrackMenuItems(track: t, ui: ui) }
                    .trackSwipes(t, ui)
                }
                Text(SFText.translator.tracksSummary(tracks.map(\.durationSec))).font(.sf(13))
                    .foregroundStyle(SFTheme.onColorSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SFTheme.contentMargin).padding(.vertical, 16)
            }
        }
    }

    private func load() async {
        if let art = seed?.artworkUrl { pageColor = await PageColorCache.pageColor([art]) }
        do {
            let a = try await ui.music.youtube.album(id)
            album = a
            failed = false
            if let art = a.summary.artworkUrl, art != seed?.artworkUrl { pageColor = await PageColorCache.pageColor([art]) }
        } catch {
            // offline: a downloaded album opens from the library (SF album page fallback)
            if album == nil, let local = try? await ui.music.library.downloadedAlbumDetail(id) {
                album = local
                failed = false
            } else {
                failed = album == nil
            }
        }
    }

    /// Optimistic Save (SF toggle.ts): shown at once, reverted with a toast if the last write fails.
    private func tapSave() {
        guard let s = summary, let r = toggle.tap(stored: saved, dataVersion: savedVersion) else { return }
        toggle = r.state
        Task {
            var ok = true
            do { if r.value { try await ui.music.library.saveAlbum(s) } else { try await ui.music.library.unsaveAlbum(s.id) } }
            catch { ok = false }
            toggle = toggle.settled(seq: r.seq, ok: ok, versionAfter: ui.version + 1)
            if ok { ui.toast.show(SFText.t(r.value ? "album.added" : "album.removed"), symbol: r.value ? "checkmark.circle.fill" : "minus.circle") }
            else { ui.toast.show(SFText.t(r.value ? "album.saveFailed" : "album.unsaveFailed"), symbol: "exclamationmark.triangle") }
        }
    }
}

/// A YouTube Music playlist (SF `ytplaylist/[id].tsx`): loading state, then the cover page.
struct RemotePlaylistPage: View {
    let ui: MusicUI
    let id: String
    let seed: RemotePlaylistSummary?
    @State private var detail: RemotePlaylistDetail?
    @State private var failed = false
    @State private var pageColor = PageColor.fallback

    private var summary: RemotePlaylistSummary? { detail?.summary ?? seed }
    private var tracks: [Track] { detail?.tracks ?? [] }
    /// YouTube's title, else the one of the tapped tile, else "Playlist".
    private var title: String {
        if let t = detail?.summary.title, !t.isEmpty { return t }
        if let t = seed?.title, !t.isEmpty { return t }
        return SFText.t("playlist.title")
    }
    private var context: PlayContext { PlayContext(type: .ytplaylist, id: id, title: title) }

    var body: some View {
        Group {
            if failed && detail == nil {
                SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("ytplaylist.loadFailed"), message: SFText.t("common.checkConnection"),
                             retry: { Task { await load() } })
            } else {
                CoverPage(pageColor: Color(hexString: pageColor), title: title, hasTracks: !tracks.isEmpty,
                          play: { ui.playAll(tracks, context: context) },
                          shuffle: { ui.playAll(tracks, context: context, shuffle: true) },
                          radio: { ui.discovery.startRadio(.tracks(id: id, title: title, tracks: tracks)) }) { size in
                    SFArtwork(url: summary?.artworkUrl, size: size, radius: 0)
                } header: {
                    CoverHeaderText(title: title, subtitle: summary?.subtitle,
                                    meta: detail.map { _ in SFText.translator.collectionSummary(tracks.map(\.durationSec)) })
                } rows: {
                    if detail == nil {
                        ProgressView().tint(.white).frame(maxWidth: .infinity).padding(40)
                    } else if tracks.isEmpty {
                        SFEmptyState(symbol: "music.note.list", title: SFText.t("playlist.empty.title"),
                                     message: SFText.t("ytplaylist.emptyMessage"))
                            .environment(\.colorScheme, .dark)
                    }
                    ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                        VStack(spacing: 0) {
                            TrackRow(track: t, playing: ui.music.state.queue.current?.id == t.id, liked: ui.isLiked(t), onColor: true, menu: AnyView(TrackMenuItems(track: t, ui: ui)))
                            OnColorSeparator()
                        }
                        .onTapGesture { ui.playAll(tracks, from: i, context: context) }
                        .contextMenu { TrackMenuItems(track: t, ui: ui) }
                        .trackSwipes(t, ui)
                    }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let d = try await ui.music.youtube.remotePlaylist(id)
            detail = d
            failed = false
            if let art = d.summary.artworkUrl { pageColor = await PageColorCache.pageColor([art]) }
        } catch {
            failed = true
        }
    }
}

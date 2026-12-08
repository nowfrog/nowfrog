import NowfrogCore
import SwiftUI

/// A generated playlist (SF `mix/[id].tsx`): Weekly Discoveries (`weekly`) or a Daily Mix (`daily:N`). Coloured cover
/// as the Home tile, title, subtitle (the mix's artists or "30 songs never played · new every Monday"), "Updated
/// Monday"/"Updated today", Play, Shuffle and Radio (radio with the mix's tracks as seeds). It is the same playlist
/// shown in Home: if it regenerates meanwhile, the page follows.
struct MixPage: View {
    let ui: MusicUI
    let id: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if !ui.discovery.home.loaded {
                ProgressView().tint(SFTheme.secondaryText(scheme))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SFTheme.background(scheme))
                    .accessibilityLabel(SFText.t("mix.loading"))
            } else if let playlist = ui.discovery.playlist(id) {
                MixContent(ui: ui, playlist: playlist).id(playlist.id)
            } else {
                SFEmptyState(symbol: "music.note.list", title: SFText.t("mix.unavailable.title"), message: SFText.t("mix.unavailable.message"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SFTheme.background(scheme))
            }
        }
        .task { await ui.discovery.loadStoredIfNeeded() }
    }
}

private struct MixContent: View {
    let ui: MusicUI
    let playlist: GeneratedPlaylist

    var body: some View {
        let tracks = playlist.tracks
        // title and subtitle in the active language (the saved ones stay as they were in the database)
        let title = Home.generatedTitle(playlist, SFText.translator)
        let subtitle = Home.generatedSubtitle(playlist, SFText.translator)
        let context = Home.mixPlayContext(playlist, SFText.translator)
        let urls = Home.distinctArtworks(tracks)
        let meta = joinParts([Home.mixFreshness(playlist.id, SFText.translator),
                              tracks.isEmpty ? nil : SFText.translator.collectionSummary(tracks.map(\.durationSec))])
        CoverPage(pageColor: TilePalette.mix(playlist.id).accentColor, title: title, hasTracks: !tracks.isEmpty,
                  play: { ui.playAll(tracks, context: context) },
                  shuffle: { ui.playAll(tracks, context: context, shuffle: true) },
                  radio: { ui.discovery.startRadio(.tracks(id: playlist.id, title: title, tracks: tracks)) }) { size in
            // full width without the name on the cover: the title is right below, over its lower part
            MixArtwork(id: playlist.id, urls: urls, size: size, radius: 0)
        } header: {
            CoverHeaderText(title: title, subtitle: subtitle.isEmpty ? nil : subtitle, meta: meta.isEmpty ? nil : meta,
                            subtitleSecondary: true)
        } rows: {
            if tracks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list").font(.system(size: 44))
                    Text(SFText.t("mix.empty")).font(.system(size: 17, weight: .semibold))
                }
                .foregroundStyle(SFTheme.onColorSecondary)
                .frame(maxWidth: .infinity).padding(32)
            } else {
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
}

/// A mood or genre (SF `mood/[params].tsx`): large title, shelves of playlists with the titles as they arrive from
/// YouTube Music (a shelf without title gets only the space of one); tap = the playlist page.
struct MoodPage: View {
    let ui: MusicUI
    let params: String
    let title: String
    static let playlistTile: CGFloat = 140
    @State private var query: SourceQuery<[MoodShelf]>
    @Environment(\.colorScheme) private var scheme

    init(ui: MusicUI, params: String, title: String) {
        self.ui = ui
        self.params = params
        self.title = title
        let youtube = ui.music.youtube
        _query = State(initialValue: SourceQuery("mood:\(params)", cache: ui.discovery.cache) { try await youtube.moodPlaylists(params) })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LargeTitleHeader(title: title.isEmpty ? SFText.t("radio.moodsAndGenres") : title)
                content
            }
        }
        .background(SFTheme.background(scheme))
        .overlay(alignment: .top) { TopFade() }
        .task { await query.load() }
    }

    @ViewBuilder private var content: some View {
        if query.failed {
            SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("mood.error.title"), message: SFText.t("mood.error.message"),
                         retry: { query.retry() })
                .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
        } else if let data = query.data {
            // shelves without playlists: no empty header; if all of them are, the empty state
            let shelves = data.filter { !$0.playlists.isEmpty }
            if shelves.isEmpty {
                SFEmptyState(symbol: "music.note.list", title: SFText.t("mood.empty.title"), message: SFText.t("mood.empty.message"))
                    .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shelves.enumerated()), id: \.offset) { _, shelf in
                        if shelf.title.isEmpty {
                            Color.clear.frame(height: 22)
                        } else {
                            SectionHeader(title: shelf.title)
                        }
                        Carousel {
                            ForEach(Array(shelf.playlists.enumerated()), id: \.offset) { _, p in
                                Button { ui.open(.ytplaylist(id: p.id, seed: p)) } label: {
                                    MediaTile(title: p.title, subtitle: p.subtitle, size: Self.playlistTile) {
                                        SFArtwork(url: p.artworkUrl, size: Self.playlistTile, radius: 12)
                                            .musicZoomSource(.ytplaylist(id: p.id, seed: nil))
                                    }
                                }
                                .buttonStyle(PressScaleStyle())
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        } else {
            ProgressView().tint(SFTheme.secondaryText(scheme))
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
                .accessibilityLabel(SFText.t("mood.loading"))
        }
    }
}

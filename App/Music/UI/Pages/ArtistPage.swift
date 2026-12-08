import NowfrogCore
import SwiftUI

/// Artist (SF `artist/[id].tsx`): hero min(width, 0.5·height) under the status bar with parallax 0.5 and a bottom scrim
/// over 45 %; name 34/800; accent play button 52; Follow pill (height 38, radius 19; Radio arrives in M5); sections
/// Top Songs (5), Albums and Singles & EPs with "See All", Similar Artists.
struct ArtistPage: View {
    let ui: MusicUI
    let id: String
    let seed: ArtistSummary?
    @State private var artist: ArtistDetail?
    @State private var failed = false
    @State private var following: Bool?
    @State private var followVersion: Int?
    @State private var toggle = ToggleState.idle
    @State private var scroll: CGFloat = 0
    @State private var size: CGSize = CGSize(width: 390, height: 844)
    @Environment(\.colorScheme) private var scheme
    @Environment(\.musicTransitions) private var transitions

    private var name: String { artist?.name ?? seed?.name ?? "" }
    private var heroHeight: CGFloat { min(size.width, 0.5 * size.height) }
    private var context: PlayContext { PlayContext(type: .artist, id: id, title: name) }

    var body: some View {
        Group {
            if failed && artist == nil {
                SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("artist.loadFailed"), message: SFText.t("common.checkConnection"),
                             retry: { Task { await load() } })
            } else {
                content
            }
        }
        .background(SFTheme.background(scheme))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .navigationTitle(scroll > heroHeight - 24 - 59 ? name : "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .task(id: ui.version) {
            following = try? await ui.music.library.isFollowing(id)
            followVersion = ui.version
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                if let artist {
                    sections(artist)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40).accessibilityLabel(SFText.t("artist.loading"))
                }
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in scroll = y }
    }

    /// Pulled down: the photo stretches upward from the hero's bottom edge; scrolled up: it moves at half speed
    /// (no parallax in fade mode), always clipped to the hero (extended upward by the pull), as SF's `heroClip`.
    private var hero: some View {
        let pull = max(0, -scroll)
        let parallax = transitions == .full && scroll > 0 ? scroll * 0.5 : 0
        return Color.clear
            .frame(width: size.width, height: heroHeight)
            .background(alignment: .bottom) {
                SFArtwork(url: artist?.artworkUrl ?? seed?.artworkUrl, size: max(size.width, heroHeight + pull), radius: 0)
                    .frame(width: size.width, height: heroHeight + pull)
                    .clipped()
                    .offset(y: parallax)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: heroHeight * 0.45)
            }
            .overlay(alignment: .bottomLeading) { heroTitle }
            .mask(alignment: .bottom) { Rectangle().frame(height: heroHeight + pull) }
    }

    private var heroTitle: some View {
            HStack(alignment: .bottom) {
                Text(name).font(.sf(34, weight: .heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 12)
                Button { ui.playAll(artist?.topTracks ?? [], context: context) } label: {
                    Image(systemName: "play.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 52, height: 52).background(SFTheme.accent(scheme), in: Circle())
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                }
                .buttonStyle(PlayButtonStyle())
                .accessibilityLabel(SFText.t("common.playTitle", ["title": .string(name)]))
            }
            .padding(.horizontal, SFTheme.contentMargin).padding(.bottom, 16)
    }

    @ViewBuilder private func sections(_ a: ArtistDetail) -> some View {
        followPill.padding(.horizontal, SFTheme.contentMargin).padding(.top, 16)
        if !a.topTracks.isEmpty {
            SectionHeader(title: SFText.t("artist.popular"))
            ForEach(Array(a.topTracks.prefix(5).enumerated()), id: \.offset) { i, t in
                TrackRow(track: t, playing: ui.music.state.queue.current?.id == t.id, liked: ui.isLiked(t), menu: AnyView(TrackMenuItems(track: t, ui: ui)))
                    .onTapGesture { ui.playAll(a.topTracks, from: i, context: context) }
                    .contextMenu { TrackMenuItems(track: t, ui: ui) }
            }
        }
        shelf(SFText.t("artist.albums"), a.albums, more: a.albumsMore)
        shelf(SFText.t("artist.singles"), a.singles, more: a.singlesMore)
        if !a.similar.isEmpty {
            SectionHeader(title: SFText.t("artist.similar"))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(a.similar, id: \.id) { s in
                        Button { ui.open(.artist(id: s.id, seed: s)) } label: { ArtistCircle(artist: s, size: 76) }
                            .buttonStyle(PressScaleStyle())
                    }
                }
                .padding(.horizontal, SFTheme.contentMargin)
            }
        }
    }

    @ViewBuilder private func shelf(_ title: String, _ items: [AlbumSummary], more: String?) -> some View {
        if !items.isEmpty {
            SectionHeader(title: title, action: more.map { ref in (SFText.t("artist.seeAll"), { ui.open(.discography(artistId: id, ref: ref, title: title)) }) })
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items, id: \.id) { al in
                        Button { ui.open(.album(id: al.id, seed: al)) } label: {
                            GridTile(title: al.title, subtitle: al.year ?? "", size: 140) { SFArtwork(url: al.artworkUrl, size: 140, radius: 10).musicZoomSource(.album(id: al.id, seed: nil)) }
                        }
                        .buttonStyle(PressScaleStyle())
                    }
                }
                .padding(.horizontal, SFTheme.contentMargin)
            }
        }
    }

    /// Glass pill Follow / Following (optimistic, SF toggle.ts).
    @ViewBuilder private var followPill: some View {
        if let shown = toggle.shown(stored: following, dataVersion: followVersion) {
            Button { tapFollow() } label: {
                Text(SFText.t(shown ? "artist.following" : "artist.follow")).font(.sf(15, weight: .semibold))
                    .foregroundStyle(SFTheme.text(scheme))
                    .padding(.horizontal, 18).frame(height: 38)
            }
            .buttonStyle(PressOpacityStyle())
            .musicGlass(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .accessibilityHint(SFText.t(shown ? "artist.unfollowHint" : "artist.followHint"))
        }
    }

    private func tapFollow() {
        guard let r = toggle.tap(stored: following, dataVersion: followVersion) else { return }
        toggle = r.state
        let summary = artist?.summary ?? seed ?? ArtistSummary(id: id, name: name)
        Task {
            var ok = true
            do { if r.value { try await ui.music.library.followArtist(summary) } else { try await ui.music.library.unfollowArtist(id) } }
            catch { ok = false }
            toggle = toggle.settled(seq: r.seq, ok: ok, versionAfter: ui.version + 1)
            if !ok { ui.toast.show(SFText.t(r.value ? "artist.followFailed" : "artist.unfollowFailed", ["name": .string(name)]), symbol: "exclamationmark.triangle") }
        }
    }

    private func load() async {
        do { artist = try await ui.music.youtube.artist(id); failed = false } catch { failed = true }
    }
}

/// Discography (SF `discography/[id].tsx`): large title, 2-column grid, gaps 16/18.
struct DiscographyPage: View {
    let ui: MusicUI
    let artistId: String
    let ref: String
    let title: String
    @State private var items: [AlbumSummary]?
    @State private var failed = false
    @State private var width: CGFloat = 390
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LargeTitleHeader(title: title)
                if failed && items == nil {
                    SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("discography.loadFailed"), message: SFText.t("common.checkConnection"),
                                 retry: { Task { await load() } })
                } else if let items, items.isEmpty {
                    SFEmptyState(symbol: "square.stack", title: SFText.t("discography.empty.title"), message: SFText.t("discography.empty.message"))
                } else if let items {
                    let tile = ((width - 2 * SFTheme.contentMargin - 16) / 2).rounded(.down)
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(CollectionLayout.gridRows(items, columns: 2), id: \.first?.id) { row in
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(row, id: \.id) { al in
                                    Button { ui.open(.album(id: al.id, seed: al)) } label: {
                                        GridTile(title: al.title, subtitle: al.year ?? "", size: tile) { SFArtwork(url: al.artworkUrl, size: tile, radius: 10).musicZoomSource(.album(id: al.id, seed: nil)) }
                                    }
                                    .buttonStyle(PressScaleStyle())
                                }
                            }
                        }
                    }
                    .padding(.horizontal, SFTheme.contentMargin).padding(.top, 8)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40).accessibilityLabel(SFText.t("discography.loading"))
                }
            }
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(SFTheme.background(scheme))
        .task { await load() }
    }

    private func load() async {
        do { items = try await ui.music.youtube.discography(ref); failed = false } catch { failed = true }
    }
}

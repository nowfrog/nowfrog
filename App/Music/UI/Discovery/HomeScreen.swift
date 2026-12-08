import NowfrogCore
import SwiftUI

/// Home "For You" (SF `(tabs)/index.tsx`, mockup Main.dc.html): title, "Your Mixes", the "Weekly Discoveries" card,
/// "New Releases" (tap = album), "Recently Played" (tap = plays from that track) and the shortcut to Liked Songs.
/// Saved mixes and Weekly show at once; regenerations start a few seconds after opening (and when the app is back in
/// the foreground) and update the sections when they arrive. Sections without data are hidden; with nothing, the empty
/// state.
struct HomeScreen: View {
    let ui: MusicUI
    static let recentLimit = 20
    /// Tiles (mockup Main.dc.html): mixes 156 pt, recent 140, new releases 112.
    static let mixTile: CGFloat = 156
    static let recentTile: CGFloat = 140
    static let releaseTile: CGFloat = 112

    @State private var recent: [Track]?
    @State private var likedCount: Int?
    @State private var readError = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    private var discovery: DiscoveryModel { ui.discovery }
    private var feed: HomeFeed.State { discovery.home }
    private var loaded: Bool { recent != nil && likedCount != nil && feed.loaded }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LargeTitleHeader(title: SFText.t("home.forYou")) { SettingsTitleButton(ui: ui) }
                content
            }
        }
        .background(SFTheme.background(scheme))
        .overlay(alignment: .top) { TopFade() }
        .task(id: ui.version) { await reload() }
        .onAppear { discovery.refreshHome() }
        .onChange(of: scenePhase) { _, phase in
            // back in the foreground: mixes and Weekly checked again (regenerated only if expired)
            if phase == .active { discovery.refreshHome() }
        }
    }

    @ViewBuilder private var content: some View {
        if (recent == nil || likedCount == nil) && readError {
            SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("home.readError.title"),
                         message: SFText.t("home.readError.message"), retry: { Task { await reload() } })
                .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
        } else if loaded, let recent, let likedCount,
                  recent.isEmpty && likedCount == 0 && feed.weekly == nil && feed.mixes.isEmpty && feed.releases.isEmpty {
            SFEmptyState(symbol: "music.note.house", title: SFText.t("home.empty.title"), message: SFText.t("home.empty.message"))
                .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
        } else if loaded, let recent, let likedCount {
            sections(recent: recent, likedCount: likedCount)
        }
    }

    @ViewBuilder private func sections(recent: [Track], likedCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !feed.mixes.isEmpty {
                SectionHeader(title: SFText.t("home.yourMixes"))
                Carousel {
                    ForEach(feed.mixes, id: \.id) { m in MixTile(ui: ui, mix: m) }
                }
            }
            if let weekly = feed.weekly, !weekly.tracks.isEmpty {
                WeeklyCard(weekly: weekly, open: { ui.open(.mix(id: weekly.id)) }, play: { playMix(weekly) })
            }
            if !feed.releases.isEmpty {
                SectionHeader(title: SFText.t("home.newReleases"))
                Carousel {
                    ForEach(feed.releases, id: \.id) { r in releaseTile(r) }
                }
            }
            if !recent.isEmpty {
                SectionHeader(title: SFText.t("home.recent"))
                Carousel {
                    ForEach(Array(recent.enumerated()), id: \.offset) { i, t in
                        Button { playRecent(recent, i) } label: {
                            MediaTile(title: t.title, subtitle: t.artists.joined(separator: ", "), size: Self.recentTile) {
                                SFArtwork(url: t.artworkUrl, size: Self.recentTile, radius: 12)
                            }
                        }
                        .buttonStyle(PressScaleStyle())
                        .contextMenu { TrackMenuItems(track: t, ui: ui) }
                    }
                }
            }
            if likedCount > 0 { likedShortcut(likedCount) }
        }
        .padding(.bottom, 24)
    }

    /// A New Release: cover 112, title, "Single · Calcutta" (albums: only the artists); tap = album. VoiceOver also
    /// reads the reason ("Artist you follow").
    private func releaseTile(_ r: NewRelease) -> some View {
        let seed = AlbumSummary(id: r.id, title: r.title, artists: r.artists, artistId: r.artistId, year: r.year,
                                artworkUrl: r.artworkUrl, kind: r.kind)
        return Button { ui.open(.album(id: r.id, seed: seed)) } label: {
            MediaTile(title: r.title, subtitle: Home.releaseSubtitle(r, SFText.translator), size: Self.releaseTile) {
                SFArtwork(url: r.artworkUrl, size: Self.releaseTile, radius: 12).musicZoomSource(.album(id: r.id, seed: nil))
            }
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(Home.releaseAccessibilityLabel(r, SFText.translator))
    }

    /// Shortcut to Liked Songs: heart tile 56, name 17/700, track count 13, chevron.
    private func likedShortcut(_ count: Int) -> some View {
        let subtitle = SFText.translator.trackCount(count)
        return Button { ui.open(.liked) } label: {
            HStack(spacing: 12) {
                LikedArtwork(size: 56, radius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SFText.t("tabs.liked")).font(.system(size: 17, weight: .bold)).tracking(-0.2)
                        .foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(SFTheme.secondaryText(scheme))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(SFTheme.secondaryText(scheme))
            }
            .padding(10).padding(.trailing, 6)
            .background(SFTheme.fill(scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressOpacityStyle())
        .padding(.horizontal, SFTheme.contentMargin).padding(.top, 26)
        .accessibilityLabel(joinParts([SFText.t("tabs.liked"), subtitle], ", "))
    }

    private func playRecent(_ tracks: [Track], _ index: Int) {
        ui.playAll(tracks, from: index, context: PlayContext(type: .recent, title: SFText.t("home.recent")))
    }

    /// Title in the active language: "Playing from…" reads it from the context.
    private func playMix(_ p: GeneratedPlaylist) {
        ui.playAll(p.tracks, context: Home.mixPlayContext(p, SFText.translator))
    }

    private func reload() async {
        do {
            recent = try await ui.music.library.recentTracks(limit: Self.recentLimit)
            likedCount = try await ui.music.library.collectionCounts().likes
            readError = false
        } catch {
            readError = true
        }
    }
}

/// A Daily Mix tile (mockup: 156 pt, radius 14, shadow of its colour): covers of the first tracks on the colour with
/// "Mix N" at the bottom, the artists under it. Tap = the mix page, zooming from the cover.
private struct MixTile: View {
    let ui: MusicUI
    let mix: GeneratedPlaylist
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = TilePalette.mix(mix.id).accentColor
        let title = Home.generatedTitle(mix, SFText.translator)
        let subtitle = Home.generatedSubtitle(mix, SFText.translator)
        Button { ui.open(.mix(id: mix.id)) } label: {
            VStack(alignment: .leading, spacing: 8) {
                MixArtwork(id: mix.id, urls: Home.distinctArtworks(mix.tracks), size: HomeScreen.mixTile, radius: 14, label: title)
                    .musicZoomSource(.mix(id: mix.id))
                    .shadow(color: accent.opacity(0.3), radius: 12, y: 10)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 13)).lineSpacing(2).foregroundStyle(SFTheme.secondaryText(scheme))
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .frame(width: HomeScreen.mixTile, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityStyle())
        .accessibilityLabel(joinParts([title, subtitle], ", "))
        .accessibilityHint(SFText.t("home.openMixHint"))
    }
}

/// "Weekly Discoveries" card (mockup: full width, 150 high, radius 22, .c6): name and "30 songs never played · new
/// every Monday" at the bottom left, a glass play button (dark accent tint) on the right. Under them a mosaic of the
/// tracks' covers veiled by the card's colour from the left; with too few covers only the colour (mosaicLayout).
/// Tap on the card = page; tap on the button = plays from the first track. The whole block shrinks when pressed.
private struct WeeklyCard: View {
    static let height: CGFloat = 150
    static let play: CGFloat = 44
    /// Distinct covers read for the mosaic (two rows on a wide screen are enough).
    static let mosaicMax = 16
    let weekly: GeneratedPlaylist
    let open: () -> Void
    let play: () -> Void
    @State private var width: CGFloat = 350

    var body: some View {
        let palette = TilePalette.mix(weekly.id)
        let title = Home.generatedTitle(weekly, SFText.translator)
        let subtitle = Home.generatedSubtitle(weekly, SFText.translator)
        let urls = Home.distinctArtworks(weekly.tracks, max: Self.mosaicMax)
        let mosaic = Home.mosaicLayout(available: urls.count, width: Double(width), height: Double(Self.height))
        ZStack(alignment: .bottomTrailing) {
            Button(action: open) {
                ZStack(alignment: .bottomLeading) {
                    PaletteFill(palette: palette)
                    if let mosaic {
                        mosaicView(urls, mosaic)
                        SideVeil(color: palette.accentColor)
                    }
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LinearGradient(colors: [.black.opacity(0), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.height * 0.7)
                    }
                    .allowsHitTesting(false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 17, weight: .bold)).tracking(-0.2).foregroundStyle(.white).lineLimit(1)
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.system(size: 13)).foregroundStyle(Color(hex: 0xD4D4DA)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding(16).padding(.trailing, Self.play + 12)
                }
                .frame(height: Self.height)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(PressOpacityStyle())
            .accessibilityLabel(joinParts([title, subtitle], ", "))
            .accessibilityHint(SFText.t("home.openPlaylistHint"))

            Button(action: play) {
                Image(systemName: "play.fill").font(.system(size: 18)).foregroundStyle(.white)
                    .padding(.leading, 2)
                    .frame(width: Self.play, height: Self.play)
                    .contentShape(Circle())
            }
            .buttonStyle(PlayButtonStyle())
            .musicGlass(tint: SFTheme.darkAccent.opacity(0.85), in: Circle())
            .environment(\.colorScheme, .dark)
            .padding(16)
            .accessibilityLabel(SFText.t("common.playTitle", ["title": .string(title)]))
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.horizontal, SFTheme.contentMargin).padding(.top, 26)
    }

    /// Rows of square covers from the left edge; the last column may overflow and is clipped by the card.
    private func mosaicView(_ urls: [String], _ m: Home.MosaicLayout) -> some View {
        let side = CGFloat(m.side)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<m.rows, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<m.columns, id: \.self) { c in
                        SFArtwork(url: urls[r * m.columns + c], size: side, radius: 0, placeholder: false)
                    }
                }
            }
        }
        .frame(width: width, height: Self.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }
}

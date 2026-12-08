import NowfrogCore
import SwiftUI

/// Radio tab (SF `radio.tsx`, mockup Radio.dc.html): "Your Radio" with the Familiar ↔ Unfamiliar slider, "Your
/// Artists", "For Every Moment", "Charts" (with the top artists in Italy) and "Moods & Genres". Every section loads on
/// its own: one that fails (no network) shows a small Retry and does not block the others; "Your Radio" always works
/// (station errors are reported by startRadio with a toast).
struct RadioScreen: View {
    let ui: MusicUI
    /// Window of the most played artists for "Your Artists".
    static let topArtistsWindowMs: Int64 = 90 * 24 * 60 * 60 * 1000
    static let artistCircle: CGFloat = 76
    /// "Your Artists" height (header 22 + 24 + 8, circle, 6, name 16): placeholder while the library is read.
    static let artistSectionHeight: CGFloat = 22 + 24 + 8 + artistCircle + 6 + 16
    /// Chart tiles (as "Recently Played" in Home).
    static let chartTile: CGFloat = 140
    static let moodPlaceholder = MoodGrid.tileHeight * 2 + MoodGrid.gap

    @State private var moods: SourceQuery<[MoodCategory]>
    @State private var italy: SourceQuery<Charts>
    @State private var world: SourceQuery<Charts>
    @Environment(\.colorScheme) private var scheme

    init(ui: MusicUI) {
        self.ui = ui
        let youtube = ui.music.youtube, cache = ui.discovery.cache
        _moods = State(initialValue: SourceQuery("moods", cache: cache) { try await youtube.moodCategories() })
        _italy = State(initialValue: SourceQuery("charts:IT", cache: cache) { try await youtube.charts(.IT) })
        _world = State(initialValue: SourceQuery("charts:ZZ", cache: cache) { try await youtube.charts(.ZZ) })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LargeTitleHeader(title: SFText.t("tabs.radio")) { SettingsTitleButton(ui: ui) }
                VStack(alignment: .leading, spacing: 0) {
                    YourRadioCard(ui: ui)
                    YourArtists(ui: ui)
                    moments
                    charts
                    moodsSection
                }
                .padding(.top, 8).padding(.bottom, 32)
            }
        }
        .background(SFTheme.background(scheme))
        .overlay(alignment: .top) { TopFade() }
        .task { await moods.load() }
        .task { await italy.load() }
        .task { await world.load() }
    }

    // MARK: For Every Moment

    /// Colour of a moment as in the mockup: Focus .c2, Workout .c3, Chill .c1, Party .c6 (found by the name in the
    /// active language, as momentStations computes it).
    private static func momentPalette(_ title: String) -> Int {
        let colors = [SFText.t("radio.moment.focus"): 1, SFText.t("radio.moment.workout"): 2,
                      SFText.t("radio.moment.chill"): 0, SFText.t("radio.moment.party"): 5]
        return colors[title] ?? 0
    }

    @ViewBuilder private var moments: some View {
        let stations = moods.data.map { RadioTab.momentStations($0, SFText.translator) }
        if stations?.isEmpty != true {
            SectionHeader(title: SFText.t("radio.moments"))
            SectionBody(data: stations, failed: moods.failed, retry: { moods.retry() }, placeholderHeight: Self.moodPlaceholder) { stations in
                MoodGrid(ui: ui, tiles: stations.map { MoodTileItem(title: $0.title, params: $0.params) },
                         palette: { tile, _ in Self.momentPalette(tile.title) }, hint: SFText.t("radio.momentHint"),
                         onPress: { tile in ui.discovery.startRadio(.mood(params: tile.params, title: tile.title)) })
            }
        }
    }

    // MARK: Charts

    @ViewBuilder private var charts: some View {
        let playlists = italy.data.map { ChartTitles.playlists($0, world.data, SFText.translator.language) }
        let topArtists = italy.data?.topArtists ?? []
        if !(playlists?.isEmpty == true && topArtists.isEmpty) {
            if playlists?.isEmpty != true {
                SectionHeader(title: SFText.t("radio.charts"))
                SectionBody(data: playlists, failed: italy.failed, retry: {
                    italy.retry()
                    if world.failed { world.retry() }
                }, placeholderHeight: Self.chartTile + 24) { playlists in
                    Carousel {
                        ForEach(playlists, id: \.id) { p in
                            Button { ui.open(.ytplaylist(id: p.id, seed: p)) } label: {
                                MediaTile(title: p.title, size: Self.chartTile) {
                                    SFArtwork(url: p.artworkUrl, size: Self.chartTile, radius: 12)
                                        .musicZoomSource(.ytplaylist(id: p.id, seed: nil))
                                }
                            }
                            .buttonStyle(PressScaleStyle())
                        }
                    }
                }
            }
            if !topArtists.isEmpty {
                SectionHeader(title: SFText.t("radio.topArtistsItaly"))
                ArtistRow(artists: topArtists, size: Self.artistCircle, hint: SFText.t("radio.openArtistHint")) { a in
                    ui.open(.artist(id: a.id, seed: a))
                }
            }
        }
    }

    // MARK: Moods & Genres

    @ViewBuilder private var moodsSection: some View {
        let groups = moods.data.map { RadioTab.moodGroups($0, SFText.translator) }
        if !(groups?.moods.isEmpty == true && groups?.genres.isEmpty == true) {
            SectionHeader(title: SFText.t("radio.moodsAndGenres"))
            SectionBody(data: groups, failed: moods.failed, retry: { moods.retry() }, placeholderHeight: Self.moodPlaceholder) { groups in
                VStack(alignment: .leading, spacing: 16) {
                    if !groups.moods.isEmpty {
                        moodGroup(SFText.t("radio.moodsAndMoments"), groups.moods, offset: 0)
                    }
                    if !groups.genres.isEmpty {
                        moodGroup(SFText.t("radio.genres"), groups.genres, offset: groups.moods.count)
                    }
                }
            }
        }
    }

    private func moodGroup(_ title: String, _ tiles: [RadioTab.MoodTile], offset: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(SFTheme.secondaryText(scheme))
                .padding(.horizontal, SFTheme.contentMargin).padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            MoodGrid(ui: ui, tiles: tiles.map { MoodTileItem(title: $0.title, params: $0.params) },
                     palette: { _, i in offset + i }, hint: SFText.t("radio.openPlaylistsHint"),
                     onPress: { tile in ui.open(.mood(params: tile.params, title: tile.title)) })
        }
    }
}

/// "Your Radio": dark card with the mockup's two colour blobs, start button and slider (always dark).
private struct YourRadioCard: View {
    let ui: MusicUI
    static let base: UInt32 = 0x1B0E22

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { ui.discovery.startRadio(.mine) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(SFText.t("radio.mine")).font(.system(size: 22, weight: .heavy)).tracking(-0.4)
                            .foregroundStyle(.white).lineLimit(1)
                        Text(SFText.t("radio.mineSubtitle")).font(.system(size: 13)).foregroundStyle(Color(hex: 0xE0D6E6))
                            .lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(Color(hex: Self.base))
                        .padding(.leading, 2)
                        .frame(width: 52, height: 52)
                        .background(.white, in: Circle())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressOpacityStyle())
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SFText.t("radio.mineA11y"))
            .accessibilityHint(SFText.t("radio.mineHint"))
            .accessibilityAddTraits(.isButton)

            FamiliaritySlider(value: ui.discovery.familiarity, onChange: { ui.discovery.setFamiliarity($0) })
                .padding(.horizontal, 14).padding(.vertical, 12)
                .musicGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(18)
        .background {
            GeometryReader { g in
                let corner = (g.size.width * g.size.width + g.size.height * g.size.height).squareRoot()
                ZStack {
                    Color(hex: Self.base)
                    RadialGradient(colors: [Color(hex: 0x7B2FF7).opacity(0.65), Color(hex: 0x7B2FF7).opacity(0)],
                                   center: .bottomTrailing, startRadius: 0, endRadius: corner * 0.6)
                    RadialGradient(colors: [Color(hex: 0xFF4D5E).opacity(0.6), Color(hex: 0xFF4D5E).opacity(0)],
                                   center: .topLeading, startRadius: 0, endRadius: corner * 0.6)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, SFTheme.contentMargin)
    }
}

/// "Your Artists": followed and most played (last 90 days); tap = the artist's radio. Empty = hidden. Missing photos
/// (artists taken from the history) are asked to YouTube and saved: a listened artist shows once it has a photo.
private struct YourArtists: View {
    let ui: MusicUI
    @State private var followed: [ArtistSummary]?
    @State private var top: [ArtistPlays] = []
    @State private var failed = false
    @State private var photos: [String: String?] = [:]

    private var photoKeys: [String] {
        followed.map { RadioTab.radioArtistPhotoKeys(followed: $0, top: top) } ?? []
    }

    var body: some View {
        Group {
            if let followed {
                let list = RadioTab.radioArtists(followed: followed, top: top, photos: photos)
                if !list.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionHeader(title: SFText.t("radio.yourArtists"))
                        ArtistRow(artists: list, size: RadioScreen.artistCircle, hint: SFText.t("radio.artistHint")) { a in
                            ui.discovery.startRadio(.artist(id: a.id, name: a.name))
                        }
                    }
                }
            } else if !failed {
                Color.clear.frame(height: RadioScreen.artistSectionHeight)
            }
        }
        .task(id: ui.version) { await load() }
        .task(id: photoKeys) {
            for await known in ui.discovery.images(.artist, photoKeys) { photos = known }
        }
    }

    private func load() async {
        let library = ui.music.library
        do {
            let since = Int64(Date().timeIntervalSince1970 * 1000) - RadioScreen.topArtistsWindowMs
            async let f = library.followedArtists()
            async let t = library.topArtists(since: since, limit: 24)
            let (fv, tv) = try await (f, t)
            followed = fv
            top = tv
            failed = false
        } catch {
            failed = true
        }
    }
}

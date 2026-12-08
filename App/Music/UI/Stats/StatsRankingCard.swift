import NowfrogCore
import SwiftUI

/// Measures shared by the Stats cards (SF `RankingCard.tsx` and the screen's styles).
enum StatsLayout {
    /// Card corner radius and inner margins (mockup Stats.dc.html: 20, 14/16).
    static let cardRadius: CGFloat = 20
    static let cardPaddingV: CGFloat = 14
    static let cardPaddingH: CGFloat = 16
    /// Artwork side in the rows (mockup 36; 40 for the touch).
    static let rankArt: CGFloat = 40
    /// Row height at the standard text size: artwork + 6 above and below.
    static let rankRowHeight: CGFloat = 52
    /// Scrim over the aurora: keeps texts and glass cards readable (rgba(11,11,15,0.42)).
    static let scrim = Color(red: 11 / 255, green: 11 / 255, blue: 15 / 255).opacity(0.42)
}

/// Dark Stats colours (SF `themeFor('dark')`).
enum StatsColors {
    static let text = SFTheme.text(.dark)
    static let secondary = SFTheme.secondaryText(.dark)
    static let soft = SFTheme.softText(.dark)
    static let fill = SFTheme.fill(.dark)
    static let accent = SFTheme.darkAccent
}

private struct StatsFocusedKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// The Stats screen is the visible page of its stack (SF `useIsFocused`): the mood wave moves only then.
    var statsFocused: Bool {
        get { self[StatsFocusedKey.self] }
        set { self[StatsFocusedKey.self] = newValue }
    }
}

/// Fade in on appear (SF `ROW_ENTER_FADE`: 250 ms, also with fade transitions). `enabled` false: no animation.
struct StatsFadeIn: ViewModifier {
    var enabled = true
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || !enabled ? 1 : 0)
            .onAppear {
                guard enabled, !shown else { return }
                withAnimation(StatsMotion.inOutQuad(0.25)) { shown = true }
            }
    }
}

/// Dark glass card of Stats with its title (SF `StatsCard`): radius 20, margins 14/16, gap 8, title 16/700. Glass
/// like SF `GlassView` (not interactive). No clipping: chart bubbles stay whole.
struct StatsGlassCard<Content: View>: View {
    let title: String?
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title {
                Text(title)
                    .font(.sf(16, weight: .bold))
                    .foregroundStyle(StatsColors.text)
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .padding(.vertical, StatsLayout.cardPaddingV)
        .padding(.horizontal, StatsLayout.cardPaddingH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: StatsLayout.cardRadius, style: .continuous))
    }
}

/// Round artist photo; without a photo (artists taken from plays) a monogram with the initial (SF `ArtistAvatar`).
struct StatsArtistAvatar: View {
    let name: String
    let artworkUrl: String?
    let size: CGFloat

    private var initial: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? ""
    }

    var body: some View {
        if let artworkUrl {
            SFArtwork(url: artworkUrl, size: size, radius: size / 2)
        } else {
            Circle()
                .fill(StatsColors.fill)
                .frame(width: size, height: size)
                .overlay {
                    Text(initial)
                        .font(.system(size: (size * 0.4).rounded(), weight: .semibold))
                        .foregroundStyle(StatsColors.secondary)
                }
        }
    }
}

/// A row reaching the card's edges (touch highlight over the whole width): margin 16 inside, pressed fill and the
/// rows' 0.98 scale (none with fade transitions).
struct StatsRowStyle: ButtonStyle {
    var verticalPadding: CGFloat = 0
    var minHeight: CGFloat = StatsLayout.rankRowHeight
    @Environment(\.musicTransitions) private var transitions

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .scaleEffect(pressed ? Press.pressedScale(transitions, Press.rowScale) : 1)
            .animation(pressed ? .spring(duration: 0.16, bounce: 0) : .spring(duration: 0.32, bounce: 0.2), value: pressed)
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, StatsLayout.cardPaddingH)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(pressed ? StatsColors.fill : Color.clear)
            .contentShape(Rectangle())
    }
}

/// Static row with the same margins as `StatsRowStyle` (entries without a page to open).
struct StatsStaticRow: ViewModifier {
    var verticalPadding: CGFloat = 0
    var minHeight: CGFloat = StatsLayout.rankRowHeight

    func body(content: Content) -> some View {
        content
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, StatsLayout.cardPaddingH)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
    }
}

/// Entries of a ranking (SF `RankingCardProps`).
enum StatsRanking {
    case artists([RankedArtist])
    case tracks([RankedTrack])
    case albums([RankedAlbum])

    var count: Int {
        switch self {
        case .artists(let a): a.count
        case .tracks(let t): t.count
        case .albums(let a): a.count
        }
    }
}

/// Ranking of the period (artists, tracks or albums) in a glass card (SF `RankingCard`): 5 entries, then «Show 10» and
/// «Show 50» (with the real number: 12 entries say «Show 12»). Artists and albums show their minutes, tracks their
/// counted plays. An artist with id opens its page, an album with id its page (zoom from the cover); without id the
/// entry is not tappable. A track plays the ranking from there (context `stats`), a long press opens its menu. The
/// caller re-keys it per period: it goes back to 5 entries.
struct StatsRankingCard: View {
    let title: String
    let items: StatsRanking
    let ui: MusicUI
    @State private var step = 0

    static let steps = [5, 10, 50]

    private var limit: Int { Self.steps[min(step, Self.steps.count - 1)] }

    private var more: Int? {
        guard step + 1 < Self.steps.count, items.count > limit else { return nil }
        return min(Self.steps[step + 1], items.count)
    }

    var body: some View {
        StatsGlassCard(title: title) {
            rows.padding(.horizontal, -StatsLayout.cardPaddingH)
            if let more {
                Button { step += 1 } label: {
                    Text(SFText.t("stats.showMore", ["count": .number(Double(more))]))
                        .font(.sf(15, weight: .semibold))
                        .foregroundStyle(StatsColors.accent)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityStyle(pressed: 0.6))
            }
        }
    }

    @ViewBuilder private var rows: some View {
        let first = Self.steps[0]
        VStack(spacing: 0) {
            switch items {
            case .artists(let artists):
                ForEach(Array(artists.prefix(limit).enumerated()), id: \.element.key) { i, a in
                    StatsArtistRankRow(artist: a, rank: i + 1, ui: ui).modifier(StatsFadeIn(enabled: i >= first))
                }
            case .albums(let albums):
                ForEach(Array(albums.prefix(limit).enumerated()), id: \.element.key) { i, a in
                    StatsAlbumRankRow(album: a, rank: i + 1, ui: ui).modifier(StatsFadeIn(enabled: i >= first))
                }
            case .tracks(let ranked):
                let tracks = ranked.map(\.track)
                ForEach(Array(ranked.prefix(limit).enumerated()), id: \.element.track.id) { i, r in
                    StatsTrackRankRow(item: r, rank: i + 1, tracks: tracks, ui: ui).modifier(StatsFadeIn(enabled: i >= first))
                }
            }
        }
    }
}

/// Row content: rank, artwork, name and subtitle, value on the right (SF `RankContent`).
struct StatsRankContent<Art: View>: View {
    let rank: Int
    let title: String
    var subtitle: String?
    let value: String
    @ViewBuilder let artwork: () -> Art

    var body: some View {
        HStack(spacing: 10) {
            Text(String(rank))
                .font(.sf(13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(StatsColors.secondary)
                .frame(width: 20, alignment: .leading)
            artwork()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sf(15, weight: .semibold)).foregroundStyle(StatsColors.text).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.sf(13)).foregroundStyle(StatsColors.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(.sf(13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(StatsColors.secondary)
        }
    }
}

/// «42 min» on the right and «42 minutes» for VoiceOver.
private func statsMinutes(_ minutes: Double) -> (value: String, spoken: String) {
    let count = SFParam.number(jsRound(minutes))
    return (SFText.t("stats.minutesShort", ["count": count]), SFText.t("duration.minutes", ["count": count]))
}

private func rankLabel(_ rank: Int, _ name: String, _ value: String) -> String {
    SFText.t("stats.rank.a11y", ["rank": .number(Double(rank)), "name": .string(name), "value": .string(value)])
}

private struct StatsArtistRankRow: View {
    let artist: RankedArtist
    let rank: Int
    let ui: MusicUI

    var body: some View {
        let m = statsMinutes(artist.minutes)
        let label = rankLabel(rank, artist.name, m.spoken)
        let content = StatsRankContent(rank: rank, title: artist.name, value: m.value) {
            StatsArtistAvatar(name: artist.name, artworkUrl: artist.artworkUrl, size: StatsLayout.rankArt)
        }
        if let id = artist.artistId {
            Button {
                ui.open(.artist(id: id, seed: ArtistSummary(id: id, name: artist.name, artworkUrl: artist.artworkUrl)))
            } label: { content }
                .buttonStyle(StatsRowStyle())
                .accessibilityLabel(label)
        } else {
            // group without id (tracks without artist_id): no page to open
            content
                .modifier(StatsStaticRow())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        }
    }
}

private struct StatsAlbumRankRow: View {
    let album: RankedAlbum
    let rank: Int
    let ui: MusicUI

    var body: some View {
        let m = statsMinutes(album.minutes)
        let artists = album.artists.joined(separator: ", ")
        let label = rankLabel(rank, artists.isEmpty ? album.title : "\(album.title), \(artists)", m.spoken)
        if let id = album.albumId {
            let route = MusicRoute.album(id: id, seed: AlbumSummary(id: id, title: album.title, artists: album.artists,
                                                                   artworkUrl: album.artworkUrl))
            Button { ui.open(route) } label: {
                StatsRankContent(rank: rank, title: album.title, subtitle: artists, value: m.value) {
                    SFArtwork(url: album.artworkUrl, size: StatsLayout.rankArt, radius: 6).musicZoomSource(route)
                }
            }
            .buttonStyle(StatsRowStyle())
            .accessibilityLabel(label)
        } else {
            StatsRankContent(rank: rank, title: album.title, subtitle: artists, value: m.value) {
                SFArtwork(url: album.artworkUrl, size: StatsLayout.rankArt, radius: 6)
            }
            .modifier(StatsStaticRow())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        }
    }
}

private struct StatsTrackRankRow: View {
    let item: RankedTrack
    let rank: Int
    let tracks: [Track]
    let ui: MusicUI

    var body: some View {
        let track = item.track
        let artists = track.artists.joined(separator: ", ")
        let value = SFText.t("stats.plays", ["count": .number(Double(item.plays))])
        let label = rankLabel(rank, artists.isEmpty ? track.title : "\(track.title), \(artists)", value)
        Button {
            ui.playAll(tracks, from: rank - 1, context: StatsPlayContext.make("topTracks"))
        } label: {
            StatsRankContent(rank: rank, title: track.title, subtitle: artists, value: value) {
                SFArtwork(url: track.artworkUrl, size: StatsLayout.rankArt, radius: 6)
            }
        }
        .buttonStyle(StatsRowStyle())
        .contextMenu { TrackMenuItems(track: track, ui: ui) }
        .accessibilityLabel(label)
        .accessibilityHint(SFText.t("trackRow.playHint"))
    }
}

/// Play contexts of Stats (SF `statsPlayContext`): the top tracks ranking and the «In loop» label.
enum StatsPlayContext {
    static func make(_ id: String) -> PlayContext {
        PlayContext(type: .stats, id: id, title: SFText.t(id == "topTracks" ? "stats.topTracks" : "stats.title"))
    }
}
